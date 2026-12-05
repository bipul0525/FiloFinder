//! Creating ZIP archives ("Compress").
//!
//! - Clean: `.DS_Store` and other system junk is left out, so the archive
//!   opens without clutter on any system.
//! - Safe: written under a hidden partial name next to the destination and
//!   renamed into place when complete; never replaces an existing file.
//! - Faithful: folders (including empty ones), permissions, modification
//!   times and symbolic links are kept.

use std::fs::{self, File};
use std::io::{self, BufWriter, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::time::UNIX_EPOCH;

use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipWriter};

use crate::ops::{OpError, OpResult, unique_name};

const JUNK: &[&str] = &[".DS_Store", "Icon\r", ".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems"];

#[derive(Debug, Default)]
pub struct ZipReport {
    /// The archive that was created.
    pub output: PathBuf,
    pub files: u64,
    pub folders: u64,
    /// Bytes read from the files that went in.
    pub bytes: u64,
}

fn err(p: &Path) -> impl FnOnce(io::Error) -> OpError + '_ {
    move |e| OpError::Io(p.to_path_buf(), e)
}

fn zip_err(p: &Path) -> impl FnOnce(zip::result::ZipError) -> OpError + '_ {
    move |e| OpError::Io(p.to_path_buf(), io::Error::other(e.to_string()))
}

fn options(meta: &fs::Metadata) -> SimpleFileOptions {
    let mut o = SimpleFileOptions::default()
        .compression_method(CompressionMethod::Deflated)
        .unix_permissions(meta.permissions().mode() & 0o7777)
        .large_file(meta.len() >= u32::MAX as u64);
    let secs = meta.modified().ok().and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map(|d| d.as_secs() as i64);
    if let Some(dt) = secs.and_then(zip_time) {
        o = o.last_modified_time(dt);
    }
    o
}

/// Unix seconds → ZIP's local date and time (UTC is used; ZIP has no zone).
fn zip_time(secs: i64) -> Option<zip::DateTime> {
    let days = secs.div_euclid(86_400);
    let rem = secs.rem_euclid(86_400);
    // Civil date from days since 1970-01-01 (Howard Hinnant's algorithm).
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = (doy - (153 * mp + 2) / 5 + 1) as u8;
    let month = (if mp < 10 { mp + 3 } else { mp - 9 }) as u8;
    let year = yoe + era * 400 + i64::from(month <= 2);
    zip::DateTime::from_date_and_time(year as u16, month, day, (rem / 3600) as u8, (rem % 3600 / 60) as u8, (rem % 60) as u8).ok()
}

fn add(w: &mut ZipWriter<BufWriter<File>>, path: &Path, name: &str, report: &mut ZipReport) -> OpResult<()> {
    let file_name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    if JUNK.contains(&file_name.as_str()) {
        return Ok(());
    }
    let meta = fs::symlink_metadata(path).map_err(err(path))?;
    let ft = meta.file_type();
    if ft.is_symlink() {
        let target = fs::read_link(path).map_err(err(path))?;
        w.add_symlink(name, target.to_string_lossy(), options(&meta)).map_err(zip_err(path))?;
        report.files += 1;
    } else if ft.is_dir() {
        w.add_directory(format!("{name}/"), options(&meta)).map_err(zip_err(path))?;
        report.folders += 1;
        let mut children: Vec<PathBuf> = fs::read_dir(path).map_err(err(path))?.filter_map(|e| e.ok().map(|e| e.path())).collect();
        children.sort();
        for child in children {
            let child_name = child.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            add(w, &child, &format!("{name}/{child_name}"), report)?;
        }
    } else if ft.is_file() {
        w.start_file(name, options(&meta)).map_err(zip_err(path))?;
        let mut f = File::open(path).map_err(err(path))?;
        report.bytes += io::copy(&mut f, w).map_err(err(path))?;
        report.files += 1;
    }
    Ok(())
}

