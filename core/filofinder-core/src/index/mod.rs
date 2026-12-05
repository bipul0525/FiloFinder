//! The disk index: every file and folder of a volume, searchable at once.
//!
//! One file per volume (see `format`), built by a parallel walk (`build`),
//! kept current by re-listing folders the system reports as changed
//! (`volume`), and searched by scanning names (`search`).

pub mod build;
pub mod format;
pub mod search;
pub mod volume;

#[cfg(test)]
mod tests;

use std::io;
use std::path::PathBuf;

pub use build::{BuildOptions, BuildStats, build_volume};
pub use search::{Parsed, Query, Results, Row, Sort, parse, search};
pub use volume::{DirRef, Totals, Volume};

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
        self.dir.join(format!("{id}.ffidx"))
    }

    /// Opens (or reopens) the index file of a volume.
    pub fn attach(&mut self, id: &str) -> io::Result<&mut Volume> {
        let vol = Volume::open(id, &self.file_for(id))?;
        match self.volumes.iter().position(|v| v.id == id) {
            Some(i) => {
                let (online, root_override) = (self.volumes[i].online, self.volumes[i].root_override.take());
                self.volumes[i] = vol;
                self.volumes[i].online = online;
                self.volumes[i].root_override = root_override;
                Ok(&mut self.volumes[i])
            }
            None => {
                self.volumes.push(vol);
                Ok(self.volumes.last_mut().unwrap())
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
