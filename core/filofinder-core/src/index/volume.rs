//! One volume's index: the file on disk plus what changed since.
//!
//! The file is immutable. A change on disk is recorded in memory as a
//! tombstone over the file's entry and/or a new overlay entry. When the
//! overlay has grown, `compact` writes a fresh file with everything merged.

use std::collections::HashMap;
use std::io;
use std::path::{Path, PathBuf};

use super::build::{Block, DESCEND, NO_CHILD, ScanCtx, Sizes, Source, assemble, list_block};
use super::format::*;

/// A folder, wherever it is stored.
#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
pub enum DirRef {
    /// Index into the file's `dirs`.
    Base(u32),
    /// Index into the overlay's folders.
    Extra(u32),
}

#[derive(Clone, Copy, Default, Debug, PartialEq, Eq)]
pub struct Totals {
    pub size: u64,
    pub disk: u64,
    pub files: u32,
}

#[derive(Clone, Copy, Default)]
struct Delta {
    size: i64,
    disk: i64,
    files: i64,
}

impl Delta {
    fn add(&mut self, t: Totals) {
        self.size += t.size as i64;
        self.disk += t.disk as i64;
        self.files += t.files as i64;
    }
    fn sub(&mut self, t: Totals) {
        self.size -= t.size as i64;
        self.disk -= t.disk as i64;
        self.files -= t.files as i64;
    }
    fn apply(&self, t: &mut Totals) {
        t.size = (t.size as i64 + self.size).max(0) as u64;
        t.disk = (t.disk as i64 + self.disk).max(0) as u64;
        t.files = (t.files as i64 + self.files).max(0) as u32;
    }
}

/// An entry that exists only in the overlay.
pub struct XEntry {
    pub parent: DirRef,
    pub name_off: u32,
    pub name_len: u8,
    pub flags: u8,
    pub class: u8,
    pub dead: bool,
    /// Files: bytes. Folders: index into the overlay's folders.
    pub size: u64,
    pub mtime: u32,
}

pub struct XDir {
    pub entry: u32,
    pub parent: DirRef,
    files: Vec<u32>,
    dirs: HashMap<Box<str>, u32>,
    totals: Totals,
    direct_disk: u64,
    inode: u64,
}

#[derive(Default)]
pub struct Overlay {
    dead: Vec<u64>,
    pub extra: Vec<XEntry>,
    pub names: Vec<u8>,
    pub xdirs: Vec<XDir>,
    base_files: HashMap<u32, Vec<u32>>,
    base_dirs: HashMap<u32, HashMap<Box<str>, u32>>,
    /// Mutable copy of the file's folder totals; made on the first change.
    totals: Vec<Totals>,
    direct_disk: Vec<u64>,
    /// How many entries the overlay holds or hides: when to compact.
    pub weight: usize,
    /// Entries of the file that are gone.
    dead_count: usize,
}

pub struct Volume {
    pub id: String,
    pub file: PathBuf,
    pub base: Base,
    pub over: Overlay,
    /// Where the volume is mounted now, if not where it was indexed.
    pub root_override: Option<String>,
    pub online: bool,
}

enum Old {
    Base(u32),
    Extra(u32),
}

impl Volume {
    pub fn open(id: &str, file: &Path) -> io::Result<Volume> {
        Ok(Volume { id: id.to_string(), file: file.to_path_buf(), base: Base::open(file)?, over: Overlay::default(), root_override: None, online: true })
    }

    pub fn root(&self) -> &str {
        self.root_override.as_deref().unwrap_or(&self.base.root)
    }

    pub fn event_id(&self) -> u64 {
        self.base.header.event_id
    }

    // MARK: reading

    pub fn is_dead(&self, entry: u32) -> bool {
        self.over.dead.get(entry as usize / 64).is_some_and(|w| w & (1 << (entry % 64)) != 0)
    }

    pub fn xname(&self, e: &XEntry) -> &str {
        // SAFETY: only whole UTF-8 strings are appended.
        unsafe { std::str::from_utf8_unchecked(&self.over.names[e.name_off as usize..e.name_off as usize + e.name_len as usize]) }
    }

