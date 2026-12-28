//! Archives as folders: ZIP, RAR, 7z, tar and others can be walked, measured, and
//! taken apart file by file, without unpacking them first.
//!
//! A place inside an archive is written as if the archive were a folder:
//! `/Users/me/photos.zip/2024/beach.jpg`. `locate` tells such a path from a real one.

mod extract;
mod system;
mod zipdir;

use std::collections::HashMap;
use std::fs::{self, File};
use std::io;
use std::os::macos::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Instant;

pub use extract::{Report, extract, extract_all, open_copy, peek, size_of};

use crate::listing::{Kind, ListError, Listing, RawEntry};
use crate::natural::natural_cmp;
use zipdir::Packed;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Shape {
    Dir,
    File,
    Link,
    /// Devices, pipes and the like: shown, never made.
    Other,
}

/// One entry as the archive describes it.
pub(crate) struct Entry<'a> {
    pub name: &'a str,
    pub shape: Shape,
    pub size: Option<u64>,
    pub modified_ms: i64,
    pub mode: u16,
    pub locked: bool,
}

pub(crate) const LOCKED: &str = "it is protected with a password, and of these only ZIP archives can be opened";

pub(crate) fn stopped() -> io::Error {
    io::Error::new(io::ErrorKind::Interrupted, "cancelled")
}

/// Archives a double-click opens like a folder.
const OPENS: &[&str] = &[
    ".zip", ".rar", ".7z", ".tar", ".tgz", ".tar.gz", ".tbz", ".tbz2", ".tar.bz2", ".txz", ".tar.xz", ".tar.lzma", ".tar.z", ".cbz", ".cbr", ".cb7", ".cab",
    ".lha", ".lzh", ".cpio",
];
/// Files that are archives underneath but have an app of their own: looked into only when asked.
const HOLDS: &[&str] = &[
    ".jar", ".apk", ".ipa", ".aar", ".war", ".epub", ".docx", ".xlsx", ".pptx", ".odt", ".ods", ".odp", ".whl", ".vsix", ".xpi", ".nupkg", ".iso", ".pkg", ".xar",
    ".deb",
];

fn ends_with_any(name: &str, list: &[&str]) -> bool {
    let b = name.as_bytes();
    list.iter().any(|e| b.len() > e.len() && b[b.len() - e.len()..].eq_ignore_ascii_case(e.as_bytes()))
}

/// Whether a file with this name is an archive a double-click should open like a folder.
pub fn opens_as_folder(name: &str) -> bool {
    ends_with_any(name, OPENS)
}

/// Whether a file with this name can be looked into at all.
pub fn can_look_inside(name: &str) -> bool {
    ends_with_any(name, OPENS) || ends_with_any(name, HOLDS)
}

/// The archive's name without its ending: "photos" for "photos.tar.gz".
pub fn stem(name: &str) -> &str {
    let b = name.as_bytes();
    let longest = OPENS.iter().chain(HOLDS).filter(|e| b.len() > e.len() && b[b.len() - e.len()..].eq_ignore_ascii_case(e.as_bytes())).map(|e| e.len()).max();
    &name[..name.len() - longest.unwrap_or(0)]
}

/// Splits a path that leads into an archive: the archive file, and the place in it ("" is its top).
/// None for ordinary paths. Asks the disk only about parts that are named like an archive.
pub fn locate(path: &str) -> Option<(&str, &str)> {
    let mut end = 0;
    for part in path.split('/') {
        end += part.len();
        if can_look_inside(part) {
            match fs::metadata(&path[..end]) {
                Ok(m) if m.is_file() => return Some((&path[..end], path[end..].trim_matches('/'))),
                Ok(_) => {}
                Err(_) => return None,
            }
        }
        end += 1;
    }
    None
}

const ROOT: u32 = 0;

pub(crate) struct Node {
    /// Its name within `Catalog::names`.
    name: (u32, u32),
    pub parent: u32,
    pub shape: Shape,
    pub size: u64,
    pub size_known: bool,
    pub modified_ms: i64,
    pub mode: u16,
    pub locked: bool,
    /// The entry it came from (by position); NONE for a folder the archive only implies.
    pub source: u32,
}
pub(crate) const NONE: u32 = u32::MAX;

