//! The Swift-facing API. Kept thin: types are converted here, logic lives in
//! filofinder-core. Hot paths hand out one small record per *visible* row.

use std::sync::{Arc, Mutex, MutexGuard};

use filofinder_core as core;

uniffi::setup_scaffolding!();

mod cloud;
mod content;
mod index;
mod markdown;
mod svg;
pub use cloud::*;
pub use content::*;
pub use index::*;

#[derive(uniffi::Enum, Clone, Copy)]
pub enum EntryKind {
    Folder,
    File,
    Package,
    Symlink,
    Other,
}

impl From<core::Kind> for EntryKind {
    fn from(k: core::Kind) -> Self {
        match k {
            core::Kind::Dir => Self::Folder,
            core::Kind::File => Self::File,
            core::Kind::Package => Self::Package,
            core::Kind::Symlink => Self::Symlink,
            core::Kind::Other => Self::Other,
        }
    }
}

#[derive(uniffi::Enum, Clone, Copy)]
pub enum ListBackend {
    Readdir,
    Bulk,
}

#[derive(uniffi::Record)]
pub struct EntryRow {
    pub name: String,
    pub kind: EntryKind,
    pub size: u64,
    /// Milliseconds since the Unix epoch.
    pub modified_ms: i64,
    pub created_ms: i64,
    /// When the item was put in its folder ("Date Added"); 0 if unknown.
    pub added_ms: i64,
    pub hidden: bool,
    /// False for a folder whose size is not known (shown as "--").
    pub size_known: bool,
}

#[derive(uniffi::Record)]
pub struct SelectionSize {
    pub bytes: u64,
    /// Folders among them whose size is not known (not counted in `bytes`).
    pub unknown: u32,
}

#[derive(uniffi::Record)]
pub struct ListingStats {
    pub count: u32,
    pub unreadable: u32,
    pub list_micros: u64,
    pub sort_micros: u64,
}

#[derive(Debug, uniffi::Error)]
pub enum FfiError {
    Io { message: String },
    /// The destination name is taken; nothing changed.
    Exists { message: String },
    /// Moving/copying a folder into itself.
    IntoItself { message: String },
    InvalidName { message: String },
    /// The user stopped it; whatever was not finished is as it was.
    Cancelled { message: String },
    /// An archive that opens only with a password.
    NeedsPassword { message: String },
    WrongPassword { message: String },
}

impl std::fmt::Display for FfiError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io { message } | Self::Exists { message } | Self::IntoItself { message } | Self::InvalidName { message } | Self::Cancelled { message }
            | Self::NeedsPassword { message } | Self::WrongPassword { message } => {
                f.write_str(message)
            }
        }
    }
}

impl From<core::ops::OpError> for FfiError {
    fn from(e: core::ops::OpError) -> Self {
        let message = e.to_string();
        match e {
            core::ops::OpError::Exists(_) => Self::Exists { message },
            core::ops::OpError::IntoItself(_) => Self::IntoItself { message },
            core::ops::OpError::InvalidName(_) => Self::InvalidName { message },
            core::ops::OpError::Cancelled => Self::Cancelled { message },
            core::ops::OpError::NeedsPassword => Self::NeedsPassword { message },
            core::ops::OpError::WrongPassword => Self::WrongPassword { message },
            core::ops::OpError::Io(..) => Self::Io { message },
        }
    }
}

impl std::error::Error for FfiError {}

#[derive(uniffi::Enum, Clone, Copy)]
pub enum SortField {
    Name,
    Kind,
    Size,
    Modified,
    Created,
    Added,
}

impl From<SortField> for core::SortField {
    fn from(f: SortField) -> Self {
        match f {
            SortField::Name => Self::Name,
            SortField::Kind => Self::Kind,
            SortField::Size => Self::Size,
            SortField::Modified => Self::Modified,
            SortField::Created => Self::Created,
            SortField::Added => Self::Added,
        }
    }
}