/// Compresses `items` into one archive in `dest_dir`. A single item gives
/// "<name>.zip"; several give "Archive.zip". An existing archive of that
/// name is kept and the new one gets a free name ("Archive 2.zip").
pub fn create_zip(items: &[PathBuf], dest_dir: &Path) -> OpResult<ZipReport> {
    let Some(first) = items.first() else {
        return Err(OpError::InvalidName("nothing to compress".into()));
    };
    let base = if items.len() == 1 {
        first.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| "Archive".into())
    } else {
        "Archive".to_string()
    };
    let name = unique_name(dest_dir, &format!("{base}.zip"));
    let output = dest_dir.join(&name);
    let partial = dest_dir.join(format!(".{name}.filofinder-partial"));
    let _ = fs::remove_file(&partial);

    let mut report = ZipReport { output: output.clone(), ..Default::default() };
    let result = (|| {
        let file = File::create(&partial).map_err(err(&partial))?;
        let mut w = ZipWriter::new(BufWriter::with_capacity(1 << 20, file));
        for item in items {
            let top = item.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            add(&mut w, item, &top, &mut report)?;
        }
        let mut inner = w.finish().map_err(zip_err(&partial))?;
        inner.flush().map_err(err(&partial))?;
        Ok(())
    })();
    if let Err(e) = result {
        let _ = fs::remove_file(&partial);
        return Err(e);
    }
    // Never replace: fails if something took the name meanwhile.
    let (from, to) = (
        std::ffi::CString::new(partial.as_os_str().as_bytes()).map_err(|_| OpError::InvalidName(name.clone()))?,
        std::ffi::CString::new(output.as_os_str().as_bytes()).map_err(|_| OpError::InvalidName(name.clone()))?,
    );
    // SAFETY: both are valid NUL-terminated paths.
    if unsafe { libc::renamex_np(from.as_ptr(), to.as_ptr(), libc::RENAME_EXCL) } != 0 {
        let e = io::Error::last_os_error();
        let _ = fs::remove_file(&partial);
        return Err(if e.kind() == io::ErrorKind::AlreadyExists { OpError::Exists(output) } else { OpError::Io(output, e) });
    }
    Ok(report)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::unzip::extract_zip;
    use std::os::unix::fs::symlink;

    fn tmp(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("ff-zipw-{tag}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn round_trip_keeps_content_and_drops_junk() {
        let d = tmp("round");
        let src = d.join("Project");
        fs::create_dir_all(src.join("empty")).unwrap();
        fs::create_dir_all(src.join("sub")).unwrap();
        fs::write(src.join("a.txt"), b"hello").unwrap();
        fs::write(src.join("sub/b.bin"), vec![7u8; 100_000]).unwrap();
        fs::write(src.join(".DS_Store"), b"junk").unwrap();
        fs::write(src.join(".env"), b"KEEP=1").unwrap();
        symlink("a.txt", src.join("link")).unwrap();

        let report = create_zip(&[src.clone()], &d).unwrap();
        assert_eq!(report.output, d.join("Project.zip"));
        assert_eq!((report.files, report.folders), (4, 3)); // a.txt, b.bin, .env, link · Project, empty, sub
        assert!(!d.join(".Project.zip.filofinder-partial").exists());

        // A second archive never replaces the first.
        assert_eq!(create_zip(&[src.clone()], &d).unwrap().output, d.join("Project 2.zip"));

        let out = d.join("out");
        fs::create_dir_all(&out).unwrap();
        let x = extract_zip(&report.output, &out).unwrap();
        assert_eq!(fs::read(x.output.join("a.txt")).unwrap(), b"hello");
        assert_eq!(fs::read(x.output.join("sub/b.bin")).unwrap().len(), 100_000);
        assert_eq!(fs::read(x.output.join(".env")).unwrap(), b"KEEP=1");
        assert!(x.output.join("empty").is_dir());
        assert!(!x.output.join(".DS_Store").exists());
        assert_eq!(fs::read_link(x.output.join("link")).unwrap(), PathBuf::from("a.txt"));
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn several_items_become_archive_zip() {
        let d = tmp("many");
        fs::write(d.join("one.txt"), b"1").unwrap();
        fs::write(d.join("two.txt"), b"2").unwrap();
        let r = create_zip(&[d.join("one.txt"), d.join("two.txt")], &d).unwrap();
        assert_eq!(r.output, d.join("Archive.zip"));
        assert_eq!(r.files, 2);
        fs::remove_dir_all(d).unwrap();
    }
}
