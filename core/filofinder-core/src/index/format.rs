//! The on-disk index of one volume: a single file, read through `mmap`.
//!
//! Layout (little-endian, every section 8-byte aligned):
//!
//!   Header · root path · entries · dirs · names
//!
//! - `entries[0]` is the volume's root. A directory's children are stored
//!   next to each other, sorted by name, so a path is resolved with one
//!   binary search per component and a subtree is a set of ranges.
//! - Names are stored once, in entry order, in one blob. A search is a scan
//!   of that blob; the entry a hit belongs to is found by binary search.
//! - `dirs` holds what only folders have: where their children are, and
//!   their totals (size, space on disk, number of files below).
//!
//! The file is never modified in place. Changes since it was written live in
//! an in-memory overlay (see `overlay.rs`) and are merged into a new file
//! from time to time.

use std::fs::File;
use std::io;
use std::os::fd::AsRawFd;
use std::path::Path;

pub const MAGIC: [u8; 8] = *b"FFINDEX3";

pub const F_DIR: u8 = 1;
pub const F_PACKAGE: u8 = 1 << 1;
pub const F_SYMLINK: u8 = 1 << 2;
pub const F_HIDDEN: u8 = 1 << 3;
/// Contents are not on this Mac (cloud placeholder).
pub const F_DATALESS: u8 = 1 << 4;
/// A folder the index did not look inside (another volume, a cloud
/// placeholder, an excluded location).
pub const F_OPAQUE: u8 = 1 << 5;
/// Somewhere below a hidden folder or inside a package (an app's innards).
pub const F_BURIED: u8 = 1 << 7;

/// Coarse file kinds, for filters ("images", "videos") and ranking.
pub mod class {
    pub const OTHER: u8 = 0;
    pub const IMAGE: u8 = 1;
    pub const VIDEO: u8 = 2;
    pub const AUDIO: u8 = 3;
    pub const DOCUMENT: u8 = 4;
    pub const ARCHIVE: u8 = 5;
    pub const CODE: u8 = 6;
    pub const APP: u8 = 7;
    pub const INSTALLER: u8 = 8;
    pub const FOLDER: u8 = 9;
}