#[derive(uniffi::Record)]
pub struct ListingCounts {
    pub images: u32,
    pub files: u32,
    pub folders: u32,
}

#[derive(uniffi::Enum)]
pub enum ListingChange {
    /// Nothing a view shows is different.
    None,
    /// Same names in the same order; these display rows have new details.
    Rows { rows: Vec<u32> },
    /// Items were added, removed, renamed or reordered.
    Structure,
}

/// A finished folder listing. The data stays in Rust; Swift reads rows by
/// index. The visible view (filter + sort) can be changed in place.
#[derive(uniffi::Object)]
pub struct ListingHandle {
    inner: Mutex<core::Listing>,
}

impl ListingHandle {
    fn lock(&self) -> MutexGuard<'_, core::Listing> {
        self.inner.lock().unwrap_or_else(|p| p.into_inner())
    }

    pub(crate) fn set_folder_sizes(&self, sizes: &std::collections::HashMap<String, u64>) -> bool {
        self.lock().set_folder_sizes(sizes)
    }
}

#[uniffi::export]
impl ListingHandle {
    /// Visible rows (after the filter).
    pub fn count(&self) -> u32 {
        self.lock().len() as u32
    }

    /// All entries, ignoring the filter.
    pub fn total(&self) -> u32 {
        self.lock().total() as u32
    }

    pub fn path(&self) -> String {
        self.lock().path.clone()
    }

    pub fn parent(&self) -> Option<String> {
        self.lock().parent.clone()
    }

    pub fn set_view(&self, field: SortField, descending: bool, query: String) {
        self.lock().set_view(field.into(), descending, &query);
    }

    pub fn counts(&self) -> ListingCounts {
        let (images, files, folders) = self.lock().counts();
        ListingCounts { images, files, folders }
    }

    pub fn index_of(&self, name: String) -> Option<u32> {
        self.lock().index_of(&name).map(|i| i as u32)
    }

    pub fn row(&self, index: u32) -> Option<EntryRow> {
        self.lock().row(index as usize).map(|r| EntryRow {
            name: r.name.to_string(),
            kind: r.kind.into(),
            size: r.size,
            modified_ms: r.modified_ms,
            created_ms: r.created_ms,
            added_ms: r.added_ms,
            hidden: r.hidden,
            size_known: r.size_known,
        })
    }

    /// What a view showing `old` must do to show this listing instead:
    /// nothing, repaint some rows, or reload. Both must be listings of the
    /// same folder with the same filter and sort.
    pub fn changes_from(&self, old: Arc<ListingHandle>) -> ListingChange {
        if std::ptr::eq(self, Arc::as_ptr(&old)) {
            return ListingChange::None;
        }
        let new = self.lock();
        let old = old.lock();
        match new.changes_from(&old) {
            core::Change::None => ListingChange::None,
            core::Change::Rows(rows) => ListingChange::Rows { rows },
            core::Change::Structure => ListingChange::Structure,
        }
    }

    /// Total size of the visible rows with these names (of every visible
    /// row when `names` is empty).
    pub fn selection_size(&self, names: Vec<String>) -> SelectionSize {
        let l = self.lock();
        let set: std::collections::HashSet<&str> = names.iter().map(String::as_str).collect();
        let (bytes, unknown) = l.size_of(if names.is_empty() { None } else { Some(&set) });
        SelectionSize { bytes, unknown }
    }

    /// Whether folders here carry sizes (filled in from the disk index).
    pub fn has_folder_sizes(&self) -> bool {
        self.lock().has_folder_sizes()
    }

    pub fn stats(&self) -> ListingStats {
        let l = self.lock();
        ListingStats {
            count: l.len() as u32,
            unreadable: l.unreadable,
            list_micros: l.list_micros,
            sort_micros: l.sort_micros,
        }
    }
}

