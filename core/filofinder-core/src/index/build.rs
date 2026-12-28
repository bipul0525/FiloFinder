//! Building an index: walk the volume on several threads, then lay the
//! result out in the on-disk order (see `format.rs`).

use std::collections::{HashSet, VecDeque};
use std::io;
use std::path::Path;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::time::Instant;

use super::format::*;
use crate::bulk::{Detail, read_dir_bulk};
use crate::listing::{Kind, RawEntry, SF_DATALESS, UF_HIDDEN, is_package};

pub(crate) const NO_CHILD: u32 = u32::MAX;
/// The folder should be looked into; the caller gives it a token.
pub(crate) const DESCEND: u32 = u32::MAX - 1;

/// One item of a folder, as listed.
#[derive(Clone, Copy)]
pub(crate) struct Item {
    pub name_off: u32,
    pub name_len: u8,
    pub flags: u8,
    pub mtime: u32,
    pub size: u64,
    /// Folders: the token of their own block, `DESCEND` or `NO_CHILD`.
    pub child: u32,
    pub inode: u64,
}

/// The contents of one folder.
#[derive(Default)]
pub(crate) struct Block {
    pub items: Vec<Item>,
    pub names: Vec<u8>,
    /// Space on disk of the files directly inside.
    pub direct_disk: u64,
}

impl Block {
    pub fn name(&self, item: &Item) -> &str {
        // SAFETY: only whole UTF-8 strings are pushed.
        unsafe { std::str::from_utf8_unchecked(&self.names[item.name_off as usize..item.name_off as usize + item.name_len as usize]) }
    }

    pub fn push(&mut self, name: &str, flags: u8, mtime: u32, size: u64, child: u32, inode: u64) {
        let name_off = self.names.len() as u32;
        self.names.extend_from_slice(name.as_bytes());
        self.items.push(Item { name_off, name_len: name.len() as u8, flags, mtime, size, child, inode });
    }
}

/// What a walk needs to know besides the folder it is listing.
pub struct ScanCtx {
    /// Folders on any other device are other volumes: listed, not entered.
    pub(crate) allowed_devs: Vec<i32>,
    /// Absolute paths not to enter.
    pub(crate) exclude: Vec<String>,
    /// Clone groups whose shared data has been counted already.
    pub(crate) clones: Mutex<HashSet<u64>>,
}

impl ScanCtx {
    pub fn new(root: &str, exclude: Vec<String>, also_devices_of: &[String]) -> ScanCtx {
        use std::os::unix::fs::MetadataExt;
        let mut allowed_devs = Vec::new();
        for p in std::iter::once(root).chain(also_devices_of.iter().map(String::as_str)) {
            if let Ok(m) = std::fs::metadata(p) {
                allowed_devs.push(m.dev() as i32);
            }
        }
        ScanCtx { allowed_devs, exclude, clones: Mutex::new(HashSet::new()) }
    }

    /// Whether `root` is still the volume this walk began on. When a drive
    /// is pulled out, an empty folder can be left where it was: that is not
    /// a drive from which everything was deleted.
    pub fn still_there(&self, root: &str) -> bool {
        use std::os::unix::fs::MetadataExt;
        std::fs::metadata(root).is_ok_and(|m| self.allowed_devs.first() == Some(&(m.dev() as i32)))
    }

    /// Space on disk to count for one file.
    ///
    /// Hard links are several names for one file: each name counts an
    /// equal share, so the names add up to the file exactly once and a
    /// folder's size does not depend on the order things were read in.
    /// Data shared between clones (or with a snapshot) is counted once,
    /// for the first file seen; the others count only what is theirs alone.
    fn disk(&self, e: &RawEntry) -> u64 {
        let alloc = e.alloc.unwrap_or_else(|| e.size.div_ceil(4096) * 4096);
        let private = e.private.unwrap_or(alloc).min(alloc);
        // What this file shares with its clones, and what is its alone.
        let shared = if e.clone_id != 0 { alloc - private } else { 0 };
        let mut disk = (alloc - shared) / e.links.max(1) as u64;
        if shared > 0 && self.clones.lock().unwrap().insert(e.clone_id) {
            disk += shared;
        }
        disk
    }
}