pub fn class_of(name: &str, flags: u8) -> u8 {
    let ext = match name.rfind('.') {
        Some(i) if i > 0 => name[i + 1..].to_ascii_lowercase(),
        _ => String::new(),
    };
    if flags & F_DIR != 0 {
        return if ext == "app" { class::APP } else if flags & F_PACKAGE != 0 { class::OTHER } else { class::FOLDER };
    }
    match ext.as_str() {
        "jpg" | "jpeg" | "png" | "gif" | "webp" | "bmp" | "svg" | "ico" | "avif" | "heic" | "heif" | "tif" | "tiff" | "raw" | "cr2"
        | "nef" | "arw" | "dng" | "psd" => class::IMAGE,
        "mp4" | "mov" | "m4v" | "mkv" | "avi" | "webm" | "wmv" | "flv" | "mpg" | "mpeg" | "3gp" => class::VIDEO,
        "mp3" | "m4a" | "wav" | "aac" | "flac" | "ogg" | "aiff" | "aif" | "opus" | "wma" => class::AUDIO,
        "pdf" | "doc" | "docx" | "xls" | "xlsx" | "ppt" | "pptx" | "pages" | "numbers" | "key" | "txt" | "rtf" | "md" | "csv" | "epub"
        | "odt" | "ods" => class::DOCUMENT,
        "zip" | "rar" | "7z" | "tar" | "gz" | "tgz" | "bz2" | "xz" | "zst" => class::ARCHIVE,
        "dmg" | "pkg" | "iso" | "mpkg" => class::INSTALLER,
        "rs" | "swift" | "c" | "h" | "cpp" | "hpp" | "m" | "mm" | "js" | "ts" | "tsx" | "jsx" | "py" | "rb" | "go" | "java" | "kt"
        | "sh" | "zsh" | "json" | "yaml" | "yml" | "toml" | "html" | "css" | "scss" | "sql" | "php" | "lua" | "xml" => class::CODE,
        _ => class::OTHER,
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct Header {
    pub magic: [u8; 8],
    pub entry_count: u32,
    pub dir_count: u32,
    pub root_len: u32,
    pub _pad: u32,
    pub names_len: u64,
    /// The file-system event the index is current up to.
    pub event_id: u64,
    /// Unix seconds.
    pub built_at: i64,
    /// Identifies the volume's event history; if it changes, history was
    /// lost and the index has to be rebuilt.
    pub fs_uuid: [u8; 16],
    pub _reserved: [u8; 16],
}

#[repr(C)]
#[derive(Clone, Copy, Default, Debug)]
pub struct Entry {
    /// Entry index of the containing folder (`u32::MAX` for the root).
    pub parent: u32,
    pub name_off: u32,
    /// Files: logical size in bytes. Folders: index into `dirs`.
    pub size: u64,
    /// Modified, Unix seconds.
    pub mtime: u32,
    pub name_len: u8,
    pub flags: u8,
    pub class: u8,
    pub _pad: u8,
}

#[repr(C)]
#[derive(Clone, Copy, Default, Debug)]
pub struct DirRec {
    pub entry: u32,
    pub first_child: u32,
    pub child_count: u32,
    /// Files anywhere below.
    pub files: u32,
    /// Logical bytes of everything below.
    pub size: u64,
    /// Space on disk of everything below (shared data counted once).
    pub disk: u64,
    /// Space on disk of the files directly inside.
    pub direct_disk: u64,
    pub inode: u64,
}

const _: () = assert!(std::mem::size_of::<Header>() == 80);
const _: () = assert!(std::mem::size_of::<Entry>() == 24);
const _: () = assert!(std::mem::size_of::<DirRec>() == 48);

pub fn pad8(n: usize) -> usize {
    (n + 7) & !7
}

/// A read-only memory map of a file.
pub struct Map {
    ptr: *mut u8,
    len: usize,
    /// Which file this is (device, inode): another one can take its name.
    pub file_id: (u64, u64),
}

// SAFETY: the mapping is read-only and private; sharing the pointer is safe.
unsafe impl Send for Map {}
unsafe impl Sync for Map {}

pub fn file_id(meta: &std::fs::Metadata) -> (u64, u64) {
    use std::os::unix::fs::MetadataExt;
    (meta.dev(), meta.ino())
}

impl Map {
    pub fn open(path: &Path) -> io::Result<Map> {
        let file = File::open(path)?;
        let meta = file.metadata()?;
        let len = meta.len() as usize;
        if len == 0 {
            return Err(io::Error::new(io::ErrorKind::InvalidData, "empty index file"));
        }
        // SAFETY: valid fd and length; the file stays mapped after `file` closes.
        let ptr = unsafe { libc::mmap(std::ptr::null_mut(), len, libc::PROT_READ, libc::MAP_PRIVATE, file.as_raw_fd(), 0) };
        if ptr == libc::MAP_FAILED {
            return Err(io::Error::last_os_error());
        }
        Ok(Map { ptr: ptr as *mut u8, len, file_id: file_id(&meta) })
    }

    pub fn bytes(&self) -> &[u8] {
        // SAFETY: the mapping is `len` bytes and lives as long as `self`.
        unsafe { std::slice::from_raw_parts(self.ptr, self.len) }
    }
}

impl Drop for Map {
    fn drop(&mut self) {
        // SAFETY: mapped in `open` with this length.
        unsafe { libc::munmap(self.ptr as *mut libc::c_void, self.len) };
    }
}

/// A growable buffer with a fixed capacity, backed by its own anonymous
/// memory map instead of the allocator.
///
/// Building an index needs a few buffers of 50–100 MB for a moment. The
/// system allocator keeps blocks that size cached after they are freed, and
/// they keep counting towards the app's memory. Memory mapped here goes
/// straight back to the system when the buffer is dropped.
pub struct MapVec<T: Copy> {
    ptr: *mut T,
    len: usize,
    cap: usize,
}

// SAFETY: owns its memory exclusively, like Vec.
unsafe impl<T: Copy + Send> Send for MapVec<T> {}

impl<T: Copy> MapVec<T> {
    pub fn with_capacity(cap: usize) -> MapVec<T> {
        let cap = cap.max(1);
        let bytes = cap * std::mem::size_of::<T>();
        // SAFETY: anonymous private mapping; checked below.
        let ptr = unsafe { libc::mmap(std::ptr::null_mut(), bytes, libc::PROT_READ | libc::PROT_WRITE, libc::MAP_PRIVATE | libc::MAP_ANON, -1, 0) };
        assert!(ptr != libc::MAP_FAILED, "out of memory building the index");
        MapVec { ptr: ptr as *mut T, len: 0, cap }
    }

    pub fn push(&mut self, value: T) {
        assert!(self.len < self.cap, "index buffer overflow");
        // SAFETY: in bounds (checked), and the mapping is writable.
        unsafe { self.ptr.add(self.len).write(value) };
        self.len += 1;
    }

    pub fn extend_from_slice(&mut self, values: &[T]) {
        assert!(self.len + values.len() <= self.cap, "index buffer overflow");
        // SAFETY: in bounds (checked); source and destination cannot overlap.
        unsafe { std::ptr::copy_nonoverlapping(values.as_ptr(), self.ptr.add(self.len), values.len()) };
        self.len += values.len();
    }

    pub fn len(&self) -> usize {
        self.len
    }

    pub fn is_empty(&self) -> bool {
        self.len == 0
    }
}

impl<T: Copy> std::ops::Deref for MapVec<T> {
    type Target = [T];
    fn deref(&self) -> &[T] {
        // SAFETY: `len` elements were initialised by push/extend.
        unsafe { std::slice::from_raw_parts(self.ptr, self.len) }
    }
}

impl<T: Copy> std::ops::DerefMut for MapVec<T> {
    fn deref_mut(&mut self) -> &mut [T] {
        // SAFETY: as above, and `self` is borrowed mutably.
        unsafe { std::slice::from_raw_parts_mut(self.ptr, self.len) }
    }
}

impl<T: Copy> Drop for MapVec<T> {
    fn drop(&mut self) {
        // SAFETY: mapped in `with_capacity` with this size.
        unsafe { libc::munmap(self.ptr as *mut libc::c_void, self.cap * std::mem::size_of::<T>()) };
    }
}

/// An index file, opened.
pub struct Base {
    pub(crate) map: Map,
    pub header: Header,
    pub root: String,
    entries_off: usize,
    dirs_off: usize,
    names_off: usize,
}

impl Base {
    pub fn open(path: &Path) -> io::Result<Base> {
        let bad = |m: &str| io::Error::new(io::ErrorKind::InvalidData, m.to_string());
        let map = Map::open(path)?;
        let bytes = map.bytes();
        let hsize = std::mem::size_of::<Header>();
        if bytes.len() < hsize {
            return Err(bad("index file too short"));
        }
        // SAFETY: length checked; Header is plain data; mmap memory is page-aligned.
        let header: Header = unsafe { std::ptr::read(bytes.as_ptr() as *const Header) };
        if header.magic != MAGIC {
            return Err(bad("not an index file of this version"));
        }
        let root_end = hsize + header.root_len as usize;
        let entries_off = pad8(root_end);
        let dirs_off = entries_off + header.entry_count as usize * std::mem::size_of::<Entry>();
        let names_off = dirs_off + header.dir_count as usize * std::mem::size_of::<DirRec>();
        if names_off + header.names_len as usize > bytes.len() || header.entry_count == 0 || header.dir_count == 0 {
            return Err(bad("index file is truncated"));
        }
        let root = String::from_utf8_lossy(&bytes[hsize..root_end]).into_owned();
        Ok(Base { map, header, root, entries_off, dirs_off, names_off })
    }

    pub fn entries(&self) -> &[Entry] {
        // SAFETY: bounds validated in `open`; offset is 8-aligned in a page-aligned map.
        unsafe {
            std::slice::from_raw_parts(self.map.bytes().as_ptr().add(self.entries_off) as *const Entry, self.header.entry_count as usize)
        }
    }

    pub fn dirs(&self) -> &[DirRec] {
        // SAFETY: as above.
        unsafe { std::slice::from_raw_parts(self.map.bytes().as_ptr().add(self.dirs_off) as *const DirRec, self.header.dir_count as usize) }
    }

    pub fn names(&self) -> &[u8] {
        &self.map.bytes()[self.names_off..self.names_off + self.header.names_len as usize]
    }

    pub fn name(&self, e: &Entry) -> &str {
        let n = self.names();
        // SAFETY: names are written as UTF-8 by the builder.
        unsafe { std::str::from_utf8_unchecked(&n[e.name_off as usize..e.name_off as usize + e.name_len as usize]) }
    }

    /// The children of folder `dir` (entry indexes), sorted by name.
    pub fn children(&self, dir: u32) -> std::ops::Range<u32> {
        let d = &self.dirs()[dir as usize];
        d.first_child..d.first_child + d.child_count
    }

    /// The child of `dir` called `name`, if any.
    pub fn child(&self, dir: u32, name: &str) -> Option<u32> {
        let range = self.children(dir);
        let entries = &self.entries()[range.start as usize..range.end as usize];
        entries.binary_search_by(|e| self.name(e).as_bytes().cmp(name.as_bytes())).ok().map(|i| range.start + i as u32)
    }

    /// The entry a byte offset in the names blob belongs to.
    pub fn entry_at_name_offset(&self, off: u32) -> u32 {
        (self.entries().partition_point(|e| e.name_off <= off) - 1) as u32
    }
}

/// Removes what a crash in the middle of `write_file` left behind (an hour
/// is far longer than writing takes).
fn clear_partial(path: &Path) {
    let (Some(dir), Some(stem)) = (path.parent(), path.file_stem()) else { return };
    let start = format!("{}.ffidx-partial", stem.to_string_lossy());
    for e in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        if e.file_name().to_string_lossy().starts_with(&start)
            && e.metadata().and_then(|m| m.modified()).is_ok_and(|t| t.elapsed().is_ok_and(|a| a.as_secs() > 3600))
        {
            let _ = std::fs::remove_file(e.path());
        }
    }
}

/// Writes an index file atomically (temporary name, then rename).
pub fn write_file(path: &Path, header: &Header, root: &str, entries: &[Entry], dirs: &[DirRec], names: &[u8]) -> io::Result<()> {
    use std::io::Write;
    clear_partial(path);
    // Two copies of the app can be at this at the same time: each has its own.
    let tmp = path.with_extension(format!("ffidx-partial-{}", std::process::id()));
    let mut out = io::BufWriter::with_capacity(4 << 20, File::create(&tmp)?);
    // SAFETY: all three are repr(C) plain data without padding bytes that matter.
    let as_bytes = |ptr: *const u8, len: usize| unsafe { std::slice::from_raw_parts(ptr, len) };
    out.write_all(as_bytes(header as *const Header as *const u8, std::mem::size_of::<Header>()))?;
    out.write_all(root.as_bytes())?;
    let hsize = std::mem::size_of::<Header>() + root.len();
    out.write_all(&[0u8; 8][..pad8(hsize) - hsize])?;
    out.write_all(as_bytes(entries.as_ptr() as *const u8, std::mem::size_of_val(entries)))?;
    out.write_all(as_bytes(dirs.as_ptr() as *const u8, std::mem::size_of_val(dirs)))?;
    out.write_all(names)?;
    out.into_inner().map_err(|e| e.into_error())?.sync_all()?;
    std::fs::rename(&tmp, path)
}
