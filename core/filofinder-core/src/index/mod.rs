//! The disk index: every file and folder of a volume, searchable at once.
//!
//! One file per volume (see `format`), built by a parallel walk (`build`),
//! kept current by re-listing folders the system reports as changed
//! (`volume`), and searched by scanning names (`search`).

pub mod build;
pub mod format;
pub mod search;
pub mod suggest;
pub mod volume;

#[cfg(test)]
mod tests;

use std::io;
use std::path::PathBuf;

pub use build::{BuildOptions, BuildStats, build_volume};
pub use search::{Parsed, Query, Results, Row, Sort, parse, search};
pub use volume::{DirRef, Listed, Totals, Volume, rescan};

/// Every volume's index, by volume id.
pub struct Store {
    pub dir: PathBuf,
    pub volumes: Vec<Volume>,
}

impl Store {
    pub fn new(dir: PathBuf) -> Store {
        let _ = std::fs::create_dir_all(&dir);
        Store { dir, volumes: Vec::new() }
    }

    pub fn file_for(&self, id: &str) -> PathBuf {
        // A UUID is used as it is. Other ids (a network share's address)
        // have characters a file name cannot: those become "_", and a
        // hash of the whole id keeps two such names apart.
        if id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_' || b == b'.') && !id.starts_with('.') {
            return self.dir.join(format!("{id}.ffidx"));
        }
        let safe: String = id.chars().map(|c| if c.is_ascii_alphanumeric() || c == '-' { c } else { '_' }).take(60).collect();
        let hash = id.bytes().fold(0xcbf2_9ce4_8422_2325u64, |h, b| (h ^ b as u64).wrapping_mul(0x0100_0000_01b3));
        self.dir.join(format!("{safe}-{hash:016x}.ffidx"))
    }

    /// Opens (or reopens) the index file of a volume.
    pub fn attach(&mut self, id: &str) -> io::Result<&mut Volume> {
        let vol = Volume::open(id, &self.file_for(id))?;
        self.install(vol);
        Ok(self.volume_mut(id).unwrap())
    }

    /// Puts an opened volume in place, and hands back the one it replaces
    /// (freeing that can take a while: drop it where nobody is waiting).
    pub fn install(&mut self, mut vol: Volume) -> Option<Volume> {
        match self.volumes.iter().position(|v| v.id == vol.id) {
            Some(i) => {
                vol.online = self.volumes[i].online;
                vol.root_override = self.volumes[i].root_override.clone();
                Some(std::mem::replace(&mut self.volumes[i], vol))
            }
            None => {
                self.volumes.push(vol);
                None
            }
        }
    }

    pub fn forget(&mut self, id: &str) {
        self.volumes.retain(|v| v.id != id);
        let _ = std::fs::remove_file(self.file_for(id));
    }

    pub fn volume(&self, id: &str) -> Option<&Volume> {
        self.volumes.iter().find(|v| v.id == id)
    }

    pub fn volume_mut(&mut self, id: &str) -> Option<&mut Volume> {
        self.volumes.iter_mut().find(|v| v.id == id)
    }

    /// The connected volume a path is on: the one with the longest root.
    pub fn volume_for_path(&self, abs: &str) -> Option<&Volume> {
        self.volumes.iter().filter(|v| v.online && v.contains_path(abs)).max_by_key(|v| v.root().len())
    }

    pub fn folder_totals(&self, abs: &str) -> Option<Totals> {
        let vol = self.volume_for_path(abs)?;
        Some(vol.totals(vol.resolve_dir(abs)?))
    }
}