/// Everything an archive holds, as a tree.
pub struct Catalog {
    names: String,
    pub(crate) nodes: Vec<Node>,
    /// Children of node n: `kids[first[n]..first[n + 1]]`.
    first: Vec<u32>,
    kids: Vec<u32>,
    /// For a ZIP: where each entry's data is.
    pub(crate) packed: Option<Vec<Packed>>,
    /// Entries whose path leads out of the archive ("../"): never shown, never written.
    pub unsafe_entries: u64,
}

/// A path as it would be written on disk: no "./", no leading "/". None if it leads out.
fn tidy(name: &str) -> Option<std::borrow::Cow<'_, str>> {
    let plain = |s: &str| !s.is_empty() && s != "." && s != "..";
    let t = name.trim_end_matches('/');
    if t.split('/').all(plain) && !t.contains('\0') {
        return Some(t.into());
    }
    if name.contains('\0') || name.split('/').any(|s| s == "..") {
        return None;
    }
    Some(name.split('/').filter(|s| plain(s)).collect::<Vec<_>>().join("/").into())
}

struct Builder {
    names: String,
    nodes: Vec<Node>,
    dirs: HashMap<String, u32>,
    last: (String, u32),
    unsafe_entries: u64,
}

impl Builder {
    fn new() -> Builder {
        let root = Node { name: (0, 0), parent: ROOT, shape: Shape::Dir, size: 0, size_known: true, modified_ms: 0, mode: 0, locked: false, source: NONE };
        Builder { names: String::new(), nodes: vec![root], dirs: HashMap::new(), last: (String::new(), ROOT), unsafe_entries: 0 }
    }

    fn dir(&mut self, path: &str) -> u32 {
        if path == self.last.0 {
            return self.last.1;
        }
        let at = match self.dirs.get(path) {
            Some(&n) => n,
            None => {
                let (up, name) = path.rsplit_once('/').unwrap_or(("", path));
                let parent = if up.is_empty() { ROOT } else { self.dir(up) };
                let n = self.node(name, Node { name: (0, 0), parent, shape: Shape::Dir, size: 0, size_known: true, modified_ms: 0, mode: 0, locked: false, source: NONE });
                self.dirs.insert(path.to_string(), n);
                n
            }
        };
        self.last.0.clear();
        self.last.0.push_str(path);
        self.last.1 = at;
        at
    }

    fn node(&mut self, name: &str, mut n: Node) -> u32 {
        let from = self.names.len() as u32;
        self.names.push_str(name);
        n.name = (from, self.names.len() as u32);
        self.nodes.push(n);
        self.nodes.len() as u32 - 1
    }

    fn add(&mut self, e: Entry<'_>, source: u32) -> io::Result<()> {
        if self.nodes.len() >= (u32::MAX - 2) as usize || self.names.len() + e.name.len() > u32::MAX as usize {
            return Err(io::Error::other("too many entries"));
        }
        let Some(path) = tidy(e.name) else {
            self.unsafe_entries += 1;
            return Ok(());
        };
        if path.is_empty() {
            return Ok(());
        }
        if e.shape == Shape::Dir {
            let n = self.dir(&path) as usize;
            let node = &mut self.nodes[n];
            (node.modified_ms, node.mode, node.source) = (e.modified_ms, e.mode, source);
            return Ok(());
        }
        let (up, name) = path.rsplit_once('/').unwrap_or(("", &path));
        let parent = if up.is_empty() { ROOT } else { self.dir(up) };
        self.node(name, Node {
            name: (0, 0), parent, shape: e.shape, size: e.size.unwrap_or(0), size_known: e.size.is_some(), modified_ms: e.modified_ms, mode: e.mode, locked: e.locked, source,
        });
        Ok(())
    }

