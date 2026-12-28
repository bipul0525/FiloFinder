//! The table of contents at the end of a ZIP, and reading single entries out of it.
//!
//! Only the table is read, in one go: opening an archive costs the same whether
//! it holds a megabyte or a hundred gigabytes. Entries are read by position, so
//! any number of threads can share one open file.

use std::collections::HashMap;
use std::fs::File;
use std::io;
use std::os::unix::fs::FileExt;

use flate2::{Crc, Decompress, FlushDecompress, Status};

use super::{Entry, Shape};
use crate::transfer::Control;

/// Where an entry's data is and how it is packed.
#[derive(Clone, Copy, Debug)]
pub(crate) struct Packed {
    pub header: u64,
    pub packed: u64,
    pub size: u64,
    pub crc: u32,
    pub method: u16,
}

impl Packed {
    /// Stored and deflated entries are read here; anything rarer goes through libarchive.
    pub fn is_plain(&self) -> bool {
        self.method == 0 || self.method == 8
    }
}

fn bad(what: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, format!("not a readable ZIP ({what})"))
}

fn u16_at(b: &[u8], i: usize) -> u16 {
    b.get(i..i + 2).map_or(0, |s| u16::from_le_bytes(s.try_into().unwrap()))
}
fn u32_at(b: &[u8], i: usize) -> u32 {
    b.get(i..i + 4).map_or(0, |s| u32::from_le_bytes(s.try_into().unwrap()))
}
fn u64_at(b: &[u8], i: usize) -> u64 {
    b.get(i..i + 8).map_or(0, |s| u64::from_le_bytes(s.try_into().unwrap()))
}

