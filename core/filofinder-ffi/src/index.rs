//! Swift-facing API of the disk index (search, folder sizes).

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, RwLock, RwLockReadGuard, RwLockWriteGuard};

use filofinder_core::index as ix;
use filofinder_core::index::build::ScanCtx;
use filofinder_core::index::format::{F_DATALESS, F_DIR, F_HIDDEN, F_PACKAGE};

use crate::FfiError;

/// What the index needs to know about a volume to walk it.
#[derive(uniffi::Record, Clone)]
pub struct IndexVolumeConfig {
    /// Stable id of the volume (its UUID).
    pub id: String,
    /// Where it is mounted.
    pub root: String,
    /// Absolute paths not to look inside.
    pub exclude: Vec<String>,
    /// Paths whose device also belongs to this volume (the startup volume
    /// is two devices joined together).
    pub also_devices_of: Vec<String>,
}

#[derive(uniffi::Record)]
pub struct IndexBuildStats {
    pub entries: u64,
    pub folders: u64,
    pub unreadable: u64,
    pub millis: u64,
    pub file_bytes: u64,
}

#[derive(uniffi::Record)]
pub struct IndexVolumeInfo {
    pub id: String,
    pub root: String,
    pub online: bool,
    pub entries: u64,
    /// Unix seconds.
    pub built_at: i64,
    pub event_id: u64,
    pub fs_uuid: String,
    /// Changes recorded since the file was written.
    pub pending: u32,
    pub size: u64,
    pub disk: u64,
    pub files: u64,
}

#[derive(uniffi::Enum, Clone, Copy)]
pub enum SearchSort {
    Relevance,
    Name,
    Size,
    Date,
}

#[derive(uniffi::Record, Default)]
pub struct SearchQuery {
    pub text: String,
    pub folders_only: bool,
    pub files_only: bool,
    /// File kinds (see `SearchRow.class`); empty = all.
    pub classes: Vec<u32>,
    pub exts: Vec<String>,
    pub min_size: u64,
    pub max_size: u64,
    pub after: u32,
    pub before: u32,
    /// Only inside this folder; empty = everywhere.
    pub under: String,
    /// Only these volumes; empty = all.
    pub volumes: Vec<String>,
    pub skip_buried: bool,
    pub sort: Option<SearchSort>,
    pub limit: u32,
    pub boost: Vec<String>,
    pub home: String,
    pub now: u32,
}

#[derive(uniffi::Record, Clone)]
pub struct SearchRow {
    pub name: String,
    /// The folder it is in.
    pub parent: String,
    pub size: u64,
    /// Unix seconds.
    pub modified: u32,
    pub is_folder: bool,
    pub is_package: bool,
    pub hidden: bool,
    /// Contents are not on this Mac (cloud placeholder).
    pub dataless: bool,
    /// 0 other · 1 image · 2 video · 3 audio · 4 document · 5 archive ·
    /// 6 code · 7 app · 8 installer · 9 folder
    pub class: u8,
    pub volume_id: String,
    pub online: bool,
}

#[derive(uniffi::Record)]
pub struct SearchResults {
    pub rows: Vec<SearchRow>,
    pub total: u64,
    pub micros: u64,
    /// Nothing contained the text; these are near matches.
    pub fuzzy: bool,
}

#[derive(uniffi::Record)]
pub struct FolderSize {
    pub size: u64,
    pub disk: u64,
    pub files: u64,
}

#[derive(uniffi::Record)]
pub struct SizedChild {
    pub name: String,
    pub is_folder: bool,
    /// A folder shown as one item (an app, a photo library).
    pub is_package: bool,
    pub hidden: bool,
    pub size: u64,
    pub disk: u64,
    pub files: u64,
    pub modified: u32,
}

/// Something big that has not changed for a long time (see `IndexStore::old_and_big`).
#[derive(uniffi::Record)]
pub struct OldItem {
    pub path: String,
    pub is_folder: bool,
    /// Space on disk (folders: everything inside).
    pub disk: u64,
    pub files: u64,
    /// When anything in it last changed (Unix seconds).
    pub newest: u32,
}