/// Lists one folder into a block. Folders to look into are marked `DESCEND`.
pub(crate) fn list_block(path: &str, ctx: &ScanCtx) -> io::Result<Block> {
    let mut block = Block::default();
    let mut unreadable = 0u32;
    let prefix = if path == "/" { String::new() } else { path.to_string() };
    let mut sink = |e: RawEntry| {
        if e.name.len() > 255 || e.name == "Icon\r" {
            return;
        }
        let mut flags = 0u8;
        if e.name.starts_with('.') || e.flags & UF_HIDDEN != 0 {
            flags |= F_HIDDEN;
        }
        let dataless = e.flags & SF_DATALESS != 0;
        if dataless {
            flags |= F_DATALESS;
        }
        let mtime = (e.modified_ms / 1000).clamp(0, u32::MAX as i64) as u32;
        match e.kind {
            Kind::Dir => {
                flags |= F_DIR;
                if is_package(&e.name) {
                    flags |= F_PACKAGE;
                }
                let other_volume = e.dev != 0 && !ctx.allowed_devs.is_empty() && !ctx.allowed_devs.contains(&e.dev);
                let excluded = !ctx.exclude.is_empty() && ctx.exclude.iter().any(|x| x.len() == prefix.len() + 1 + e.name.len() && x.starts_with(&prefix) && x.ends_with(&e.name) && x.as_bytes()[prefix.len()] == b'/');
                let child = if dataless || other_volume || excluded {
                    flags |= F_OPAQUE;
                    NO_CHILD
                } else {
                    DESCEND
                };
                block.push(&e.name, flags, mtime, 0, child, e.file_id);
            }
            kind => {
                if kind == Kind::Symlink {
                    flags |= F_SYMLINK;
                }
                if !dataless {
                    block.direct_disk += ctx.disk(&e);
                }
                block.push(&e.name, flags, mtime, e.size, NO_CHILD, e.file_id);
            }
        }
    };
    read_dir_bulk(Path::new(path), Detail::Index, &mut sink, &mut unreadable)?;
    Ok(block)
}

/// Where an assembly gets each folder's contents from.
pub(crate) trait Source {
    fn take(&mut self, token: u32) -> Option<Block>;
}

/// How big the result will be, so its buffers can be sized exactly.
#[derive(Clone, Copy, Default)]
pub(crate) struct Sizes {
    pub entries: usize,
    pub dirs: usize,
    pub name_bytes: usize,
}

/// The blocks of a finished walk. They are kept in many small chunks and
/// found through a memory-mapped table, so that no single allocation is
/// big enough for the allocator to hold on to afterwards.
pub(crate) struct Collected {
    chunks: Vec<Vec<(u32, Block)>>,
    /// token → chunk index << 32 | position (`u64::MAX`: no block).
    at: MapVec<u64>,
}

impl Collected {
    fn new(chunks: Vec<Vec<(u32, Block)>>, tokens: usize) -> Collected {
        let mut at: MapVec<u64> = MapVec::with_capacity(tokens);
        for _ in 0..tokens {
            at.push(u64::MAX);
        }
        for (c, chunk) in chunks.iter().enumerate() {
            for (i, (token, _)) in chunk.iter().enumerate() {
                at[*token as usize] = (c as u64) << 32 | i as u64;
            }
        }
        Collected { chunks, at }
    }

    fn blocks(&self) -> impl Iterator<Item = &Block> {
        self.chunks.iter().flatten().map(|(_, b)| b)
    }
}

impl Source for Collected {
    fn take(&mut self, token: u32) -> Option<Block> {
        let at = *self.at.get(token as usize)?;
        if at == u64::MAX {
            return None;
        }
        Some(std::mem::take(&mut self.chunks[(at >> 32) as usize][at as u32 as usize].1))
    }
}

const CHUNK: usize = 256;

pub(crate) struct Assembled {
    pub entries: MapVec<Entry>,
    pub dirs: MapVec<DirRec>,
    pub names: MapVec<u8>,
}