/// Lists a folder. Blocking: call it off the main thread.
#[uniffi::export]
pub fn list_dir(path: String, show_hidden: bool, backend: ListBackend) -> Result<Arc<ListingHandle>, FfiError> {
    let backend = match backend {
        ListBackend::Readdir => core::Backend::Readdir,
        ListBackend::Bulk => core::Backend::Bulk,
    };
    core::list_dir(&path, show_hidden, backend)
        .map(|l| Arc::new(ListingHandle { inner: Mutex::new(l) }))
        .map_err(|e| FfiError::Io { message: e.to_string() })
}

/// Names of a folder's plain subfolders, in display order (for the folder
/// tree). Blocking: call it off the main thread.
#[uniffi::export]
pub fn list_subfolders(path: String, show_hidden: bool) -> Result<Vec<String>, FfiError> {
    core::list_subfolders(&path, show_hidden).map_err(|e| FfiError::Io { message: e.to_string() })
}

/// A virtual listing of arbitrary items (tag/search results); row names are
/// absolute paths and `title` is the listing's path (e.g. "tag:Red").
#[uniffi::export]
pub fn list_paths(paths: Vec<String>, title: String, show_hidden: bool) -> Arc<ListingHandle> {
    Arc::new(ListingHandle { inner: Mutex::new(core::list_paths(&paths, &title, show_hidden)) })
}

/// True for file types the UI treats as images (thumbnails, counts).
#[uniffi::export]
pub fn is_image_name(name: String) -> bool {
    name.rsplit_once('.').is_some_and(|(_, ext)| core::is_image_ext(ext))
}

// MARK: File operations (blocking — call off the main thread)

use std::path::{Path, PathBuf};

/// Copies `src` into `dest_dir` as `name`; never overwrites. Returns the new path.
#[uniffi::export]
pub fn copy_item(src: String, dest_dir: String, name: String) -> Result<String, FfiError> {
    Ok(core::ops::copy_item(Path::new(&src), Path::new(&dest_dir), &name)?.to_string_lossy().into_owned())
}

/// Moves `src` into `dest_dir` as `name`; never overwrites. Returns the new path.
#[uniffi::export]
pub fn move_item(src: String, dest_dir: String, name: String) -> Result<String, FfiError> {
    Ok(core::ops::move_item(Path::new(&src), Path::new(&dest_dir), &name)?.to_string_lossy().into_owned())
}

/// Pauses or cancels a transfer from another thread.
#[derive(uniffi::Object)]
pub struct TransferControl {
    inner: core::transfer::Control,
}

impl TransferControl {
    pub(crate) fn core(&self) -> &core::transfer::Control {
        &self.inner
    }
}

#[uniffi::export]
impl TransferControl {
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(TransferControl { inner: core::transfer::Control::new() })
    }

    pub fn cancel(&self) {
        self.inner.cancel();
    }

    pub fn set_paused(&self, paused: bool) {
        self.inner.set_paused(paused);
    }

    pub fn is_paused(&self) -> bool {
        self.inner.is_paused()
    }

    pub fn is_cancelled(&self) -> bool {
        self.inner.is_cancelled()
    }
}

#[uniffi::export(callback_interface)]
pub trait TransferProgress: Send + Sync {
    /// More bytes are done (not a running total).
    fn advanced(&self, bytes: u64);
}

#[derive(uniffi::Enum, Clone, Copy)]
pub enum TransferMode {
    Copy,
    /// A rename on one volume. To another volume: copy, compare with the
    /// original, then remove the original.
    Move,
    /// Copy and compare; the original stays.
    CopyVerified,
}

impl From<TransferMode> for core::transfer::Mode {
    fn from(m: TransferMode) -> Self {
        match m {
            TransferMode::Copy => Self::Copy,
            TransferMode::Move => Self::Move,
            TransferMode::CopyVerified => Self::CopyVerified,
        }
    }
}

#[derive(uniffi::Record)]
pub struct TransferSize {
    pub bytes: u64,
    pub items: u64,
    /// What `transfer_item` will report in all for these items (a copy
    /// that is compared afterwards is read twice).
    pub units: u64,
}