    /// Live entries: the file's, minus tombstones, plus the overlay's.
    pub fn live_count(&self) -> usize {
        self.base.entries().len() - self.over.dead_count + self.over.extra.iter().filter(|e| !e.dead).count()
    }

    pub fn child_dir(&self, dir: DirRef, name: &str) -> Option<DirRef> {
        match dir {
            DirRef::Base(d) => {
                if let Some(&x) = self.over.base_dirs.get(&d).and_then(|m| m.get(name)) {
                    return Some(DirRef::Extra(x));
                }
                let i = self.base.child(d, name)?;
                let e = &self.base.entries()[i as usize];
                (e.flags & F_DIR != 0 && !self.is_dead(i)).then_some(DirRef::Base(e.size as u32))
            }
            DirRef::Extra(x) => self.over.xdirs[x as usize].dirs.get(name).map(|&c| DirRef::Extra(c)),
        }
    }

    /// The folder at an absolute path, with how many of the path's
    /// components were found (all of them when the folder is known).
    fn locate(&self, abs: &str) -> (DirRef, usize, Vec<String>) {
        let rel = abs.strip_prefix(self.root()).unwrap_or(abs);
        let comps: Vec<String> = rel.split('/').filter(|c| !c.is_empty()).map(str::to_string).collect();
        let mut dir = DirRef::Base(0);
        let mut found = 0;
        for c in &comps {
            match self.child_dir(dir, c) {
                Some(d) => {
                    dir = d;
                    found += 1;
                }
                None => break,
            }
        }
        (dir, found, comps)
    }

    pub fn resolve_dir(&self, abs: &str) -> Option<DirRef> {
        if !self.contains_path(abs) {
            return None;
        }
        let (dir, found, comps) = self.locate(abs);
        (found == comps.len()).then_some(dir)
    }

    pub fn contains_path(&self, abs: &str) -> bool {
        let root = self.root();
        root == "/" || abs == root || (abs.starts_with(root) && abs.as_bytes().get(root.len()) == Some(&b'/'))
    }

    pub fn totals(&self, dir: DirRef) -> Totals {
        match dir {
            DirRef::Base(d) => match self.over.totals.get(d as usize) {
                Some(t) => *t,
                None => {
                    let r = &self.base.dirs()[d as usize];
                    Totals { size: r.size, disk: r.disk, files: r.files }
                }
            },
            DirRef::Extra(x) => self.over.xdirs[x as usize].totals,
        }
    }

    fn join(&self, mut parts: Vec<&str>) -> String {
        parts.reverse();
        let root = self.root();
        let mut out = String::with_capacity(root.len() + parts.iter().map(|p| p.len() + 1).sum::<usize>());
        out.push_str(root.trim_end_matches('/'));
        for p in parts {
            out.push('/');
            out.push_str(p);
        }
        if out.is_empty() {
            out.push('/');
        }
        out
    }

