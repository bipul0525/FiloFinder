//! libarchive, which is part of macOS: RAR, 7z, tar and the rest, and ZIPs with a password.

use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::io;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

use super::{Entry, Shape};

#[repr(C)]
struct Raw {
    _private: [u8; 0],
}
#[repr(C)]
struct RawEntry {
    _private: [u8; 0],
}

const EOF: c_int = 1;
const OK: c_int = 0;
const WARN: c_int = -20;

#[link(name = "archive")]
unsafe extern "C" {
    fn archive_read_new() -> *mut Raw;
    fn archive_read_free(a: *mut Raw) -> c_int;
    fn archive_read_support_filter_all(a: *mut Raw) -> c_int;
    fn archive_read_support_format_all(a: *mut Raw) -> c_int;
    fn archive_read_add_passphrase(a: *mut Raw, p: *const c_char) -> c_int;
    fn archive_read_open_filename(a: *mut Raw, path: *const c_char, block: usize) -> c_int;
    fn archive_read_next_header(a: *mut Raw, e: *mut *mut RawEntry) -> c_int;
    fn archive_read_data_block(a: *mut Raw, buf: *mut *const c_void, len: *mut usize, offset: *mut i64) -> c_int;
    fn archive_error_string(a: *mut Raw) -> *const c_char;
    fn archive_entry_pathname(e: *mut RawEntry) -> *const c_char;
    fn archive_entry_pathname_utf8(e: *mut RawEntry) -> *const c_char;
    fn archive_entry_symlink(e: *mut RawEntry) -> *const c_char;
    fn archive_entry_symlink_utf8(e: *mut RawEntry) -> *const c_char;
    fn archive_entry_hardlink(e: *mut RawEntry) -> *const c_char;
    fn archive_entry_hardlink_utf8(e: *mut RawEntry) -> *const c_char;
    fn archive_entry_size(e: *mut RawEntry) -> i64;
    fn archive_entry_size_is_set(e: *mut RawEntry) -> c_int;
    fn archive_entry_mtime(e: *mut RawEntry) -> libc::time_t;
    fn archive_entry_mode(e: *mut RawEntry) -> libc::mode_t;
    fn archive_entry_is_encrypted(e: *mut RawEntry) -> c_int;
}

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFStringCreateWithBytes(alloc: *const c_void, bytes: *const u8, len: isize, encoding: u32, external: u8) -> *const c_void;
    fn CFStringCreateMutableCopy(alloc: *const c_void, max: isize, s: *const c_void) -> *mut c_void;
    fn CFStringNormalize(s: *mut c_void, form: isize);
    fn CFStringGetCString(s: *const c_void, buf: *mut c_char, size: isize, encoding: u32) -> u8;
    fn CFRelease(o: *const c_void);
}

/// "ü" as one letter. From some kinds of archive libarchive hands it over as "u" and a separate
/// accent, which looks the same here but is a different name to other systems and to git.
pub(crate) fn composed(s: String) -> String {
    const UTF8: u32 = 0x0800_0100;
    if s.is_ascii() {
        return s;
    }
    let mut buf = vec![0u8; s.len() * 3 + 1];
    // SAFETY: lengths match their buffers, and everything created is released.
    unsafe {
        let from = CFStringCreateWithBytes(std::ptr::null(), s.as_ptr(), s.len() as isize, UTF8, 0);
        if from.is_null() {
            return s;
        }
        let to = CFStringCreateMutableCopy(std::ptr::null(), 0, from);
        CFRelease(from);
        if to.is_null() {
            return s;
        }
        CFStringNormalize(to, 2); // form C
        let ok = CFStringGetCString(to, buf.as_mut_ptr().cast(), buf.len() as isize, UTF8) != 0;
        CFRelease(to);
        if !ok {
            return s;
        }
    }
    buf.truncate(buf.iter().position(|&b| b == 0).unwrap_or(0));
    String::from_utf8(buf).unwrap_or(s)
}

/// One pass through an archive, from its first entry to its last.
pub(crate) struct Reader {
    a: *mut Raw,
    entry: *mut RawEntry,
    /// The locale this thread had. Names are only turned into text under a UTF-8 one.
    locale: libc::locale_t,
    ours: libc::locale_t,
}

fn text(utf8: *const c_char, raw: *const c_char) -> Option<String> {
    // SAFETY: libarchive returns null or a NUL-terminated string that lives as long as the entry.
    let c = unsafe { if !utf8.is_null() { CStr::from_ptr(utf8) } else if !raw.is_null() { CStr::from_ptr(raw) } else { return None } };
    Some(String::from_utf8_lossy(c.to_bytes()).into_owned())
}