/// Lays folders out breadth-first, each folder's children together and
/// sorted by name, then adds every folder's totals up from the leaves.
pub(crate) fn assemble(source: &mut dyn Source, root_token: u32, root_inode: u64, sizes: Sizes) -> Assembled {
    let mut entries: MapVec<Entry> = MapVec::with_capacity(sizes.entries + 1);
    let mut dirs: MapVec<DirRec> = MapVec::with_capacity(sizes.dirs + 1);
    let mut names: MapVec<u8> = MapVec::with_capacity(sizes.name_bytes);
    entries.push(Entry { parent: u32::MAX, flags: F_DIR, class: class::FOLDER, ..Default::default() });
    dirs.push(DirRec { entry: 0, inode: root_inode, ..Default::default() });

    // (token, dir index, whether its contents count as buried)
    let mut queue: VecDeque<(u32, u32, bool)> = VecDeque::new();
    queue.push_back((root_token, 0, false));
    let mut order: Vec<u32> = Vec::new();
    while let Some((token, dir, buried)) = queue.pop_front() {
        let Some(block) = source.take(token) else { continue };
        order.clear();
        order.extend(0..block.items.len() as u32);
        order.sort_unstable_by(|&a, &b| block.name(&block.items[a as usize]).as_bytes().cmp(block.name(&block.items[b as usize]).as_bytes()));
        let parent_entry = dirs[dir as usize].entry;
        let first_child = entries.len() as u32;
        let (mut size, mut files) = (0u64, 0u32);
        for &i in &order {
            let item = &block.items[i as usize];
            let name = block.name(item);
            let mut flags = item.flags;
            if buried {
                flags |= F_BURIED;
            }
            let index = entries.len() as u32;
            let mut entry = Entry {
                parent: parent_entry,
                name_off: names.len() as u32,
                size: item.size,
                mtime: item.mtime,
                name_len: item.name_len,
                flags,
                class: class_of(name, flags),
                _pad: 0,
            };
            names.extend_from_slice(name.as_bytes());
            if flags & F_DIR != 0 {
                let d = dirs.len() as u32;
                dirs.push(DirRec { entry: index, inode: item.inode, ..Default::default() });
                entry.size = d as u64;
                if item.child != NO_CHILD {
                    queue.push_back((item.child, d, buried || flags & (F_HIDDEN | F_PACKAGE) != 0));
                }
            } else {
                size += item.size;
                files += 1;
            }
            entries.push(entry);
        }
        let d = &mut dirs[dir as usize];
        d.first_child = first_child;
        d.child_count = entries.len() as u32 - first_child;
        d.size = size;
        d.files = files;
        d.disk = block.direct_disk;
        d.direct_disk = block.direct_disk;
    }
    // Folders were appended breadth-first, so children always come after
    // their parent: one pass from the end adds everything up.
    for i in (1..dirs.len()).rev() {
        let d = dirs[i];
        let parent = entries[entries[d.entry as usize].parent as usize].size as usize;
        dirs[parent].size += d.size;
        dirs[parent].disk += d.disk;
        dirs[parent].files += d.files;
    }
    Assembled { entries, dirs, names }
}

pub struct BuildOptions {
    pub root: String,
    /// Absolute paths not to look inside.
    pub exclude: Vec<String>,
    /// Paths whose device also belongs to this volume (the Mac's startup
    /// volume is two devices joined by firmlinks).
    pub also_devices_of: Vec<String>,
    pub event_id: u64,
    pub fs_uuid: [u8; 16],
}

#[derive(Debug, Default, Clone, Copy)]
pub struct BuildStats {
    pub entries: u64,
    pub dirs: u64,
    /// Folders that could not be read (no permission).
    pub unreadable: u64,
    pub millis: u64,
    pub file_bytes: u64,
}

struct Walk<'a> {
    ctx: ScanCtx,
    next_token: AtomicU32,
    seen: AtomicU64,
    unreadable: AtomicU64,
    blocks: Mutex<Vec<Vec<(u32, Block)>>>,
    cancel: &'a AtomicBool,
    progress: &'a (dyn Fn(u64) + Sync),
}

fn visit<'s>(scope: &rayon::Scope<'s>, w: &'s Walk<'s>, token: u32, path: String) {
    if w.cancel.load(Ordering::Relaxed) {
        return;
    }
    let mut block = match list_block(&path, &w.ctx) {
        Ok(b) => b,
        Err(_) => {
            w.unreadable.fetch_add(1, Ordering::Relaxed);
            return;
        }
    };
    let before = w.seen.fetch_add(block.items.len() as u64, Ordering::Relaxed);
    let after = before + block.items.len() as u64;
    if before / 100_000 != after / 100_000 {
        (w.progress)(after);
    }
    for i in 0..block.items.len() {
        if block.items[i].child != DESCEND {
            continue;
        }
        let child_token = w.next_token.fetch_add(1, Ordering::Relaxed);
        block.items[i].child = child_token;
        let name = block.name(&block.items[i]);
        let child_path = if path == "/" { format!("/{name}") } else { format!("{path}/{name}") };
        scope.spawn(move |s| visit(s, w, child_token, child_path));
    }
    let mut chunks = w.blocks.lock().unwrap();
    if chunks.last().is_none_or(|c| c.len() >= CHUNK) {
        chunks.push(Vec::with_capacity(CHUNK));
    }
    chunks.last_mut().unwrap().push((token, block));
}