/// The same file kept in more than one place.
#[derive(uniffi::Record)]
pub struct DuplicateGroup {
    pub size: u64,
    pub paths: Vec<String>,
    /// Space given back if the copies share their storage.
    pub reclaim: u64,
}

/// What is inside a folder, biggest first (see `IndexStore::space_in`).
#[derive(uniffi::Record)]
pub struct SpaceListing {
    /// False if the folder is not in an index.
    pub found: bool,
    /// The folder itself.
    pub total: FolderSize,
    /// The biggest things directly inside, by space on disk.
    pub children: Vec<SizedChild>,
    /// How many more there are, and what they add up to.
    pub rest_count: u32,
    pub rest_disk: u64,
}

/// A typed search, understood (see `parse_search`).
#[derive(uniffi::Record)]
pub struct ParsedSearch {
    pub text: String,
    pub folders_only: bool,
    pub classes: Vec<u32>,
    pub exts: Vec<String>,
    pub min_size: u64,
    pub max_size: u64,
    pub after: u32,
    pub before: u32,
    pub under: String,
    pub from: String,
    /// Labels of the filters that were understood.
    pub chips: Vec<String>,
}

#[uniffi::export(callback_interface)]
pub trait IndexProgress: Send + Sync {
    /// Called now and then while a volume is being walked.
    fn indexed(&self, items: u64);
}

#[derive(uniffi::Object)]
pub struct IndexStore {
    inner: RwLock<ix::Store>,
    configs: Mutex<HashMap<String, IndexVolumeConfig>>,
    /// One flag per volume being walked.
    cancels: Mutex<HashMap<String, Arc<AtomicBool>>>,
    /// The app is quitting: leave work under way where it is.
    stopping: AtomicBool,
}

fn uuid_bytes(s: &str) -> [u8; 16] {
    let hex: Vec<u8> = s.bytes().filter(u8::is_ascii_hexdigit).collect();
    let mut out = [0u8; 16];
    for (i, pair) in hex.chunks(2).take(16).enumerate() {
        if let Ok(b) = u8::from_str_radix(std::str::from_utf8(pair).unwrap_or("0"), 16) {
            out[i] = b;
        }
    }
    out
}

fn uuid_string(b: &[u8; 16]) -> String {
    let h: String = b.iter().map(|x| format!("{x:02X}")).collect();
    format!("{}-{}-{}-{}-{}", &h[0..8], &h[8..12], &h[12..16], &h[16..20], &h[20..32])
}

impl IndexStore {
    fn read(&self) -> RwLockReadGuard<'_, ix::Store> {
        self.inner.read().unwrap_or_else(|p| p.into_inner())
    }

    fn write(&self) -> RwLockWriteGuard<'_, ix::Store> {
        self.inner.write().unwrap_or_else(|p| p.into_inner())
    }

    fn remember(&self, config: &IndexVolumeConfig) {
        self.configs.lock().unwrap().insert(config.id.clone(), config.clone());
    }
}

#[uniffi::export]
impl IndexStore {
    /// `dir` is where the index files live.
    #[uniffi::constructor]
    pub fn new(dir: String) -> Arc<Self> {
        Arc::new(IndexStore { inner: RwLock::new(ix::Store::new(dir.into())), configs: Mutex::new(HashMap::new()), cancels: Mutex::new(HashMap::new()), stopping: AtomicBool::new(false) })
    }

    /// Opens a volume's saved index. Returns false if there is none (or it
    /// is from an older version and has to be rebuilt).
    pub fn attach(&self, config: IndexVolumeConfig, online: bool) -> bool {
        self.remember(&config);
        let mut store = self.write();
        match store.attach(&config.id) {
            Ok(vol) => {
                vol.online = online;
                if online && vol.base.root != config.root {
                    vol.root_override = Some(config.root.clone());
                }
                true
            }
            Err(_) => false,
        }
    }