    fn push_base_chain<'a>(&'a self, mut entry: u32, parts: &mut Vec<&'a str>) {
        let entries = self.base.entries();
        while entry != 0 && entry != u32::MAX {
            let e = &entries[entry as usize];
            parts.push(self.base.name(e));
            entry = e.parent;
        }
    }

    fn push_dir_chain<'a>(&'a self, mut dir: DirRef, parts: &mut Vec<&'a str>) {
        loop {
            match dir {
                DirRef::Base(d) => {
                    self.push_base_chain(self.base.dirs()[d as usize].entry, parts);
                    return;
                }
                DirRef::Extra(x) => {
                    let xd = &self.over.xdirs[x as usize];
                    parts.push(self.xname(&self.over.extra[xd.entry as usize]));
                    dir = xd.parent;
                }
            }
        }
    }

    /// Absolute path of the folder that contains a file entry.
    pub fn base_parent_path(&self, entry: u32) -> String {
        let mut parts = Vec::new();
        self.push_base_chain(self.base.entries()[entry as usize].parent, &mut parts);
        self.join(parts)
    }

    pub fn extra_parent_path(&self, x: u32) -> String {
        let mut parts = Vec::new();
        self.push_dir_chain(self.over.extra[x as usize].parent, &mut parts);
        self.join(parts)
    }

    pub fn dir_path(&self, dir: DirRef) -> String {
        let mut parts = Vec::new();
        self.push_dir_chain(dir, &mut parts);
        self.join(parts)
    }

    /// Calls `f` with each ancestor folder's name, nearest first, until it
    /// returns false.
    pub fn walk_up_base(&self, entry: u32, f: &mut dyn FnMut(&str) -> bool) {
        let entries = self.base.entries();
        let mut p = entries[entry as usize].parent;
        while p != 0 && p != u32::MAX {
            let e = &entries[p as usize];
            if !f(self.base.name(e)) {
                return;
            }
            p = e.parent;
        }
    }

    pub fn walk_up_extra(&self, x: u32, f: &mut dyn FnMut(&str) -> bool) {
        let mut dir = self.over.extra[x as usize].parent;
        loop {
            match dir {
                DirRef::Base(d) => {
                    let entry = self.base.dirs()[d as usize].entry;
                    if entry != 0 {
                        if !f(self.base.name(&self.base.entries()[entry as usize])) {
                            return;
                        }
                        self.walk_up_base(entry, f);
                    }
                    return;
                }
                DirRef::Extra(i) => {
                    let xd = &self.over.xdirs[i as usize];
                    if !f(self.xname(&self.over.extra[xd.entry as usize])) {
                        return;
                    }
                    dir = xd.parent;
                }
            }
        }
    }

    /// Whether base entry `entry` lies inside folder `dir` (at any depth).
    pub fn base_is_under(&self, entry: u32, dir: DirRef) -> bool {
        let DirRef::Base(d) = dir else { return false };
        let target = self.base.dirs()[d as usize].entry;
        let entries = self.base.entries();
        let mut p = entries[entry as usize].parent;
        while p != u32::MAX {
            if p == target {
                return true;
            }
            p = entries[p as usize].parent;
        }
        false
    }

    pub fn extra_is_under(&self, x: u32, dir: DirRef) -> bool {
        let mut cur = self.over.extra[x as usize].parent;
        loop {
            if cur == dir {
                return true;
            }
            match cur {
                DirRef::Base(d) => {
                    let entry = self.base.dirs()[d as usize].entry;
                    return entry != 0 && { matches!(dir, DirRef::Base(_)) && self.base_is_under(entry, dir) };
                }
                DirRef::Extra(i) => cur = self.over.xdirs[i as usize].parent,
            }
        }
    }

    /// Everything directly inside a folder: (name, flags, size or folder
    /// totals, mtime). For "what is using space" views.
    pub fn children_with_sizes(&self, dir: DirRef) -> Vec<(String, u8, Totals, u32)> {
        self.children_sized(dir, false)
    }

    /// Like `children_with_sizes`; `dirs_only` leaves the files out.
    pub fn children_sized(&self, dir: DirRef, dirs_only: bool) -> Vec<(String, u8, Totals, u32)> {
        let mut out = Vec::new();
        let push_dir = |name: &str, flags: u8, r: DirRef, mtime: u32, out: &mut Vec<_>| out.push((name.to_string(), flags, self.totals(r), mtime));
        match dir {
            DirRef::Base(d) => {
                let entries = self.base.entries();
                for i in self.base.children(d) {
                    if self.is_dead(i) {
                        continue;
                    }
                    let e = &entries[i as usize];
                    if e.flags & F_DIR != 0 {
                        push_dir(self.base.name(e), e.flags, DirRef::Base(e.size as u32), e.mtime, &mut out);
                    } else if !dirs_only {
                        out.push((self.base.name(e).to_string(), e.flags, Totals { size: e.size, disk: e.size, files: 1 }, e.mtime));
                    }
                }
                for &x in self.over.base_files.get(&d).map(Vec::as_slice).unwrap_or(&[]) {
                    let e = &self.over.extra[x as usize];
                    if !e.dead && !dirs_only {
                        out.push((self.xname(e).to_string(), e.flags, Totals { size: e.size, disk: e.size, files: 1 }, e.mtime));
                    }
                }
                for &x in self.over.base_dirs.get(&d).into_iter().flat_map(|m| m.values()) {
                    let e = &self.over.extra[self.over.xdirs[x as usize].entry as usize];
                    push_dir(self.xname(e), e.flags, DirRef::Extra(x), e.mtime, &mut out);
                }
            }
            DirRef::Extra(x) => {
                let xd = &self.over.xdirs[x as usize];
                for &f in &xd.files {
                    let e = &self.over.extra[f as usize];
                    if !e.dead && !dirs_only {
                        out.push((self.xname(e).to_string(), e.flags, Totals { size: e.size, disk: e.size, files: 1 }, e.mtime));
                    }
                }
                for &c in xd.dirs.values() {
                    let e = &self.over.extra[self.over.xdirs[c as usize].entry as usize];
                    push_dir(self.xname(e), e.flags, DirRef::Extra(c), e.mtime, &mut out);
                }
            }
        }
        out
    }

    // MARK: changes

    fn touch(&mut self) {
        if self.over.totals.is_empty() {
            let dirs = self.base.dirs();
            self.over.totals = dirs.iter().map(|d| Totals { size: d.size, disk: d.disk, files: d.files }).collect();
            self.over.direct_disk = dirs.iter().map(|d| d.direct_disk).collect();
            self.over.dead = vec![0; self.base.entries().len().div_ceil(64)];
        }
    }

    fn kill_base(&mut self, entry: u32) {
        let w = &mut self.over.dead[entry as usize / 64];
        if *w & (1 << (entry % 64)) == 0 {
            *w |= 1 << (entry % 64);
            self.over.weight += 1;
            self.over.dead_count += 1;
        }
    }

    fn kill_tree(&mut self, dir: DirRef) {
        match dir {
            DirRef::Base(d) => {
                self.kill_base(self.base.dirs()[d as usize].entry);
                for i in self.base.children(d) {
                    if self.is_dead(i) {
                        continue;
                    }
                    let e = self.base.entries()[i as usize];
                    if e.flags & F_DIR != 0 {
                        self.kill_tree(DirRef::Base(e.size as u32));
                    } else {
                        self.kill_base(i);
                    }
                }
                for x in self.over.base_files.remove(&d).unwrap_or_default() {
                    self.over.extra[x as usize].dead = true;
                }
                for (_, x) in self.over.base_dirs.remove(&d).unwrap_or_default() {
                    self.kill_tree(DirRef::Extra(x));
                }
            }
            DirRef::Extra(x) => {
                let entry = self.over.xdirs[x as usize].entry;
                self.over.extra[entry as usize].dead = true;
                for f in std::mem::take(&mut self.over.xdirs[x as usize].files) {
                    self.over.extra[f as usize].dead = true;
                }
                for (_, c) in std::mem::take(&mut self.over.xdirs[x as usize].dirs) {
                    self.kill_tree(DirRef::Extra(c));
                }
            }
        }
    }

    fn push_extra(&mut self, parent: DirRef, name: &str, flags: u8, size: u64, mtime: u32) -> u32 {
        let name_off = self.over.names.len() as u32;
        self.over.names.extend_from_slice(name.as_bytes());
        self.over.extra.push(XEntry { parent, name_off, name_len: name.len() as u8, flags, class: class_of(name, flags), dead: false, size, mtime });
        self.over.weight += 1;
        self.over.extra.len() as u32 - 1
    }

    /// Adds a folder that is new on disk, still empty: what is inside it is
    /// listed and merged as a step of its own.
    fn add_dir(&mut self, parent: DirRef, name: &str, flags: u8, mtime: u32, inode: u64) {
        let xd = self.over.xdirs.len() as u32;
        let entry = self.push_extra(parent, name, flags, xd as u64, mtime);
        self.over.xdirs.push(XDir { entry, parent, files: Vec::new(), dirs: HashMap::new(), totals: Totals::default(), direct_disk: 0, inode });
        match parent {
            DirRef::Base(d) => {
                self.over.base_dirs.entry(d).or_default().insert(name.into(), xd);
            }
            DirRef::Extra(p) => {
                self.over.xdirs[p as usize].dirs.insert(name.into(), xd);
            }
        }
    }

    fn bump(&mut self, mut dir: DirRef, delta: Delta) {
        loop {
            match dir {
                DirRef::Base(d) => {
                    delta.apply(&mut self.over.totals[d as usize]);
                    if d == 0 {
                        return;
                    }
                    let entries = self.base.entries();
                    let parent_entry = entries[self.base.dirs()[d as usize].entry as usize].parent;
                    dir = DirRef::Base(entries[parent_entry as usize].size as u32);
                }
                DirRef::Extra(x) => {
                    let xd = &mut self.over.xdirs[x as usize];
                    delta.apply(&mut xd.totals);
                    dir = xd.parent;
                }
            }
        }
    }

    fn dir_flags(&self, dir: DirRef) -> u8 {
        match dir {
            DirRef::Base(d) => self.base.entries()[self.base.dirs()[d as usize].entry as usize].flags,
            DirRef::Extra(x) => self.over.extra[self.over.xdirs[x as usize].entry as usize].flags,
        }
    }

    /// Something changed in the folder at `abs` (or below it, when
    /// `recursive`): list it again and record the differences. Returns how
    /// many entries were added, removed or changed. For a volume nobody else
    /// is using; see `rescan` for one that is being searched meanwhile.
    #[cfg(test)]
    pub fn reconcile(&mut self, abs: &str, recursive: bool, ctx: &ScanCtx) -> u32 {
        let mut changes = 0;
        let vol = std::cell::RefCell::new(self);
        rescan(abs, recursive, ctx, &|p| vol.borrow().to_list(p), &mut |at, listed, deep, todo| {
            changes += vol.borrow_mut().merge(at, listed, deep, todo);
            true
        });
        changes
    }

    /// Which folder has to be listed when something changed at `abs`: that
    /// folder, or the nearest one above it that the index knows (it will show
    /// what is new). The flag says whether it is `abs` itself. None: outside
    /// the volume, or inside a folder the index does not look into (another
    /// volume, an excluded location, a cloud placeholder).
    pub fn to_list(&self, abs: &str) -> Option<(String, bool)> {
        if !self.contains_path(abs) {
            return None;
        }
        let (dir, found, comps) = self.locate(abs);
        if self.dir_flags(dir) & F_OPAQUE != 0 {
            return None;
        }
        let mut known = self.root().trim_end_matches('/').to_string();
        for c in &comps[..found] {
            known.push('/');
            known.push_str(c);
        }
        Some((if known.is_empty() { "/".to_string() } else { known }, found == comps.len()))
    }

    /// Records what is different in one folder, given what is in it on disk.
    /// Reads nothing from the disk, so it is over in a moment. Folders that
    /// have to be listed next are added to `todo`: new ones, and with
    /// `recursive` every one that is there.
    pub fn merge(&mut self, path: &str, listed: &Listed, recursive: bool, todo: &mut Vec<(String, bool)>) -> u32 {
        let Some(dir) = self.resolve_dir(path) else { return 0 };
        if self.dir_flags(dir) & F_OPAQUE != 0 {
            return 0;
        }
        self.touch();
        let block = &listed.0;

        // What the index has for this folder now.
        let mut old_files: HashMap<String, (Old, u64, u32)> = HashMap::new();
        let mut old_dirs: HashMap<String, DirRef> = HashMap::new();
        let mut old = Totals::default();
        let old_direct_disk;
        match dir {
            DirRef::Base(d) => {
                let entries = self.base.entries();
                for i in self.base.children(d) {
                    if self.is_dead(i) {
                        continue;
                    }
                    let e = &entries[i as usize];
                    if e.flags & F_DIR != 0 {
                        old_dirs.insert(self.base.name(e).to_string(), DirRef::Base(e.size as u32));
                    } else {
                        old_files.insert(self.base.name(e).to_string(), (Old::Base(i), e.size, e.mtime));
                    }
                }
                for &x in self.over.base_files.get(&d).map(Vec::as_slice).unwrap_or(&[]) {
                    let e = &self.over.extra[x as usize];
                    if !e.dead {
                        old_files.insert(self.xname(e).to_string(), (Old::Extra(x), e.size, e.mtime));
                    }
                }
                for (name, &x) in self.over.base_dirs.get(&d).into_iter().flatten() {
                    old_dirs.insert(name.to_string(), DirRef::Extra(x));
                }
                old_direct_disk = self.over.direct_disk[d as usize];
            }
            DirRef::Extra(x) => {
                let xd = &self.over.xdirs[x as usize];
                for &f in &xd.files {
                    let e = &self.over.extra[f as usize];
                    if !e.dead {
                        old_files.insert(self.xname(e).to_string(), (Old::Extra(f), e.size, e.mtime));
                    }
                }
                for (name, &c) in &xd.dirs {
                    old_dirs.insert(name.to_string(), DirRef::Extra(c));
                }
                old_direct_disk = xd.direct_disk;
            }
        }
        for (_, size, _) in old_files.values() {
            old.size += size;
            old.files += 1;
        }

        let buried = if self.dir_flags(dir) & (F_BURIED | F_HIDDEN | F_PACKAGE) != 0 { F_BURIED } else { 0 };
        let mut delta = Delta::default();
        let mut changes = 0u32;
        let mut new = Totals::default();
        let mut kept: Vec<u32> = Vec::new();
        for item in &block.items {
            let name = block.name(item);
            if item.flags & F_DIR != 0 {
                match old_dirs.remove(name) {
                    Some(_) => {
                        if recursive && item.child == DESCEND {
                            todo.push((join(path, name), true));
                        }
                    }
                    None => {
                        self.add_dir(dir, name, item.flags | buried, item.mtime, item.inode);
                        if item.child == DESCEND {
                            todo.push((join(path, name), false));
                        }
                        changes += 1;
                    }
                }
                continue;
            }
            new.size += item.size;
            new.files += 1;
            match old_files.remove(name) {
                Some((which, size, mtime)) if size == item.size && mtime == item.mtime => {
                    if let Old::Extra(x) = which {
                        kept.push(x);
                    }
                }
                // Changed since an earlier change: a log that is written all
                // day stays one entry, and does not make the overlay grow.
                Some((Old::Extra(x), ..)) => {
                    let e = &mut self.over.extra[x as usize];
                    e.flags = item.flags | buried;
                    e.size = item.size;
                    e.mtime = item.mtime;
                    kept.push(x);
                    changes += 1;
                }
                other => {
                    if let Some((Old::Base(i), ..)) = other {
                        self.kill_base(i);
                    }
                    let x = self.push_extra(dir, name, item.flags | buried, item.size, item.mtime);
                    kept.push(x);
                    changes += 1;
                }
            }
        }
        for (_, (which, ..)) in old_files {
            match which {
                Old::Base(i) => self.kill_base(i),
                Old::Extra(x) => self.over.extra[x as usize].dead = true,
            }
            changes += 1;
        }
        for (name, gone) in old_dirs {
            delta.sub(self.totals(gone));
            self.kill_tree(gone);
            match dir {
                DirRef::Base(d) => {
                    if let Some(m) = self.over.base_dirs.get_mut(&d) {
                        m.remove(name.as_str());
                    }
                }
                DirRef::Extra(x) => {
                    self.over.xdirs[x as usize].dirs.remove(name.as_str());
                }
            }
            changes += 1;
        }
        match dir {
            DirRef::Base(d) => {
                if kept.is_empty() {
                    self.over.base_files.remove(&d);
                } else {
                    self.over.base_files.insert(d, kept);
                }
                self.over.direct_disk[d as usize] = block.direct_disk;
            }
            DirRef::Extra(x) => {
                self.over.xdirs[x as usize].files = kept;
                self.over.xdirs[x as usize].direct_disk = block.direct_disk;
            }
        }
        delta.add(new);
        delta.sub(old);
        delta.disk += block.direct_disk as i64 - old_direct_disk as i64;
        if delta.size != 0 || delta.disk != 0 || delta.files != 0 {
            self.bump(dir, delta);
        }
        changes
    }

    /// Writes a fresh file with the overlay merged in and starts over with
    /// an empty overlay. `event_id` is the event the result is current to.
    pub fn compact(&mut self, event_id: u64) -> io::Result<()> {
        self.compact_write(event_id)?;
        let fresh = Base::open(&self.file)?;
        self.switch_to(fresh);
        Ok(())
    }

    /// The slow half of `compact`: writes the merged file. Only reads the
    /// volume, so searches carry on meanwhile; nothing may change the
    /// volume until `switch_to` has run.
    pub fn compact_write(&self, event_id: u64) -> io::Result<()> {
        let a = {
            let mut source = MergeSource { vol: self, tokens: vec![DirRef::Base(0)] };
            // Upper bounds: everything in the file plus everything in the overlay.
            let sizes = Sizes {
                entries: self.base.entries().len() + self.over.extra.len(),
                dirs: self.base.dirs().len() + self.over.xdirs.len(),
                name_bytes: self.base.names().len() + self.over.names.len(),
            };
            assemble(&mut source, 0, self.base.dirs()[0].inode, sizes)
        };
        let mut header = self.base.header;
        header.entry_count = a.entries.len() as u32;
        header.dir_count = a.dirs.len() as u32;
        header.names_len = a.names.len() as u64;
        header.event_id = event_id;
        header.built_at = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64);
        let root = self.base.root.clone();
        write_file(&self.file, &header, &root, &a.entries, &a.dirs, &a.names)
    }

    /// The quick half of `compact`: switches to the file just written.
    /// Hands back what it replaces, which can take a while to free: drop it
    /// where nobody is waiting.
    pub fn switch_to(&mut self, fresh: Base) -> (Base, Overlay) {
        (std::mem::replace(&mut self.base, fresh), std::mem::take(&mut self.over))
    }

    /// Records the event the index is current to without rewriting it
    /// (only valid while the overlay is empty).
    pub fn stamp_event(&mut self, event_id: u64) -> io::Result<()> {
        use std::io::{Seek, SeekFrom, Write};
        if self.over.weight != 0 {
            return self.compact(event_id);
        }
        let mut header = self.base.header;
        header.event_id = event_id;
        let mut f = std::fs::OpenOptions::new().write(true).open(&self.file)?;
        // Another copy of the app has put its own file here: this header
        // describes other contents, and would ruin it.
        if file_id(&f.metadata()?) != self.base.map.file_id {
            return Err(io::Error::other("the index file was replaced"));
        }
        f.seek(SeekFrom::Start(0))?;
        // SAFETY: Header is repr(C) plain data.
        f.write_all(unsafe { std::slice::from_raw_parts(&header as *const Header as *const u8, std::mem::size_of::<Header>()) })?;
        self.base.header = header;
        Ok(())
    }
}