impl Reader {
    pub fn open(path: &Path, password: Option<&str>) -> io::Result<Reader> {
        let c = CString::new(path.as_os_str().as_bytes())?;
        // SAFETY: plain libc calls; the locale made here is freed in drop.
        let (ours, locale) = unsafe {
            let ours = libc::newlocale(libc::LC_CTYPE_MASK, c"en_US.UTF-8".as_ptr(), std::ptr::null_mut());
            (ours, libc::uselocale(ours))
        };
        // SAFETY: the archive is freed in drop, and every call gets valid pointers.
        unsafe {
            let r = Reader { a: archive_read_new(), entry: std::ptr::null_mut(), locale, ours };
            if r.a.is_null() {
                return Err(io::Error::other("out of memory"));
            }
            archive_read_support_filter_all(r.a);
            archive_read_support_format_all(r.a);
            if let Some(p) = password.and_then(|p| CString::new(p).ok()) {
                archive_read_add_passphrase(r.a, p.as_ptr());
            }
            if archive_read_open_filename(r.a, c.as_ptr(), 1 << 18) != OK {
                return Err(r.error());
            }
            Ok(r)
        }
    }

    fn error(&self) -> io::Error {
        // SAFETY: as in `text`.
        let message = text(std::ptr::null(), unsafe { archive_error_string(self.a) }).unwrap_or_else(|| "this archive could not be read".into());
        io::Error::other(message)
    }

    /// Moves on to the next entry; None at the end.
    pub fn next(&mut self) -> io::Result<Option<Item>> {
        // SAFETY: valid archive; the entry pointer is only used until the next call.
        unsafe {
            match archive_read_next_header(self.a, &mut self.entry) {
                EOF => return Ok(None),
                OK | WARN => {}
                _ => return Err(self.error()),
            }
            let e = self.entry;
            let mode = archive_entry_mode(e) as u32;
            let link = text(archive_entry_symlink_utf8(e), archive_entry_symlink(e));
            Ok(Some(Item {
                name: composed(text(archive_entry_pathname_utf8(e), archive_entry_pathname(e)).unwrap_or_default()),
                shape: match mode & 0o170000 {
                    0o040000 => Shape::Dir,
                    0o120000 => Shape::Link,
                    0o100000 | 0 => Shape::File,
                    _ => Shape::Other,
                },
                size: (archive_entry_size_is_set(e) != 0).then(|| archive_entry_size(e).max(0) as u64),
                modified_ms: archive_entry_mtime(e) as i64 * 1000,
                mode: (mode & 0o777) as u16,
                locked: archive_entry_is_encrypted(e) != 0,
                link,
                same_as: text(archive_entry_hardlink_utf8(e), archive_entry_hardlink(e)).map(composed),
            }))
        }
    }

    /// The next piece of the entry's data and where in the file it goes; None at its end.
    pub fn block(&mut self) -> io::Result<Option<(&[u8], u64)>> {
        let (mut buf, mut len, mut offset) = (std::ptr::null(), 0usize, 0i64);
        // SAFETY: the returned block is valid until the next call, which needs `&mut self`.
        unsafe {
            match archive_read_data_block(self.a, &mut buf, &mut len, &mut offset) {
                EOF => Ok(None),
                OK | WARN if len == 0 => Ok(Some((&[], offset as u64))),
                OK | WARN => Ok(Some((std::slice::from_raw_parts(buf.cast(), len), offset as u64))),
                _ => Err(self.error()),
            }
        }
    }
}

impl Drop for Reader {
    fn drop(&mut self) {
        // SAFETY: everything here was made in `open` on this thread.
        unsafe {
            if !self.a.is_null() {
                archive_read_free(self.a);
            }
            libc::uselocale(self.locale);
            if !self.ours.is_null() {
                libc::freelocale(self.ours);
            }
        }
    }
}

pub(crate) struct Item {
    pub name: String,
    pub shape: Shape,
    pub size: Option<u64>,
    pub modified_ms: i64,
    pub mode: u16,
    pub locked: bool,
    /// Where a symbolic link points.
    pub link: Option<String>,
    /// The earlier entry this one is a second name of (tar).
    pub same_as: Option<String>,
}

impl Item {
    pub fn entry(&self) -> Entry<'_> {
        Entry { name: &self.name, shape: self.shape, size: self.size, modified_ms: self.modified_ms, mode: self.mode, locked: self.locked }
    }
}