    /// Walks the volume and writes its index (replacing an older one).
    /// Blocking and slow: call it on a background thread.
    pub fn build(&self, config: IndexVolumeConfig, event_id: u64, fs_uuid: String, progress: Box<dyn IndexProgress>) -> Result<IndexBuildStats, FfiError> {
        self.remember(&config);
        let cancel = Arc::new(AtomicBool::new(false));
        self.cancels.lock().unwrap().insert(config.id.clone(), cancel.clone());
        let file = self.read().file_for(&config.id);
        let opts = ix::BuildOptions {
            root: config.root.clone(),
            exclude: config.exclude.clone(),
            also_devices_of: config.also_devices_of.clone(),
            event_id,
            fs_uuid: uuid_bytes(&fs_uuid),
        };
        if self.stopping.load(Ordering::Relaxed) {
            cancel.store(true, Ordering::Relaxed);
        }
        let result = ix::build_volume(&opts, &file, &cancel, &|n| progress.indexed(n));
        self.cancels.lock().unwrap().remove(&config.id);
        let stats = result.map_err(|e| FfiError::Io { message: e.to_string() })?;
        // Opened before and the old one freed after the lock: searches go on.
        let fresh = ix::Volume::open(&config.id, &file).map_err(|e| FfiError::Io { message: e.to_string() })?;
        let old = {
            let mut store = self.write();
            let old = store.install(fresh);
            if let Some(vol) = store.volume_mut(&config.id) {
                vol.online = true;
                vol.root_override = None;
            }
            old
        };
        drop(old);
        Ok(IndexBuildStats { entries: stats.entries, folders: stats.dirs, unreadable: stats.unreadable, millis: stats.millis, file_bytes: stats.file_bytes })
    }

    /// Stops the `build` of a volume, if one is under way.
    pub fn cancel_build(&self, id: String) {
        if let Some(flag) = self.cancels.lock().unwrap().get(&id) {
            flag.store(true, Ordering::Relaxed);
        }
    }

    /// The app is quitting: walks and updates under way stop at the next
    /// folder. What they had not got to is caught up at the next start.
    pub fn stop(&self) {
        self.stopping.store(true, Ordering::Relaxed);
        for flag in self.cancels.lock().unwrap().values() {
            flag.store(true, Ordering::Relaxed);
        }
    }

    /// Folders the system reported as changed: list them again and record
    /// what is different. `recursive[i]` asks for everything below
    /// `paths[i]` too. Returns the number of entries that changed.
    pub fn apply_changes(&self, id: String, paths: Vec<String>, recursive: Vec<bool>) -> u32 {
        let Some(config) = self.configs.lock().unwrap().get(&id).cloned() else { return 0 };
        // An unplugged drive has no folders to list: what the index holds is
        // what is remembered about it, and it must stay.
        let Some(root) = self.read().volume(&id).filter(|v| v.online).map(|v| v.root().to_string()) else { return 0 };
        if std::fs::metadata(&root).is_err() {
            return 0;
        }
        let ctx = ScanCtx::new(&root, config.exclude.clone(), &config.also_devices_of);
        let mut changes = 0;
        // The disk is read without holding the lock, which is taken for one
        // folder at a time and only to write down what was found. Listing a
        // folder can take any amount of time, and whoever asks the index
        // something meanwhile must not wait for it.
        for (i, path) in paths.iter().enumerate() {
            if self.stopping.load(Ordering::Relaxed) {
                break;
            }
            ix::rescan(
                path,
                recursive.get(i).copied().unwrap_or(false),
                &ctx,
                &|p| self.read().volume(&id).filter(|v| v.online).and_then(|v| v.to_list(p)),
                &mut |at, listed, deep, todo| {
                    if self.stopping.load(Ordering::Relaxed) || (at == root && !ctx.still_there(&root)) {
                        return false;
                    }
                    let mut store = self.write();
                    let Some(vol) = store.volume_mut(&id).filter(|v| v.online) else { return false };
                    changes += vol.merge(at, listed, deep, todo);
                    true
                },
            );
        }
        changes
    }