/// Reads the table of contents: calls `each` for every entry, in order.
pub(crate) fn read(file: &File, mut each: impl FnMut(Entry<'_>, Packed)) -> io::Result<()> {
    let len = file.metadata()?.len();
    // The end record is the last thing in the file, before a comment of at most 64 KB.
    let tail_len = len.min(22 + 0xffff + 20);
    let mut tail = vec![0u8; tail_len as usize];
    file.read_exact_at(&mut tail, len - tail_len)?;
    let end = memchr::memmem::rfind_iter(&tail, b"PK\x05\x06")
        .find(|&i| i + 22 <= tail.len() && i + 22 + u16_at(&tail, i + 20) as usize <= tail.len())
        .ok_or_else(|| bad("no table of contents"))?;
    let mut size = u32_at(&tail, end + 12) as u64;
    let mut start = u32_at(&tail, end + 16) as u64;
    let mut end_at = len - tail_len + end as u64;
    // More than 65,535 entries or 4 GB: the real numbers are in a ZIP64 record.
    if end >= 20 && tail[end - 20..].starts_with(b"PK\x06\x07") {
        let at = u64_at(&tail, end - 20 + 8);
        let mut rec = [0u8; 56];
        if at < len && file.read_exact_at(&mut rec, at).is_ok() && rec.starts_with(b"PK\x06\x06") {
            size = u64_at(&rec, 40);
            start = u64_at(&rec, 48);
            end_at = at;
        }
    }
    if size > end_at {
        return Err(bad("damaged table of contents"));
    }
    // Something was put in front of the ZIP (a self-extracting archive): everything is shifted.
    let shift = (end_at - size).saturating_sub(start);
    let mut table = vec![0u8; size as usize];
    file.read_exact_at(&mut table, end_at - size)?;

    let mut clock = Clock::default();
    let mut decoded = String::new();
    let mut i = 0;
    while i + 46 <= table.len() && table[i..].starts_with(b"PK\x01\x02") {
        let h = &table[i..];
        let (name_len, extra_len, comment_len) = (u16_at(h, 28) as usize, u16_at(h, 30) as usize, u16_at(h, 32) as usize);
        let whole = 46 + name_len + extra_len + comment_len;
        if whole > h.len() {
            return Err(bad("damaged table of contents"));
        }
        let host = h[5];
        let flags = u16_at(h, 8);
        let raw = &h[46..46 + name_len];
        let extra = &h[46 + name_len..46 + name_len + extra_len];
        let mut p = Packed {
            header: u32_at(h, 42) as u64,
            packed: u32_at(h, 20) as u64,
            size: u32_at(h, 24) as u64,
            crc: u32_at(h, 16),
            method: u16_at(h, 10),
        };
        let mut modified_ms = None;
        let mut unicode = None;
        let mut x = 0;
        while x + 4 <= extra.len() {
            let (id, n) = (u16_at(extra, x), u16_at(extra, x + 2) as usize);
            let Some(field) = extra.get(x + 4..x + 4 + n) else { break };
            match id {
                // ZIP64: only the numbers that did not fit are here, in this order.
                0x0001 => {
                    let mut at = 0;
                    for v in [&mut p.size, &mut p.packed, &mut p.header] {
                        if *v == u32::MAX as u64 && at + 8 <= field.len() {
                            *v = u64_at(field, at);
                            at += 8;
                        }
                    }
                }
                // The time in UTC, to the second.
                0x5455 if field.len() >= 5 && field[0] & 1 != 0 => modified_ms = Some(u32_at(field, 1) as i32 as i64 * 1000),
                // The name again, in UTF-8 (when the plain one is not).
                0x7075 if field.len() > 5 => unicode = std::str::from_utf8(&field[5..]).ok(),
                _ => {}
            }
            x += 4 + n;
        }
        p.header += shift;
        decoded.clear();
        name(raw, unicode, matches!(host, 0 | 10 | 11 | 14), &mut decoded);
        let attrs = u32_at(h, 38);
        let mode = if matches!(host, 3 | 19) { attrs >> 16 } else { 0 };
        let shape = if decoded.ends_with('/') || mode & 0o170000 == 0o040000 || (mode == 0 && attrs & 0x10 != 0) {
            Shape::Dir
        } else if mode & 0o170000 == 0o120000 {
            Shape::Link
        } else {
            Shape::File
        };
        each(
            Entry {
                name: &decoded,
                shape,
                size: Some(p.size),
                modified_ms: modified_ms.unwrap_or_else(|| clock.at(u16_at(h, 14), u16_at(h, 12))),
                mode: (mode & 0o777) as u16,
                locked: flags & 1 != 0,
            },
            p,
        );
        i += whole;
    }
    Ok(())
}

/// The name as text. ZIP says names are UTF-8 (with a flag) or an old DOS alphabet, but the
/// Mac's own Compress writes UTF-8 and leaves the flag out, so the bytes decide: text that
/// is valid UTF-8 is practically never anything else.
fn name(raw: &[u8], unicode: Option<&str>, dos: bool, out: &mut String) {
    match (std::str::from_utf8(raw), unicode) {
        (Ok(s), _) => out.push_str(s),
        (_, Some(s)) => out.push_str(s),
        (Err(_), None) => out.extend(raw.iter().map(|&b| if b < 128 { b as char } else { CP437[b as usize - 128] })),
    }
    // Some Windows programs write folders with backslashes.
    if dos && out.contains('\\') && !out.contains('/') {
        *out = out.replace('\\', "/");
    }
}

const CP437: [char; 128] = [
    'Ç', 'ü', 'é', 'â', 'ä', 'à', 'å', 'ç', 'ê', 'ë', 'è', 'ï', 'î', 'ì', 'Ä', 'Å', 'É', 'æ', 'Æ', 'ô', 'ö', 'ò', 'û', 'ù', 'ÿ', 'Ö', 'Ü', '¢', '£', '¥', '₧', 'ƒ',
    'á', 'í', 'ó', 'ú', 'ñ', 'Ñ', 'ª', 'º', '¿', '⌐', '¬', '½', '¼', '¡', '«', '»', '░', '▒', '▓', '│', '┤', '╡', '╢', '╖', '╕', '╣', '║', '╗', '╝', '╜', '╛', '┐',
    '└', '┴', '┬', '├', '─', '┼', '╞', '╟', '╚', '╔', '╩', '╦', '╠', '═', '╬', '╧', '╨', '╤', '╥', '╙', '╘', '╒', '╓', '╫', '╪', '┘', '┌', '█', '▄', '▌', '▐', '▀',
    'α', 'ß', 'Γ', 'π', 'Σ', 'σ', 'µ', 'τ', 'Φ', 'Θ', 'Ω', 'δ', '∞', 'φ', 'ε', '∩', '≡', '±', '≥', '≤', '⌠', '⌡', '÷', '≈', '°', '∙', '·', '√', 'ⁿ', '²', '■', '\u{a0}',
];

/// DOS times (local, no zone) as milliseconds since 1970. Asking the system for each one is slow,
/// so each hour is asked for once.
#[derive(Default)]
struct Clock {
    hours: HashMap<u32, i64>,
    last: Option<(u32, i64)>,
}

impl Clock {
    fn at(&mut self, date: u16, time: u16) -> i64 {
        if date == 0 {
            return 0;
        }
        let key = (date as u32) << 5 | (time >> 11) as u32;
        let hour = match self.last {
            Some((k, h)) if k == key => h,
            _ => *self.hours.entry(key).or_insert_with(|| {
                // SAFETY: all-zero is a valid tm, and it is filled in before use.
                let mut tm: libc::tm = unsafe { std::mem::zeroed() };
                tm.tm_year = (date >> 9) as i32 + 80;
                tm.tm_mon = ((date >> 5) & 15) as i32 - 1;
                tm.tm_mday = (date & 31) as i32;
                tm.tm_hour = (time >> 11) as i32;
                tm.tm_isdst = -1;
                // SAFETY: tm is initialised.
                unsafe { libc::mktime(&mut tm) }
            }),
        };
        self.last = Some((key, hour));
        if hour <= 0 { 0 } else { (hour + ((time >> 5) & 63) as i64 * 60 + (time & 31) as i64 * 2) * 1000 }
    }
}

/// Buffers a thread keeps between entries.
#[derive(Default)]
pub(crate) struct Buffers {
    packed: Vec<u8>,
    plain: Vec<u8>,
    inflate: Option<Decompress>,
}

const CHUNK: usize = 1 << 20;

/// Unpacks one entry, handing over its bytes in pieces. Never more than the entry
/// declares (a "zip bomb"), and the checksum has to be right.
pub(crate) fn unpack(file: &File, p: &Packed, b: &mut Buffers, control: &Control, mut write: impl FnMut(&[u8]) -> io::Result<()>) -> io::Result<()> {
    let mut head = [0u8; 30];
    file.read_exact_at(&mut head, p.header)?;
    if !head.starts_with(b"PK\x03\x04") {
        return Err(bad("damaged entry"));
    }
    let mut at = p.header + 30 + u16_at(&head, 26) as u64 + u16_at(&head, 28) as u64;
    let mut left = p.packed;
    let mut crc = Crc::new();
    let mut done = 0u64;
    b.packed.resize(CHUNK.min(p.packed as usize).max(1), 0);
    if p.method == 0 {
        if p.packed != p.size {
            return Err(bad("damaged entry"));
        }
        while left > 0 {
            if !control.carry_on() {
                return Err(super::stopped());
            }
            let n = (b.packed.len() as u64).min(left) as usize;
            file.read_exact_at(&mut b.packed[..n], at)?;
            crc.update(&b.packed[..n]);
            write(&b.packed[..n])?;
            at += n as u64;
            left -= n as u64;
        }
    } else if p.size > 0 || p.packed > 2 {
        // One byte of room more than declared, so an entry that lies is caught.
        b.plain.resize(CHUNK.min(p.size as usize + 1), 0);
        let inflate = b.inflate.get_or_insert_with(|| Decompress::new(false));
        inflate.reset(false);
        let (mut from, mut have) = (0usize, 0usize);
        loop {
            if !control.carry_on() {
                return Err(super::stopped());
            }
            if from == have && left > 0 {
                have = (b.packed.len() as u64).min(left) as usize;
                from = 0;
                file.read_exact_at(&mut b.packed[..have], at)?;
                at += have as u64;
                left -= have as u64;
            }
            let (in0, out0) = (inflate.total_in(), inflate.total_out());
            let status = inflate.decompress(&b.packed[from..have], &mut b.plain, FlushDecompress::None).map_err(|_| bad("damaged entry"))?;
            let (used, made) = ((inflate.total_in() - in0) as usize, (inflate.total_out() - out0) as usize);
            from += used;
            done += made as u64;
            if done > p.size {
                return Err(io::Error::other("entry is larger than it declares (possible zip bomb)"));
            }
            crc.update(&b.plain[..made]);
            write(&b.plain[..made])?;
            if status == Status::StreamEnd {
                break;
            }
            if used == 0 && made == 0 && left == 0 {
                return Err(bad("entry cut short"));
            }
        }
        if done != p.size {
            return Err(bad("entry cut short"));
        }
    }
    if crc.sum() != p.crc {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "the data is damaged (checksum)"));
    }
    Ok(())
}