/// Adds up what moving or copying `paths` into `dest_dir` involves.
/// Blocking (it walks the folders): call it off the main thread.
#[uniffi::export]
pub fn transfer_size(paths: Vec<String>, dest_dir: String, mode: TransferMode) -> TransferSize {
    let mut out = TransferSize { bytes: 0, items: 0, units: 0 };
    for p in &paths {
        let m = core::transfer::measure(&[PathBuf::from(p)]);
        out.bytes += m.bytes;
        out.items += m.items;
        out.units += core::transfer::progress_units(Path::new(p), Path::new(&dest_dir), mode.into(), m.bytes);
    }
    out
}

/// Copies or moves `src` into `dest_dir` as `name`, reporting bytes as
/// they are done; never overwrites. Blocking. Returns the new path.
#[uniffi::export]
pub fn transfer_item(src: String, dest_dir: String, name: String, mode: TransferMode, control: Arc<TransferControl>, progress: Box<dyn TransferProgress>) -> Result<String, FfiError> {
    let to = core::transfer::transfer_item(Path::new(&src), Path::new(&dest_dir), &name, mode.into(), &control.inner, &|n| progress.advanced(n))?;
    Ok(to.to_string_lossy().into_owned())
}

/// Makes identical files share their storage (the first one's): every
/// file stays where it is, with its name and dates. Returns the bytes
/// given back. Each is compared with the first again before it is touched.
#[uniffi::export]
pub fn share_storage(paths: Vec<String>) -> Result<u64, FfiError> {
    core::dups::share_storage(&paths).map_err(|e| FfiError::Io { message: e.to_string() })
}

#[uniffi::export]
pub fn rename_item(path: String, new_name: String) -> Result<String, FfiError> {
    Ok(core::ops::rename_item(Path::new(&path), &new_name)?.to_string_lossy().into_owned())
}

#[uniffi::export]
pub fn new_folder(dir: String) -> Result<String, FfiError> {
    Ok(core::ops::new_folder(Path::new(&dir))?.to_string_lossy().into_owned())
}

#[uniffi::export]
pub fn delete_permanently(path: String) -> Result<(), FfiError> {
    Ok(core::ops::delete_permanently(Path::new(&path))?)
}

/// The same, reporting 1 for each file, folder and link removed
/// (`transfer_size` counts them as `items`). A cancel stops it where it is.
#[uniffi::export]
pub fn delete_tracked(path: String, control: Arc<TransferControl>, progress: Box<dyn TransferProgress>) -> Result<(), FfiError> {
    Ok(core::ops::delete_tracked(Path::new(&path), &control.inner, &|n| progress.advanced(n))?)
}

/// Finder-style free name in `dir` ("photo.jpg" → "photo 2.jpg").
#[uniffi::export]
pub fn unique_name(dir: String, name: String) -> String {
    core::ops::unique_name(Path::new(&dir), &name)
}

#[uniffi::export]
pub fn validate_name(name: String) -> Result<(), FfiError> {
    Ok(core::ops::validate_name(&name)?)
}

#[derive(uniffi::Record)]
pub struct ExtractSummary {
    /// Folder holding the extracted files.
    pub output: String,
    pub files: u64,
    pub folders: u64,
    pub bytes: u64,
    pub skipped_junk: u64,
    pub skipped_unsafe: u64,
    pub failed: Vec<String>,
}

/// Unpacks a whole archive (ZIP, RAR, 7z, tar…) into `dest_dir`: clean, safe, whole or not at all.
#[uniffi::export]
pub fn extract_archive(archive: String, dest_dir: String, password: Option<String>, control: Arc<TransferControl>, progress: Box<dyn TransferProgress>) -> Result<ExtractSummary, FfiError> {
    let r = core::unzip::extract_zip_tracked(Path::new(&archive), Path::new(&dest_dir), password.as_deref(), &control.inner, &|n| progress.advanced(n))?;
    Ok(ExtractSummary {
        output: r.output.to_string_lossy().into_owned(),
        files: r.files,
        folders: r.folders,
        bytes: r.bytes,
        skipped_junk: r.skipped_junk,
        skipped_unsafe: r.skipped_unsafe,
        failed: r.failed,
    })
}