    /// Records that the index is current up to `event_id`. When at least
    /// `compact_over` changes are pending they are merged into a new file
    /// (slow for a big volume: background thread). Otherwise only the
    /// event id is written, and only if nothing is pending. Returns
    /// whether the file now carries `event_id`.
    pub fn save(&self, id: String, event_id: u64, compact_over: u32) -> bool {
        let mut store = self.write();
        let Some(vol) = store.volume_mut(&id) else { return false };
        if vol.over.weight == 0 {
            return vol.stamp_event(event_id).is_ok();
        }
        if (vol.over.weight as u32) < compact_over {
            return false;
        }
        drop(store);
        // Merging a big volume takes seconds. It is written while holding
        // the lock only for reading, so searches and folder sizes are not
        // held up; the switch to the new file is quick. (Changes and saves
        // come from one queue, so nothing changes the volume in between.)
        {
            let store = self.read();
            let Some(vol) = store.volume(&id) else { return false };
            if vol.compact_write(event_id).is_err() {
                return false;
            }
        }
        let file = self.read().file_for(&id);
        let Ok(fresh) = ix::format::Base::open(&file) else { return false };
        // Freed after the lock is let go.
        let old = self.write().volume_mut(&id).map(|vol| vol.switch_to(fresh));
        old.is_some()
    }

    /// Fills in the sizes of the folders in a listing, from the index:
    /// the space each takes on disk (what `du` reports, and what deleting
    /// it would give back), not the sum of the lengths of its files.
    /// Those differ a lot for folders full of hard links or sparse files.
    /// Returns 0 if the folder is not in an index (or the index is busy
    /// for a moment), 1 if the sizes are filled in and nothing changed,
    /// 2 if they are filled in and something a view shows changed.
    ///
    /// `wait`: give a busy index a moment (a change being recorded takes
    /// a millisecond or so) instead of giving up at once. Never longer:
    /// a big update can take seconds.
    pub fn fill_folder_sizes(&self, listing: Arc<crate::ListingHandle>, wait: bool) -> u8 {
        let mut tries = if wait { 0 } else { 25 };
        let store = loop {
            match self.inner.try_read() {
                Ok(store) => break store,
                Err(_) if tries < 25 => {
                    tries += 1;
                    std::thread::sleep(std::time::Duration::from_micros(800));
                }
                Err(_) => return 0,
            }
        };
        let path = listing.path();
        let Some(vol) = store.volume_for_path(&path) else { return 0 };
        let Some(dir) = vol.resolve_dir(&path) else { return 0 };
        let sizes: HashMap<String, u64> = vol.children_sized(dir, true).into_iter().map(|(name, _, t, _)| (name, t.disk)).collect();
        drop(store);
        if listing.set_folder_sizes(&sizes) { 2 } else { 1 }
    }

    /// A drive was plugged in or removed. Its index stays searchable either way.
    pub fn set_online(&self, id: String, online: bool, root: Option<String>) {
        let mut store = self.write();
        if let Some(vol) = store.volume_mut(&id) {
            vol.online = online;
            if let Some(root) = root {
                vol.root_override = (root != vol.base.root).then_some(root);
            }
        }
    }

    /// Deletes a volume's index.
    pub fn forget(&self, id: String) {
        self.write().forget(&id);
        self.configs.lock().unwrap().remove(&id);
    }

    pub fn volumes(&self) -> Vec<IndexVolumeInfo> {
        self.read()
            .volumes
            .iter()
            .map(|v| {
                let t = v.totals(ix::DirRef::Base(0));
                IndexVolumeInfo {
                    id: v.id.clone(),
                    root: v.root().to_string(),
                    online: v.online,
                    entries: v.live_count() as u64,
                    built_at: v.base.header.built_at,
                    event_id: v.event_id(),
                    fs_uuid: uuid_string(&v.base.header.fs_uuid),
                    pending: v.over.weight as u32,
                    size: t.size,
                    disk: t.disk,
                    files: t.files as u64,
                }
            })
            .collect()
    }

