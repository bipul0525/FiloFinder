//! Creating ZIP archives ("Compress").
//!
//! - Clean: `.DS_Store` and other system junk is left out, so the archive
//!   opens without clutter on any system.
//! - Safe: written under a hidden partial name next to the destination and
//!   renamed into place when complete; never replaces an existing file.
//! - Faithful: folders (including empty ones), permissions, modification
//!   times and symbolic links are kept.
//! - On every core: files are packed side by side, and a large one in pieces of its own.
//!   What does not get smaller (photos, films, other archives) is put in as it is.

use std::cell::RefCell;
use std::fs::{self, File};
use std::io;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{FileExt, MetadataExt};
use std::path::{Path, PathBuf};

use flate2::{Compress, Compression, Crc, FlushCompress, Status};
use rayon::prelude::*;

use crate::ops::{OpError, OpResult, unique_name};
use crate::transfer::Control;

const JUNK: &[&str] = &[".DS_Store", "Icon\r", ".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems"];

#[derive(Debug, Default)]
pub struct ZipReport {
    /// The archive that was created.
    pub output: PathBuf,
    pub files: u64,
    pub folders: u64,
    /// Bytes read from the files that went in.
    pub bytes: u64,
}

fn err(p: &Path) -> impl FnOnce(io::Error) -> OpError + '_ {
    move |e| if e.kind() == io::ErrorKind::Interrupted { OpError::Cancelled } else { OpError::Io(p.to_path_buf(), e) }
}

/// Unix seconds → the local date and time, which is what a ZIP holds (date, time).
fn dos_time(secs: i64) -> (u16, u16) {
    // SAFETY: valid in and out pointers; all-zero is a valid tm.
    let tm = unsafe {
        let mut tm: libc::tm = std::mem::zeroed();
        if libc::localtime_r(&secs, &mut tm).is_null() {
            return (0x21, 0);
        }
        tm
    };
    if !(80..=207).contains(&tm.tm_year) {
        return (0x21, 0); // 1 January 1980, the first day a ZIP knows
    }
    (((tm.tm_year - 80) << 9 | (tm.tm_mon + 1) << 5 | tm.tm_mday) as u16, (tm.tm_hour << 11 | tm.tm_min << 5 | tm.tm_sec.min(59) / 2) as u16)
}

/// One thing that goes in.
struct Item {
    path: PathBuf,
    /// Its path in the archive; ends in "/" for a folder.
    name: String,
    /// Type and permissions, as Unix has them.
    mode: u32,
    size: u64,
    modified: i64,
    /// Where a symbolic link points.
    link: Option<Vec<u8>>,
}

fn collect(path: &Path, name: String, items: &mut Vec<Item>, control: &Control) -> OpResult<()> {
    if !control.carry_on() {
        return Err(OpError::Cancelled);
    }
    if path.file_name().is_some_and(|n| JUNK.iter().any(|j| n == *j)) {
        return Ok(());
    }
    let meta = fs::symlink_metadata(path).map_err(err(path))?;
    let ft = meta.file_type();
    let mut item = Item { path: path.to_path_buf(), name, mode: meta.mode(), size: 0, modified: meta.mtime(), link: None };
    if ft.is_symlink() {
        item.link = Some(fs::read_link(path).map_err(err(path))?.into_os_string().as_encoded_bytes().to_vec());
        items.push(item);
    } else if ft.is_dir() {
        let base = item.name.clone();
        item.name.push('/');
        items.push(item);
        let mut children: Vec<_> = fs::read_dir(path).map_err(err(path))?.filter_map(|e| e.ok().map(|e| e.file_name())).collect();
        children.sort();
        for child in children {
            collect(&path.join(&child), format!("{base}/{}", child.to_string_lossy()), items, control)?;
        }
    } else if ft.is_file() {
        item.size = meta.len();
        items.push(item);
    }
    Ok(())
}

/// Files are packed in pieces of this size.
const PIECE: u64 = 1 << 20;
/// How much is held in memory at a time: this much being packed, and as much being written.
const BATCH: u64 = 96 << 20;
const BATCH_PIECES: usize = 4096;

struct Piece {
    item: usize,
    at: u64,
    last: bool,
    /// Decided for the whole file by looking at its first part.
    store: bool,
}

struct Packed {
    item: usize,
    last: bool,
    data: Vec<u8>,
    deflated: bool,
    crc: Crc,
}