// MARK: Inside archives. A place in one is written as if the archive were a folder.

#[derive(uniffi::Record)]
pub struct PackedPlace {
    pub archive: String,
    /// Where in it; empty for its top.
    pub inner: String,
}

/// The archive a path leads into; None for ordinary paths.
#[uniffi::export]
pub fn packed_locate(path: String) -> Option<PackedPlace> {
    core::archive::locate(&path).map(|(a, i)| PackedPlace { archive: a.to_string(), inner: i.to_string() })
}

/// Whether a double-click on a file of this name opens it like a folder.
#[uniffi::export]
pub fn packed_opens(name: String) -> bool {
    core::archive::opens_as_folder(&name)
}

/// Whether a file of this name can be looked into (also documents and apps that are ZIPs underneath).
#[uniffi::export]
pub fn packed_can_look(name: String) -> bool {
    core::archive::can_look_inside(&name)
}

/// Bytes that taking these items out writes. Given an archive itself: all of it.
#[uniffi::export]
pub fn packed_size(paths: Vec<String>) -> u64 {
    core::archive::size_of(&paths)
}

#[derive(uniffi::Record)]
pub struct TakenOut {
    pub outputs: Vec<String>,
    pub files: u64,
    pub skipped_unsafe: u64,
    pub failed: Vec<String>,
}

/// Takes items out of archives and puts them in `dest_dir`; never replaces anything there.
#[uniffi::export]
pub fn packed_take_out(paths: Vec<String>, dest_dir: String, password: Option<String>, control: Arc<TransferControl>, progress: Box<dyn TransferProgress>) -> Result<TakenOut, FfiError> {
    let r = core::archive::extract(&paths, Path::new(&dest_dir), password.as_deref(), &control.inner, &|n| progress.advanced(n))?;
    Ok(TakenOut {
        outputs: r.outputs.iter().map(|p| p.to_string_lossy().into_owned()).collect(),
        files: r.files,
        skipped_unsafe: r.skipped_unsafe,
        failed: r.failed,
    })
}

/// A write-protected real copy of an item in an archive, kept in `cache`.
#[uniffi::export]
pub fn packed_open_copy(path: String, cache: String, password: Option<String>, control: Arc<TransferControl>) -> Result<String, FfiError> {
    Ok(core::archive::open_copy(&path, Path::new(&cache), password.as_deref(), &control.inner)?.to_string_lossy().into_owned())
}

/// A small file in a ZIP, without writing it anywhere (thumbnails).
#[uniffi::export]
pub fn packed_peek(path: String, max: u64) -> Option<Vec<u8>> {
    core::archive::peek(&path, max)
}

#[derive(uniffi::Record)]
pub struct ZipSummary {
    /// The archive that was created.
    pub output: String,
    pub files: u64,
    pub folders: u64,
    pub bytes: u64,
}

/// Compresses items into one ZIP in `dest_dir` (never replaces a file).
#[uniffi::export]
pub fn create_zip(items: Vec<String>, dest_dir: String, control: Arc<TransferControl>, progress: Box<dyn TransferProgress>) -> Result<ZipSummary, FfiError> {
    let items: Vec<std::path::PathBuf> = items.into_iter().map(Into::into).collect();
    let r = core::zipwrite::create_zip_tracked(&items, Path::new(&dest_dir), &control.inner, &|n| progress.advanced(n))?;
    Ok(ZipSummary { output: r.output.to_string_lossy().into_owned(), files: r.files, folders: r.folders, bytes: r.bytes })
}

#[uniffi::export]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}