    pub fn search(&self, query: SearchQuery) -> SearchResults {
        let q = ix::Query {
            text: query.text,
            folders_only: query.folders_only,
            files_only: query.files_only,
            classes: query.classes.into_iter().map(|c| c as u8).collect(),
            exts: query.exts,
            min_size: query.min_size,
            max_size: query.max_size,
            after: query.after,
            before: query.before,
            under: query.under,
            volumes: query.volumes,
            skip_buried: query.skip_buried,
            sort: match query.sort {
                Some(SearchSort::Name) => ix::Sort::Name,
                Some(SearchSort::Size) => ix::Sort::Size,
                Some(SearchSort::Date) => ix::Sort::Date,
                _ => ix::Sort::Relevance,
            },
            limit: query.limit,
            boost: query.boost,
            home: query.home,
            now: query.now,
        };
        let r = ix::search(&self.read().volumes, &q);
        SearchResults {
            rows: r
                .rows
                .into_iter()
                .map(|r| SearchRow {
                    name: r.name,
                    parent: r.parent,
                    size: r.size,
                    modified: r.modified,
                    is_folder: r.flags & F_DIR != 0,
                    is_package: r.flags & F_PACKAGE != 0,
                    hidden: r.flags & F_HIDDEN != 0,
                    dataless: r.flags & F_DATALESS != 0,
                    class: r.class,
                    volume_id: r.volume_id,
                    online: r.online,
                })
                .collect(),
            total: r.total,
            micros: r.micros,
            fuzzy: r.fuzzy,
        }
    }

    /// Like `folder_size`, in a named volume's index (also when the drive
    /// is not connected).
    pub fn folder_size_in(&self, volume: String, path: String) -> Option<FolderSize> {
        let store = self.read();
        let vol = store.volume(&volume)?;
        let t = vol.totals(vol.resolve_dir(&path)?);
        Some(FolderSize { size: t.size, disk: t.disk, files: t.files as u64 })
    }

    /// Size of everything inside a folder, if its volume is indexed.
    pub fn folder_size(&self, path: String) -> Option<FolderSize> {
        self.read().folder_totals(&path).map(|t| FolderSize { size: t.size, disk: t.disk, files: t.files as u64 })
    }

    /// Files and folders under `roots` that take at least `min_bytes` on
    /// disk and in which nothing changed since `before`: what could be
    /// moved to another drive. Code projects, apps and cloud-only files
    /// are never offered. Biggest first. Walks the index of everything
    /// under the roots: call it off the main thread.
    pub fn old_and_big(&self, roots: Vec<String>, min_bytes: u64, before: u32, limit: u32) -> Vec<OldItem> {
        let store = self.read();
        let mut out: Vec<OldItem> = Vec::new();
        for vol in store.volumes.iter().filter(|v| v.online) {
            let mine: Vec<String> = roots.iter().filter(|r| store.volume_for_path(r).is_some_and(|v| v.id == vol.id)).cloned().collect();
            if mine.is_empty() {
                continue;
            }
            out.extend(ix::suggest::old_and_big(vol, &mine, min_bytes, before, limit as usize).into_iter().map(|c| OldItem {
                path: c.path,
                is_folder: c.is_dir,
                disk: c.disk,
                files: c.files,
                newest: c.newest,
            }));
        }
        out.sort_unstable_by(|a, b| b.disk.cmp(&a.disk));
        out.truncate(limit as usize);
        out
    }

    /// Folders in code projects that building makes again (`node_modules`,
    /// `target`, …), where nothing else in the project changed since
    /// `before`; `newest` is when the project last did. Biggest first.
    pub fn build_folders(&self, roots: Vec<String>, min_bytes: u64, before: u32, limit: u32) -> Vec<OldItem> {
        let store = self.read();
        let mut out: Vec<OldItem> = Vec::new();
        for vol in store.volumes.iter().filter(|v| v.online) {
            let mine: Vec<String> = roots.iter().filter(|r| store.volume_for_path(r).is_some_and(|v| v.id == vol.id)).cloned().collect();
            if mine.is_empty() {
                continue;
            }
            out.extend(ix::suggest::build_folders(vol, &mine, min_bytes, before, limit as usize).into_iter().map(|c| OldItem {
                path: c.path,
                is_folder: true,
                disk: c.disk,
                files: c.files,
                newest: c.newest,
            }));
        }
        out.sort_unstable_by(|a, b| b.disk.cmp(&a.disk));
        out.truncate(limit as usize);
        out
    }