/// The contents of one folder, read from the disk.
pub struct Listed(Block);

/// Looks at the folder `abs` again, and at everything new in it (with
/// `recursive`: everything below it). The disk is read here, with the volume
/// untouched; `to_list` and `merge` are asked for one folder at a time, so
/// that whoever shares the volume gets their turn in between. `merge` returns
/// whether to go on.
pub fn rescan(abs: &str, recursive: bool, ctx: &ScanCtx, to_list: &dyn Fn(&str) -> Option<(String, bool)>,
              merge: &mut dyn FnMut(&str, &Listed, bool, &mut Vec<(String, bool)>) -> bool) {
    // The last one added is next: a big tree is finished branch by branch,
    // and the list of what is left stays short.
    let mut todo = vec![(abs.to_string(), recursive)];
    while let Some((path, deep)) = todo.pop() {
        let Some((mut at, exact)) = to_list(&path) else { continue };
        // Not known yet: it is new, and what is new is looked through anyway.
        let mut deep = deep && exact;
        let listed = loop {
            match list_block(&at, ctx) {
                Ok(block) => break Some(Listed(block)),
                // The folder itself is gone: the one above it records that.
                Err(e) if e.kind() == io::ErrorKind::NotFound => {
                    let Some(cut) = at.rfind('/').filter(|_| at.len() > 1) else { break None };
                    let above = if cut == 0 { "/".to_string() } else { at[..cut].to_string() };
                    if to_list(&above).is_none_or(|(p, _)| p != above) {
                        break None;
                    }
                    at = above;
                    deep = false;
                }
                Err(_) => break None,
            }
        };
        if let Some(listed) = listed && !merge(&at, &listed, deep, &mut todo) {
            return;
        }
    }
}