struct Tools {
    deflate: Compress,
    plain: Vec<u8>,
}

thread_local! {
    static TOOLS: RefCell<Tools> = RefCell::new(Tools { deflate: Compress::new(Compression::default(), false), plain: Vec::new() });
}

/// Deflates `plain` as a piece of a stream: any number of them after one another are one stream.
fn deflate(c: &mut Compress, plain: &[u8], last: bool, out: &mut Vec<u8>) -> io::Result<()> {
    c.reset();
    out.reserve(plain.len() / 2 + 1024);
    let flush = if last { FlushCompress::Finish } else { FlushCompress::Sync };
    loop {
        let from = c.total_in() as usize;
        let status = c.compress_vec(&plain[from..], out, flush).map_err(io::Error::other)?;
        let room = out.len() < out.capacity();
        if status == Status::StreamEnd || (!last && c.total_in() as usize == plain.len() && room) {
            return Ok(());
        }
        out.reserve(plain.len() / 4 + 4096);
    }
}

fn read_up_to(f: &File, buf: &mut [u8], at: u64) -> io::Result<usize> {
    let mut n = 0;
    while n < buf.len() {
        match f.read_at(&mut buf[n..], at + n as u64) {
            Ok(0) => break,
            Ok(k) => n += k,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(n)
}

/// Whether deflating makes this file worth its while smaller.
fn worth_packing(path: &Path, size: u64) -> io::Result<bool> {
    let f = File::open(path)?;
    let mut sample = vec![0u8; 128 << 10];
    let mut out = Vec::new();
    let mut c = Compress::new(Compression::fast(), false);
    // Its start and its middle: the start of a film or a disk image is often not like the rest.
    for at in [0, size / 2] {
        let n = read_up_to(&f, &mut sample, at)?;
        out.clear();
        deflate(&mut c, &sample[..n], true, &mut out)?;
        if out.len() < n - n / 32 {
            return Ok(true);
        }
    }
    Ok(false)
}

fn pack(items: &[Item], p: &Piece, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> OpResult<Packed> {
    if !control.carry_on() {
        return Err(OpError::Cancelled);
    }
    let item = &items[p.item];
    let mut crc = Crc::new();
    if item.size == 0 {
        let data = item.link.clone().unwrap_or_default();
        crc.update(&data);
        return Ok(Packed { item: p.item, last: true, data, deflated: false, crc });
    }
    TOOLS.with_borrow_mut(|t| {
        let f = File::open(&item.path).map_err(err(&item.path))?;
        t.plain.resize(PIECE.min(item.size - p.at) as usize, 0);
        let n = read_up_to(&f, &mut t.plain, p.at).map_err(err(&item.path))?;
        let plain = &t.plain[..n];
        crc.update(plain);
        progress(n as u64);
        let mut data = Vec::new();
        let mut deflated = false;
        if !p.store {
            deflate(&mut t.deflate, plain, p.last, &mut data).map_err(err(&item.path))?;
            deflated = true;
        }
        // A file of one piece can still be put in as it is; the pieces of a larger one belong together.
        if p.store || (p.at == 0 && p.last && data.len() >= n) {
            data.clear();
            data.extend_from_slice(plain);
            deflated = false;
        }
        Ok(Packed { item: p.item, last: p.last, data, deflated, crc })
    })
}

/// An entry that is written, for the table of contents.
struct Done {
    item: usize,
    header: u64,
    packed: u64,
    size: u64,
    crc: u32,
    deflated: bool,
}

const BIG: u64 = u32::MAX as u64;

struct Writer<'a> {
    file: &'a File,
    at: u64,
    items: &'a [Item],
    done: Vec<Done>,
    /// The entry being written, when its last piece is still to come.
    open: Option<(Done, Crc)>,
    buffer: Vec<u8>,
    /// Where `buffer` goes.
    from: u64,
}

impl Writer<'_> {
    fn put(&mut self, bytes: &[u8]) -> io::Result<()> {
        if self.buffer.len() + bytes.len() > 4 << 20 {
            self.flush()?;
        }
        if bytes.len() > 1 << 20 {
            self.file.write_all_at(bytes, self.at)?;
            self.from = self.at + bytes.len() as u64;
        } else {
            self.buffer.extend_from_slice(bytes);
        }
        self.at += bytes.len() as u64;
        Ok(())
    }

    fn flush(&mut self) -> io::Result<()> {
        self.file.write_all_at(&self.buffer, self.from)?;
        self.from += self.buffer.len() as u64;
        self.buffer.clear();
        Ok(())
    }

    /// What stands in front of an entry. Its sizes may be more than 4 GB: room is left for that.
    fn header(&self, d: &Done) -> Vec<u8> {
        let item = &self.items[d.item];
        let large = item.size >= BIG - (64 << 20);
        let mut h = Vec::with_capacity(64 + item.name.len());
        h.extend_from_slice(b"PK\x03\x04");
        self.common(&mut h, d, large);
        let (packed, size) = if large { (BIG, BIG) } else { (d.packed, d.size) };
        h.extend_from_slice(&(packed as u32).to_le_bytes());
        h.extend_from_slice(&(size as u32).to_le_bytes());
        h.extend_from_slice(&(item.name.len() as u16).to_le_bytes());
        let mut extra = stamp(item.modified);
        if large {
            extra.extend_from_slice(&[1, 0, 16, 0]);
            extra.extend_from_slice(&d.size.to_le_bytes());
            extra.extend_from_slice(&d.packed.to_le_bytes());
        }
        h.extend_from_slice(&(extra.len() as u16).to_le_bytes());
        h.extend_from_slice(item.name.as_bytes());
        h.extend_from_slice(&extra);
        h
    }

    /// Version needed, flags, method, time, date, checksum: the same in both places.
    fn common(&self, h: &mut Vec<u8>, d: &Done, large: bool) {
        let item = &self.items[d.item];
        let (date, time) = dos_time(item.modified);
        let utf8 = if item.name.is_ascii() { 0u16 } else { 1 << 11 };
        for v in [if large { 45u16 } else { 20 }, utf8, if d.deflated { 8 } else { 0 }, time, date] {
            h.extend_from_slice(&v.to_le_bytes());
        }
        h.extend_from_slice(&d.crc.to_le_bytes());
    }

    fn add(&mut self, p: Packed) -> io::Result<()> {
        let whole = p.last && self.open.is_none();
        let (mut d, mut crc) = self.open.take().unwrap_or_else(|| (Done { item: p.item, header: self.at, packed: 0, size: 0, crc: 0, deflated: p.deflated }, Crc::new()));
        crc.combine(&p.crc);
        let first = d.packed == 0 && d.size == 0;
        d.packed += p.data.len() as u64;
        d.size += p.crc.amount() as u64;
        // `amount` counts in 32 bits, and a piece is far smaller than that.
        d.crc = crc.sum();
        if first {
            let h = self.header(&d);
            self.put(&h)?;
        }
        self.put(&p.data)?;
        if !p.last {
            self.open = Some((d, crc));
            return Ok(());
        }
        if !whole {
            // Now the sizes are known: they are filled in at the front.
            self.flush()?;
            let h = self.header(&d);
            self.file.write_all_at(&h, d.header)?;
        }
        self.done.push(d);
        Ok(())
    }

    /// The table of contents.
    fn finish(mut self) -> io::Result<()> {
        let start = self.at;
        let done = std::mem::take(&mut self.done);
        for d in &done {
            let item = &self.items[d.item];
            let mut extra = stamp(item.modified);
            let numbers: Vec<u64> = [d.size, d.packed, d.header].into_iter().filter(|v| *v >= BIG).collect();
            if !numbers.is_empty() {
                extra.extend_from_slice(&1u16.to_le_bytes());
                extra.extend_from_slice(&(numbers.len() as u16 * 8).to_le_bytes());
                for n in &numbers {
                    extra.extend_from_slice(&n.to_le_bytes());
                }
            }
            let mut h = Vec::with_capacity(64 + item.name.len());
            h.extend_from_slice(b"PK\x01\x02");
            h.extend_from_slice(&(3u16 << 8 | 30).to_le_bytes());
            self.common(&mut h, d, !numbers.is_empty());
            h.extend_from_slice(&(d.packed.min(BIG) as u32).to_le_bytes());
            h.extend_from_slice(&(d.size.min(BIG) as u32).to_le_bytes());
            h.extend_from_slice(&(item.name.len() as u16).to_le_bytes());
            h.extend_from_slice(&(extra.len() as u16).to_le_bytes());
            h.extend_from_slice(&[0; 6]); // no comment, disk 0, no inner attributes
            let dos = if item.name.ends_with('/') { 0x10 } else { 0 };
            h.extend_from_slice(&(item.mode << 16 | dos).to_le_bytes());
            h.extend_from_slice(&(d.header.min(BIG) as u32).to_le_bytes());
            h.extend_from_slice(item.name.as_bytes());
            h.extend_from_slice(&extra);
            self.put(&h)?;
        }
        let (count, size, end) = (done.len() as u64, self.at - start, self.at);
        let mut h = Vec::new();
        if count >= 0xffff || size >= BIG || start >= BIG {
            h.extend_from_slice(b"PK\x06\x06");
            h.extend_from_slice(&44u64.to_le_bytes());
            h.extend_from_slice(&(3u16 << 8 | 45).to_le_bytes());
            h.extend_from_slice(&45u16.to_le_bytes());
            h.extend_from_slice(&[0; 8]);
            for v in [count, count, size, start] {
                h.extend_from_slice(&v.to_le_bytes());
            }
            h.extend_from_slice(b"PK\x06\x07");
            h.extend_from_slice(&0u32.to_le_bytes());
            h.extend_from_slice(&end.to_le_bytes());
            h.extend_from_slice(&1u32.to_le_bytes());
        }
        h.extend_from_slice(b"PK\x05\x06");
        h.extend_from_slice(&[0; 4]);
        for _ in 0..2 {
            h.extend_from_slice(&(count.min(0xffff) as u16).to_le_bytes());
        }
        h.extend_from_slice(&(size.min(BIG) as u32).to_le_bytes());
        h.extend_from_slice(&(start.min(BIG) as u32).to_le_bytes());
        h.extend_from_slice(&[0; 2]);
        self.put(&h)?;
        self.flush()
    }
}

/// The time to the second and without a time zone, beside the coarse local one.
fn stamp(modified: i64) -> Vec<u8> {
    match i32::try_from(modified) {
        Ok(t) => [&[0x55, 0x54, 5, 0, 1][..], &t.to_le_bytes()].concat(),
        Err(_) => Vec::new(),
    }
}

/// The next pieces to pack, about `BATCH` bytes of them.
fn next_batch(items: &[Item], next: &mut (usize, u64, bool)) -> Vec<Piece> {
    let mut batch = Vec::new();
    let mut bytes = 0;
    while next.0 < items.len() && bytes < BATCH && batch.len() < BATCH_PIECES {
        let (i, at, _) = *next;
        let item = &items[i];
        if at == 0 {
            // One that cannot be read is reported when its first piece is.
            next.2 = item.size > PIECE && !worth_packing(&item.path, item.size).unwrap_or(true);
        }
        let end = (at + PIECE).min(item.size);
        let last = end >= item.size;
        batch.push(Piece { item: i, at, last, store: next.2 });
        bytes += end - at;
        (next.0, next.1) = if last { (i + 1, 0) } else { (i, end) };
    }
    batch
}

fn write(file: &File, partial: &Path, items: &[Item], control: &Control, progress: &(dyn Fn(u64) + Sync)) -> OpResult<()> {
    let mut w = Writer { file, at: 0, items, done: Vec::with_capacity(items.len()), open: None, buffer: Vec::new(), from: 0 };
    let mut next = (0, 0, false);
    let mut ready: Vec<OpResult<Packed>> = Vec::new();
    loop {
        let batch = next_batch(items, &mut next);
        if batch.is_empty() && ready.is_empty() {
            break;
        }
        // One batch is written while the next is packed.
        let (packed, written) = rayon::join(
            || batch.par_iter().map(|p| pack(items, p, control, progress)).collect::<Vec<_>>(),
            || std::mem::take(&mut ready).into_iter().try_for_each(|p| w.add(p?).map_err(err(partial))),
        );
        written?;
        ready = packed;
    }
    if control.is_cancelled() {
        return Err(OpError::Cancelled);
    }
    w.finish().map_err(err(partial))
}

/// Compresses `items` into one archive in `dest_dir`. A single item gives
/// "<name>.zip"; several give "Archive.zip". An existing archive of that
/// name is kept and the new one gets a free name ("Archive 2.zip").
pub fn create_zip(items: &[PathBuf], dest_dir: &Path) -> OpResult<ZipReport> {
    create_zip_tracked(items, dest_dir, &Control::new(), &|_| {})
}

/// The same, reporting bytes as they are read. Cancelled, it leaves nothing behind.
pub fn create_zip_tracked(items: &[PathBuf], dest_dir: &Path, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> OpResult<ZipReport> {
    let Some(first) = items.first() else {
        return Err(OpError::InvalidName("nothing to compress".into()));
    };
    let base = if items.len() == 1 {
        first.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| "Archive".into())
    } else {
        "Archive".to_string()
    };
    let name = unique_name(dest_dir, &format!("{base}.zip"));
    let output = dest_dir.join(&name);
    let partial = dest_dir.join(format!(".{name}.filofinder-partial"));
    let _ = fs::remove_file(&partial);

    let mut all = Vec::new();
    for item in items {
        let top = item.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        collect(item, top, &mut all, control)?;
    }
    let folders = all.iter().filter(|i| i.name.ends_with('/')).count() as u64;
    let report = ZipReport { output: output.clone(), files: all.len() as u64 - folders, folders, bytes: all.iter().map(|i| i.size).sum() };
    let result = File::create(&partial).map_err(err(&partial)).and_then(|f| write(&f, &partial, &all, control, progress));
    if let Err(e) = result {
        let _ = fs::remove_file(&partial);
        return Err(e);
    }
    // Never replace: fails if something took the name meanwhile.
    let (from, to) = (
        std::ffi::CString::new(partial.as_os_str().as_bytes()).map_err(|_| OpError::InvalidName(name.clone()))?,
        std::ffi::CString::new(output.as_os_str().as_bytes()).map_err(|_| OpError::InvalidName(name.clone()))?,
    );
    // SAFETY: both are valid NUL-terminated paths.
    if unsafe { libc::renamex_np(from.as_ptr(), to.as_ptr(), libc::RENAME_EXCL) } != 0 {
        let e = io::Error::last_os_error();
        let _ = fs::remove_file(&partial);
        return Err(if e.kind() == io::ErrorKind::AlreadyExists { OpError::Exists(output) } else { OpError::Io(output, e) });
    }
    Ok(report)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::unzip::extract_zip;
    use std::os::unix::fs::symlink;

    fn tmp(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("ff-zipw-{tag}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn round_trip_keeps_content_and_drops_junk() {
        let d = tmp("round");
        let src = d.join("Project");
        fs::create_dir_all(src.join("empty")).unwrap();
        fs::create_dir_all(src.join("sub")).unwrap();
        fs::write(src.join("a.txt"), b"hello").unwrap();
        fs::write(src.join("sub/b.bin"), vec![7u8; 100_000]).unwrap();
        fs::write(src.join(".DS_Store"), b"junk").unwrap();
        fs::write(src.join(".env"), b"KEEP=1").unwrap();
        symlink("a.txt", src.join("link")).unwrap();

        let report = create_zip(&[src.clone()], &d).unwrap();
        assert_eq!(report.output, d.join("Project.zip"));
        assert_eq!((report.files, report.folders), (4, 3)); // a.txt, b.bin, .env, link · Project, empty, sub
        assert!(!d.join(".Project.zip.filofinder-partial").exists());

        // A second archive never replaces the first.
        assert_eq!(create_zip(&[src.clone()], &d).unwrap().output, d.join("Project 2.zip"));

        let out = d.join("out");
        fs::create_dir_all(&out).unwrap();
        let x = extract_zip(&report.output, &out).unwrap();
        assert_eq!(fs::read(x.output.join("a.txt")).unwrap(), b"hello");
        assert_eq!(fs::read(x.output.join("sub/b.bin")).unwrap().len(), 100_000);
        assert_eq!(fs::read(x.output.join(".env")).unwrap(), b"KEEP=1");
        assert!(x.output.join("empty").is_dir());
        assert!(!x.output.join(".DS_Store").exists());
        assert_eq!(fs::read_link(x.output.join("link")).unwrap(), PathBuf::from("a.txt"));
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn reports_every_byte_and_a_cancel_leaves_nothing() {
        use std::sync::atomic::{AtomicU64, Ordering};
        let d = tmp("tracked");
        fs::write(d.join("big.bin"), vec![3u8; 400_000]).unwrap();
        let control = Control::new();
        assert!(matches!(create_zip_tracked(&[d.join("big.bin")], &d, &control, &|_| control.cancel()), Err(OpError::Cancelled)));
        assert_eq!(fs::read_dir(&d).unwrap().count(), 1, "only the file itself is left");
        let done = AtomicU64::new(0);
        create_zip_tracked(&[d.join("big.bin")], &d, &Control::new(), &|n| { done.fetch_add(n, Ordering::Relaxed); }).unwrap();
        assert_eq!(done.load(Ordering::Relaxed), 400_000);
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn other_programs_read_it_too() {
        let d = tmp("others");
        let s = d.join("Mixed é");
        fs::create_dir_all(s.join("in/empty")).unwrap();
        // Text of several pieces, noise of several pieces, exactly one piece, nothing at all.
        let text: Vec<u8> = (0..400_000u32).flat_map(|i| format!("line {i}\n").into_bytes()).collect();
        let mut x = 1u64;
        let noise: Vec<u8> = (0..2_500_000).map(|_| { x ^= x << 13; x ^= x >> 7; x ^= x << 17; x as u8 }).collect();
        fs::write(s.join("text.txt"), &text).unwrap();
        fs::write(s.join("noise.jpg"), &noise).unwrap();
        fs::write(s.join("in/one piece"), &text[..PIECE as usize]).unwrap();
        fs::write(s.join("in/nothing"), b"").unwrap();
        fs::write(s.join("in/small noise"), &noise[..5000]).unwrap();
        for i in 0..5000 {
            fs::write(s.join(format!("in/{i}.txt")), format!("{i}")).unwrap();
        }
        symlink("text.txt", s.join("link")).unwrap();
        let old = std::time::UNIX_EPOCH + std::time::Duration::from_secs(1_600_000_001);
        File::options().write(true).open(s.join("text.txt")).unwrap().set_modified(old).unwrap();
        let r = create_zip(&[s.clone()], &d).unwrap();
        assert!(fs::metadata(&r.output).unwrap().len() < (noise.len() + text.len() / 3) as u64 + 1_000_000);

        let run = |tool: &str, args: &[&std::ffi::OsStr]| std::process::Command::new(tool).args(args).output().unwrap();
        let test = run("/usr/bin/unzip", &["-tq".as_ref(), r.output.as_os_str()]);
        assert!(test.status.success(), "{}", String::from_utf8_lossy(&test.stdout));
        for (i, tool) in ["ditto", "ours"].iter().enumerate() {
            let out = d.join(format!("out{i}"));
            fs::create_dir(&out).unwrap();
            if *tool == "ditto" {
                assert!(run("/usr/bin/ditto", &["-x".as_ref(), "-k".as_ref(), r.output.as_os_str(), out.as_os_str()]).status.success());
            } else {
                assert!(extract_zip(&r.output, &out).unwrap().failed.is_empty());
            }
            let same = run("/usr/bin/diff", &["-r".as_ref(), s.as_os_str(), out.join("Mixed é").as_os_str()]);
            assert!(same.status.success(), "{tool}: {}", String::from_utf8_lossy(&same.stdout));
            assert_eq!(fs::read_link(out.join("Mixed é/link")).unwrap(), PathBuf::from("text.txt"));
            // ditto only looks at the coarse time, which counts in steps of two seconds.
            let expected = if *tool == "ditto" { 1_600_000_000 } else { 1_600_000_001 };
            assert_eq!(fs::metadata(out.join("Mixed é/text.txt")).unwrap().mtime(), expected, "{tool}");
        }
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn more_entries_than_an_old_zip_can_count() {
        let d = tmp("count");
        let s = d.join("n");
        fs::create_dir(&s).unwrap();
        for i in 0..66_000 {
            fs::write(s.join(format!("{i}")), b"").unwrap();
        }
        let r = create_zip(&[s], &d).unwrap();
        assert_eq!(crate::archive::catalog(&r.output).unwrap().len(), 66_001);
        let out = std::process::Command::new("/usr/bin/bsdtar").arg("-tf").arg(&r.output).output().unwrap();
        assert_eq!(out.stdout.iter().filter(|b| **b == b'\n').count(), 66_001);
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn several_items_become_archive_zip() {
        let d = tmp("many");
        fs::write(d.join("one.txt"), b"1").unwrap();
        fs::write(d.join("two.txt"), b"2").unwrap();
        let r = create_zip(&[d.join("one.txt"), d.join("two.txt")], &d).unwrap();
        assert_eq!(r.output, d.join("Archive.zip"));
        assert_eq!(r.files, 2);
        fs::remove_dir_all(d).unwrap();
    }
}