/// Walks `opts.root` and returns every folder's block, indexed by token
/// (the root is token 0).
fn scan(opts: &BuildOptions, cancel: &AtomicBool, progress: &(dyn Fn(u64) + Sync)) -> (Collected, u64, u64) {
    let walk = Walk {
        ctx: ScanCtx::new(&opts.root, opts.exclude.clone(), &opts.also_devices_of),
        next_token: AtomicU32::new(1),
        seen: AtomicU64::new(0),
        unreadable: AtomicU64::new(0),
        blocks: Mutex::new(Vec::new()),
        cancel,
        progress,
    };
    // Its own small pool at utility priority: a first index of a full disk
    // takes a while, and the app has to stay smooth meanwhile.
    let threads = std::thread::available_parallelism().map_or(4, |n| n.get()).saturating_sub(2).clamp(2, 8);
    let pool = rayon::ThreadPoolBuilder::new()
        .num_threads(threads)
        .thread_name(|i| format!("filofinder-index-{i}"))
        .start_handler(|_| {
            // SAFETY: plain libc call on the current thread.
            unsafe { libc::pthread_set_qos_class_self_np(libc::qos_class_t::QOS_CLASS_UTILITY, 0) };
        })
        .build();
    match pool {
        Ok(pool) => pool.scope(|s| visit(s, &walk, 0, opts.root.clone())),
        Err(_) => rayon::scope(|s| visit(s, &walk, 0, opts.root.clone())),
    }

    let (seen, unreadable) = (walk.seen.load(Ordering::Relaxed), walk.unreadable.load(Ordering::Relaxed));
    let tokens = walk.next_token.load(Ordering::Relaxed) as usize;
    (Collected::new(walk.blocks.into_inner().unwrap(), tokens), seen, unreadable)
}

/// Builds the index of one volume and writes it to `out`.
pub fn build_volume(opts: &BuildOptions, out: &Path, cancel: &AtomicBool, progress: &(dyn Fn(u64) + Sync)) -> io::Result<BuildStats> {
    use std::os::unix::fs::MetadataExt;
    let started = Instant::now();
    let root_meta = std::fs::metadata(&opts.root)?;
    let root_inode = root_meta.ino();
    let (mut blocks, seen, unreadable) = scan(opts, cancel, progress);
    if cancel.load(Ordering::Relaxed) {
        return Err(io::Error::new(io::ErrorKind::Interrupted, "indexing was cancelled"));
    }
    // A drive pulled out during the walk leaves a half-seen tree: never
    // let that replace a good index.
    match std::fs::metadata(&opts.root) {
        Ok(m) if m.dev() == root_meta.dev() && m.ino() == root_inode => {}
        _ => return Err(io::Error::new(io::ErrorKind::NotConnected, "the drive went away while it was being indexed")),
    }
    let mut sizes = Sizes { entries: seen as usize, ..Default::default() };
    for block in blocks.blocks() {
        sizes.name_bytes += block.names.len();
        sizes.dirs += block.items.iter().filter(|i| i.flags & F_DIR != 0).count();
    }
    let a = assemble(&mut blocks, 0, root_inode, sizes);
    drop(blocks);
    let header = Header {
        magic: MAGIC,
        entry_count: a.entries.len() as u32,
        dir_count: a.dirs.len() as u32,
        root_len: opts.root.len() as u32,
        _pad: 0,
        names_len: a.names.len() as u64,
        event_id: opts.event_id,
        built_at: std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64),
        fs_uuid: opts.fs_uuid,
        _reserved: [0; 16],
    };
    write_file(out, &header, &opts.root, &a.entries, &a.dirs, &a.names)?;
    Ok(BuildStats {
        entries: a.entries.len() as u64,
        dirs: a.dirs.len() as u64,
        unreadable,
        millis: started.elapsed().as_millis() as u64,
        file_bytes: std::fs::metadata(out).map_or(0, |m| m.len()),
    })
}