fn join(dir: &str, name: &str) -> String {
    if dir == "/" { format!("/{name}") } else { format!("{dir}/{name}") }
}

/// Feeds `assemble` the merged view of a volume, folder by folder.
struct MergeSource<'a> {
    vol: &'a Volume,
    tokens: Vec<DirRef>,
}

impl Source for MergeSource<'_> {
    fn take(&mut self, token: u32) -> Option<Block> {
        let dir = *self.tokens.get(token as usize)?;
        let vol = self.vol;
        let mut block = Block::default();
        let push_dir = |block: &mut Block, tokens: &mut Vec<DirRef>, name: &str, flags: u8, mtime: u32, r: DirRef, inode: u64| {
            let child = if flags & F_OPAQUE != 0 {
                NO_CHILD
            } else {
                tokens.push(r);
                tokens.len() as u32 - 1
            };
            block.push(name, flags & !F_BURIED, mtime, 0, child, inode);
        };
        match dir {
            DirRef::Base(d) => {
                let entries = vol.base.entries();
                for i in vol.base.children(d) {
                    if vol.is_dead(i) {
                        continue;
                    }
                    let e = &entries[i as usize];
                    if e.flags & F_DIR != 0 {
                        let inode = vol.base.dirs()[e.size as usize].inode;
                        push_dir(&mut block, &mut self.tokens, vol.base.name(e), e.flags, e.mtime, DirRef::Base(e.size as u32), inode);
                    } else {
                        block.push(vol.base.name(e), e.flags & !F_BURIED, e.mtime, e.size, NO_CHILD, 0);
                    }
                }
                for &x in vol.over.base_files.get(&d).map(Vec::as_slice).unwrap_or(&[]) {
                    let e = &vol.over.extra[x as usize];
                    if !e.dead {
                        block.push(vol.xname(e), e.flags & !F_BURIED, e.mtime, e.size, NO_CHILD, 0);
                    }
                }
                for &x in vol.over.base_dirs.get(&d).into_iter().flat_map(|m| m.values()) {
                    let xd = &vol.over.xdirs[x as usize];
                    let e = &vol.over.extra[xd.entry as usize];
                    push_dir(&mut block, &mut self.tokens, vol.xname(e), e.flags, e.mtime, DirRef::Extra(x), xd.inode);
                }
                block.direct_disk = vol.over.direct_disk.get(d as usize).copied().unwrap_or(vol.base.dirs()[d as usize].direct_disk);
            }
            DirRef::Extra(x) => {
                let xd = &vol.over.xdirs[x as usize];
                for &f in &xd.files {
                    let e = &vol.over.extra[f as usize];
                    if !e.dead {
                        block.push(vol.xname(e), e.flags & !F_BURIED, e.mtime, e.size, NO_CHILD, 0);
                    }
                }
                for &c in xd.dirs.values() {
                    let cd = &vol.over.xdirs[c as usize];
                    let e = &vol.over.extra[cd.entry as usize];
                    push_dir(&mut block, &mut self.tokens, vol.xname(e), e.flags, e.mtime, DirRef::Extra(c), cd.inode);
                }
                block.direct_disk = xd.direct_disk;
            }
        }
        Some(block)
    }
}