    fn finish(mut self, packed: Option<Vec<Packed>>) -> Catalog {
        let n = self.nodes.len();
        let mut first = vec![0u32; n + 1];
        for node in &self.nodes[1..] {
            first[node.parent as usize + 1] += 1;
        }
        for i in 0..n {
            first[i + 1] += first[i];
        }
        let mut next = first.clone();
        let mut kids = vec![0u32; n - 1];
        for i in 1..n {
            let p = self.nodes[i].parent as usize;
            kids[next[p] as usize] = i as u32;
            next[p] += 1;
        }
        // The same name twice in one folder: the later one counts, as it would when unpacking.
        let names = &self.names;
        for p in 0..n {
            let range = first[p] as usize..first[p + 1] as usize;
            if range.len() < 2 {
                continue;
            }
            let name = |k: u32| { let (a, b) = self.nodes[k as usize].name; &names[a as usize..b as usize] };
            let mut seen: HashMap<&str, u32> = HashMap::with_capacity(range.len());
            let doubles: Vec<u32> = kids[range].iter().filter_map(|&k| seen.insert(name(k), k)).collect();
            drop(seen);
            for k in doubles {
                self.nodes[k as usize].parent = NONE;
            }
        }
        // A folder's parent always comes before it, so one pass from the end adds everything up.
        for i in (1..n).rev() {
            let (size, parent) = (self.nodes[i].size, self.nodes[i].parent);
            if parent != NONE {
                self.nodes[parent as usize].size += size;
            }
        }
        Catalog { names: self.names, nodes: self.nodes, first, kids, packed, unsafe_entries: self.unsafe_entries }
    }
}

impl Catalog {
    pub fn read(archive: &Path) -> io::Result<Catalog> {
        let file = File::open(archive)?;
        let mut magic = [0u8; 4];
        let _ = std::os::unix::fs::FileExt::read_at(&file, &mut magic, 0)?;
        // By what is in the file, not by its name: a ".cbr" is often a ZIP. A ZIP may also
        // have a program in front of it, so its table is looked for unless it is clearly something else.
        if !matches!(&magic, b"Rar!" | b"7z\xbc\xaf" | [0x1f, 0x8b, ..] | b"BZh9" | b"\xfd7zX" | b"MSCF" | b"xar!") {
            let mut b = Builder::new();
            let mut packed = Vec::new();
            let mut full = Ok(());
            let read = zipdir::read(&file, |e, p| {
                if full.is_ok() {
                    full = b.add(e, packed.len() as u32);
                    packed.push(p);
                }
            });
            match read {
                Ok(()) => return full.map(|()| b.finish(Some(packed))),
                Err(e) if &magic == b"PK\x03\x04" => return Err(e),
                Err(_) => {}
            }
        }
        let mut b = Builder::new();
        let mut r = system::Reader::open(archive, None)?;
        let mut source = 0;
        let locked = |e: io::Error| if e.to_string().contains("ncrypt") { io::Error::other(LOCKED) } else { e };
        while let Some(item) = r.next().map_err(locked)? {
            b.add(item.entry(), source)?;
            source += 1;
        }
        Ok(b.finish(None))
    }

    /// How many entries there are, folders included.
    pub fn len(&self) -> usize {
        self.nodes.len() - 1
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    pub(crate) fn name(&self, n: u32) -> &str {
        let (a, b) = self.nodes[n as usize].name;
        &self.names[a as usize..b as usize]
    }

    pub(crate) fn children(&self, n: u32) -> impl Iterator<Item = u32> + '_ {
        let range = self.first[n as usize] as usize..self.first[n as usize + 1] as usize;
        self.kids[range].iter().copied().filter(|&k| self.nodes[k as usize].parent != NONE)
    }

    /// Its place in the archive, "a/b.txt".
    pub(crate) fn path(&self, n: u32) -> String {
        match self.nodes[n as usize].parent {
            _ if n == ROOT => String::new(),
            ROOT => self.name(n).to_string(),
            up => format!("{}/{}", self.path(up), self.name(n)),
        }
    }

    /// The node at a place in the archive ("" is its top).
    pub(crate) fn find(&self, inner: &str) -> Option<u32> {
        inner.split('/').filter(|s| !s.is_empty()).try_fold(ROOT, |n, part| {
            self.children(n).find(|&k| self.name(k) == part).or_else(|| {
                // "é" can be written in two ways that look the same; a typed path may have the other one.
                let whole = |s: &str| system::composed(s.to_string());
                let wanted = (!part.is_ascii()).then(|| whole(part))?;
                self.children(n).find(|&k| !self.name(k).is_ascii() && whole(self.name(k)) == wanted)
            })
        })
    }

    /// `n` with everything under it, folders before what is in them.
    pub(crate) fn walk(&self, n: u32, each: &mut dyn FnMut(u32)) {
        let mut stack = vec![n];
        while let Some(n) = stack.pop() {
            each(n);
            stack.extend(self.children(n));
        }
    }