    /// Files under `roots` (at least `min_bytes` each) that are the same
    /// byte for byte. Reads every candidate: slow, off the main thread;
    /// `progress` gets the bytes read, `control` stops it early.
    pub fn duplicates(&self, roots: Vec<String>, min_bytes: u64, control: Arc<crate::TransferControl>, progress: Box<dyn crate::TransferProgress>) -> Vec<DuplicateGroup> {
        let candidates: Vec<Vec<String>> = {
            let store = self.read();
            let mut all = Vec::new();
            for vol in store.volumes.iter().filter(|v| v.online) {
                let mine: Vec<String> = roots.iter().filter(|r| store.volume_for_path(r).is_some_and(|v| v.id == vol.id)).cloned().collect();
                all.extend(ix::suggest::same_size(vol, &mine, min_bytes));
            }
            all
        };
        filofinder_core::dups::confirm(&candidates, control.core(), &|n| progress.advanced(n))
            .into_iter()
            .map(|g| DuplicateGroup { size: g.size, paths: g.paths, reclaim: g.reclaim })
            .collect()
    }

    /// The biggest things directly inside a folder: at most `limit`, by
    /// space on disk. `volume`: look in that volume's index even if the
    /// drive is not connected (`path` is then where it was last mounted).
    pub fn space_in(&self, path: String, volume: Option<String>, limit: u32) -> SpaceListing {
        let empty = SpaceListing { found: false, total: FolderSize { size: 0, disk: 0, files: 0 }, children: Vec::new(), rest_count: 0, rest_disk: 0 };
        let store = self.read();
        let vol = match &volume {
            Some(id) => store.volume(id),
            None => store.volume_for_path(&path),
        };
        let Some(vol) = vol else { return empty };
        let Some(dir) = vol.resolve_dir(&path) else { return empty };
        let t = vol.totals(dir);
        let mut all = vol.children_with_sizes(dir);
        all.sort_unstable_by(|a, b| b.2.disk.cmp(&a.2.disk).then_with(|| a.0.cmp(&b.0)));
        let keep = (limit.max(1) as usize).min(all.len());
        let rest = &all[keep..];
        let (rest_count, rest_disk) = (rest.len() as u32, rest.iter().map(|c| c.2.disk).sum());
        all.truncate(keep);
        SpaceListing {
            found: true,
            total: FolderSize { size: t.size, disk: t.disk, files: t.files as u64 },
            children: all
                .into_iter()
                .map(|(name, flags, t, modified)| SizedChild {
                    name,
                    is_folder: flags & F_DIR != 0,
                    is_package: flags & F_PACKAGE != 0,
                    hidden: flags & F_HIDDEN != 0,
                    size: t.size,
                    disk: t.disk,
                    files: t.files as u64,
                    modified,
                })
                .collect(),
            rest_count,
            rest_disk,
        }
    }

    /// What is directly inside a folder, with sizes (folders: everything
    /// below them). Empty if the folder is not in an index.
    pub fn sizes_in(&self, path: String) -> Vec<SizedChild> {
        let store = self.read();
        let Some(vol) = store.volume_for_path(&path) else { return Vec::new() };
        let Some(dir) = vol.resolve_dir(&path) else { return Vec::new() };
        vol.children_with_sizes(dir)
            .into_iter()
            .map(|(name, flags, t, modified)| SizedChild {
                name,
                is_folder: flags & F_DIR != 0,
                is_package: flags & F_PACKAGE != 0,
                hidden: flags & F_HIDDEN != 0,
                size: t.size,
                disk: t.disk,
                files: t.files as u64,
                modified,
            })
            .collect()
    }
}

/// Understands filters typed in plain words ("pdfs in downloads this
/// month") or as `key:value`. `tz_offset` is the local zone in seconds.
#[uniffi::export]
pub fn parse_search(text: String, home: String, now: u32, tz_offset: i32) -> ParsedSearch {
    let p = ix::parse(&text, &home, now, tz_offset);
    ParsedSearch {
        text: p.text,
        folders_only: p.folders_only,
        classes: p.classes.into_iter().map(u32::from).collect(),
        exts: p.exts,
        min_size: p.min_size,
        max_size: p.max_size,
        after: p.after,
        before: p.before,
        under: p.under,
        from: p.from,
        chips: p.chips,
    }
}
