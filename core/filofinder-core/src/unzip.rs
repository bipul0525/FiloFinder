//! Unpacking an archive beside itself. The work is done by `archive`; its rules (clean, safe,
//! whole or not at all) are tested here.

use std::path::{Path, PathBuf};

use crate::archive;
use crate::ops::OpResult;
use crate::transfer::Control;

#[derive(Debug, Default)]
pub struct ExtractReport {
    /// The folder that now holds the extracted files.
    pub output: PathBuf,
    pub files: u64,
    pub folders: u64,
    pub bytes: u64,
    /// System junk skipped (".DS_Store", "__MACOSX/…").
    pub skipped_junk: u64,
    /// Entries refused for safety (escaping paths, unsafe links).
    pub skipped_unsafe: u64,
    pub failed: Vec<String>,
}

/// Bytes unpacking this archive will write (0 when it cannot be read).
pub fn unzipped_size(archive_path: &Path) -> u64 {
    archive::size_of(&[archive_path.to_string_lossy().into_owned()])
}

/// Extracts `archive` into `dest_dir` (normally the folder containing it).
pub fn extract_zip(archive_path: &Path, dest_dir: &Path) -> OpResult<ExtractReport> {
    extract_zip_tracked(archive_path, dest_dir, None, &Control::new(), &|_| {})
}

/// The same, reporting bytes as they are written. Cancelled, it leaves nothing behind.
pub fn extract_zip_tracked(archive_path: &Path, dest_dir: &Path, password: Option<&str>, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> OpResult<ExtractReport> {
    let r = archive::extract_all(archive_path, dest_dir, password, control, progress)?;
    Ok(ExtractReport {
        output: r.outputs.into_iter().next().unwrap_or_default(),
        files: r.files,
        folders: r.folders,
        bytes: r.bytes,
        skipped_junk: r.skipped_junk,
        skipped_unsafe: r.skipped_unsafe,
        failed: r.failed,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ops::OpError;
    use std::fs::{self, File};
    use std::io::Write;
    use std::os::unix::fs::PermissionsExt;
    use zip::write::SimpleFileOptions;

    fn tmp(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("ff-unzip-{tag}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    fn make_zip(path: &Path, entries: &[(&str, &[u8])]) {
        let mut w = zip::ZipWriter::new(File::create(path).unwrap());
        for (name, data) in entries {
            if name.ends_with('/') {
                w.add_directory(*name, SimpleFileOptions::default()).unwrap();
            } else {
                w.start_file(*name, SimpleFileOptions::default().unix_permissions(0o755)).unwrap();
                w.write_all(data).unwrap();
            }
        }
        w.finish().unwrap();
    }

    #[test]
    fn extracts_clean_into_named_folder() {
        let d = tmp("clean");
        let zip = d.join("photos.zip");
        make_zip(&zip, &[
            ("a.jpg", b"A"),
            ("sub/b.jpg", b"BB"),
            (".DS_Store", b"x"),
            ("__MACOSX/._a.jpg", b"x"),
            ("._a.jpg", b"x"),
            ("._real", b"keep me"),
            (".env", b"SECRET=1"),
        ]);
        let r = extract_zip(&zip, &d).unwrap();
        assert_eq!(r.output, d.join("photos"));
        assert_eq!(fs::read(d.join("photos/sub/b.jpg")).unwrap(), b"BB");
        assert!(d.join("photos/.env").exists(), "real dotfiles are kept");
        assert!(d.join("photos/._real").exists(), "._X without X is not AppleDouble");
        assert!(!d.join("photos/.DS_Store").exists());
        assert!(!d.join("photos/._a.jpg").exists());
        assert!(!d.join("photos/__MACOSX").exists());
        assert_eq!(r.skipped_junk, 3);
        assert!(r.failed.is_empty());
        // executable bit kept
        assert_eq!(fs::metadata(d.join("photos/a.jpg")).unwrap().permissions().mode() & 0o111, 0o111);
        // second extraction never overwrites: "photos 2"
        assert_eq!(extract_zip(&zip, &d).unwrap().output, d.join("photos 2"));
        assert!(fs::read_dir(&d).unwrap().all(|e| !e.unwrap().file_name().to_string_lossy().contains("ffpartial")));
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn reports_every_byte_and_a_cancel_leaves_nothing() {
        use std::sync::atomic::{AtomicU64, Ordering};
        let d = tmp("tracked");
        let zip = d.join("big.zip");
        make_zip(&zip, &[("a.bin", &vec![1u8; 300_000]), ("b.bin", &vec![2u8; 200_000]), (".DS_Store", b"x")]);
        assert_eq!(unzipped_size(&zip), 500_000);
        let control = Control::new();
        assert!(matches!(extract_zip_tracked(&zip, &d, None, &control, &|_| control.cancel()), Err(OpError::Cancelled)));
        assert_eq!(fs::read_dir(&d).unwrap().count(), 1, "only the archive itself is left");
        let done = AtomicU64::new(0);
        extract_zip_tracked(&zip, &d, None, &Control::new(), &|n| { done.fetch_add(n, Ordering::Relaxed); }).unwrap();
        assert_eq!(done.load(Ordering::Relaxed), 500_000);
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn single_top_folder_becomes_the_result() {
        let d = tmp("single");
        let zip = d.join("download.zip");
        make_zip(&zip, &[("Project/", b""), ("Project/readme.md", b"hi")]);
        let r = extract_zip(&zip, &d).unwrap();
        assert_eq!(r.output, d.join("Project"));
        assert_eq!(fs::read(d.join("Project/readme.md")).unwrap(), b"hi");
        fs::remove_dir_all(d).unwrap();
    }
}