    fn list(&self, n: u32, shown: String, parent: Option<String>, show_hidden: bool) -> Listing {
        let mut l = Listing::default();
        (l.path, l.parent) = (shown, parent);
        for k in self.children(n) {
            let node = &self.nodes[k as usize];
            let name = self.name(k);
            // What macOS puts beside the real files is no more use here than on disk.
            if !show_hidden && name == "__MACOSX" {
                continue;
            }
            let kind = match node.shape {
                Shape::Dir => Kind::Dir,
                Shape::File => Kind::File,
                Shape::Link => Kind::Symlink,
                Shape::Other => Kind::Other,
            };
            let raw = RawEntry {
                name: name.to_string(), kind, size: node.size, modified_ms: node.modified_ms, created_ms: node.modified_ms, added_ms: node.modified_ms,
                flags: 0, file_id: k as u64, links: 1, alloc: None, private: None, clone_id: 0, dev: 0,
            };
            l.push_sealed(raw, show_hidden, node.size_known);
        }
        l
    }
}

struct Cached {
    archive: PathBuf,
    stamp: (i64, i64, u64, u64),
    catalog: Arc<Catalog>,
}
/// The archives looked into last, newest first: walking around in one reads it once.
static OPEN: Mutex<Vec<Cached>> = Mutex::new(Vec::new());
const KEEP: usize = 6;
/// Entries kept in all: the catalogs of a few huge archives would otherwise stay in memory.
const KEEP_ENTRIES: usize = 2_000_000;

fn stamp(archive: &Path) -> io::Result<(i64, i64, u64, u64)> {
    let m = fs::metadata(archive)?;
    Ok((m.st_mtime(), m.st_mtime_nsec(), m.st_size(), m.st_ino()))
}

/// The contents of an archive, read again only when the file has changed.
pub fn catalog(archive: &Path) -> io::Result<Arc<Catalog>> {
    let now = stamp(archive)?;
    let lock = || OPEN.lock().unwrap_or_else(|p| p.into_inner());
    {
        let mut open = lock();
        if let Some(i) = open.iter().position(|c| c.archive == archive) {
            let c = open.remove(i);
            if c.stamp == now {
                let catalog = c.catalog.clone();
                open.insert(0, c);
                return Ok(catalog);
            }
        }
    }
    let catalog = Arc::new(Catalog::read(archive)?);
    let mut dropped = Vec::new();
    {
        let mut open = lock();
        open.insert(0, Cached { archive: archive.to_path_buf(), stamp: now, catalog: catalog.clone() });
        let mut entries = 0;
        let keep = open.iter().enumerate().take_while(|(i, c)| { entries += c.catalog.len(); *i == 0 || (*i < KEEP && entries <= KEEP_ENTRIES) }).count();
        dropped.extend(open.drain(keep..));
    }
    Ok(catalog)
}

/// Lists a folder inside an archive. None if `path` does not lead into one.
pub(crate) fn list(path: &str, show_hidden: bool) -> Option<Result<Listing, ListError>> {
    let t = Instant::now();
    let (archive, inner) = locate(path)?;
    let err = |message: String| ListError { path: path.to_string(), message };
    Some((|| {
        let real = fs::canonicalize(archive).map_err(|e| err(e.to_string()))?;
        let c = catalog(&real).map_err(|e| err(e.to_string()))?;
        let n = c.find(inner).ok_or_else(|| err("No such file or directory".into()))?;
        if c.nodes[n as usize].shape != Shape::Dir {
            return Err(err("not a folder".into()));
        }
        let shown = if inner.is_empty() { real.to_string_lossy().into_owned() } else { format!("{}/{inner}", real.display()) };
        let parent = shown.rsplit_once('/').map(|(up, _)| up.to_string());
        let mut l = c.list(n, shown, parent, show_hidden);
        l.list_micros = t.elapsed().as_micros() as u64;
        l.set_view(crate::SortField::Name, false, "");
        Ok(l)
    })())
}

/// The folders in a folder of an archive, in display order.
pub(crate) fn subfolders(path: &str, show_hidden: bool) -> Option<Result<Vec<String>, ListError>> {
    Some(list(path, show_hidden)?.map(|l| {
        let mut names: Vec<String> = (0..l.len()).filter_map(|i| l.row(i)).filter(|r| r.kind == Kind::Dir).map(|r| r.name.to_string()).collect();
        names.sort_unstable_by(|a, b| natural_cmp(a, b));
        names
    }))
}

#[cfg(test)]
mod tests;
