//! Files that are the same, byte for byte, kept in more than one place.
//!
//! Candidates come from the disk index (files of equal length). Here they
//! are read and compared, and can then be made to share their storage:
//! every copy stays where it is, with its own name and dates, but the
//! bytes are kept once (an APFS clone). Nothing is deleted.

use std::collections::HashMap;
use std::ffi::CString;
use std::fs;
use std::io::{self, Read, Seek, SeekFrom};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

use sha2::{Digest, Sha256};

use crate::transfer::Control;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Group {
    /// Length of each copy.
    pub size: u64,
    /// The copies; the first is the one the others would be cloned from.
    pub paths: Vec<String>,
    /// Space given back if they share their storage.
    pub reclaim: u64,
}

const EDGE: usize = 64 * 1024;

/// The clone family a file belongs to (files in one family share blocks).
fn clone_id(path: &Path) -> u64 {
    let Ok(c) = CString::new(path.as_os_str().as_bytes()) else { return 0 };
    let mut list: libc::attrlist = unsafe { std::mem::zeroed() };
    list.bitmapcount = libc::ATTR_BIT_MAP_COUNT as u16;
    list.forkattr = 0x0000_0100; // ATTR_CMNEXT_CLONEID
    let mut buf = [0u8; 16];
    // SAFETY: a valid path, attribute list and buffer; FSOPT_ATTR_CMN_EXTENDED reads the fork field as extended common attributes.
    let rc = unsafe { libc::getattrlist(c.as_ptr(), &mut list as *mut _ as *mut libc::c_void, buf.as_mut_ptr() as *mut libc::c_void, buf.len(), 0x20 | libc::FSOPT_NOFOLLOW as u32) };
    if rc != 0 {
        return 0;
    }
    u64::from_ne_bytes(buf[4..12].try_into().unwrap_or([0; 8]))
}

/// A quick fingerprint: the first and last 64 KB.
fn edges(path: &Path, size: u64) -> io::Result<[u8; 32]> {
    let mut f = fs::File::open(path)?;
    let mut h = Sha256::new();
    let mut buf = vec![0u8; EDGE];
    let n = f.read(&mut buf)?;
    h.update(&buf[..n]);
    if size > (EDGE * 2) as u64 {
        f.seek(SeekFrom::End(-(EDGE as i64)))?;
        let n = f.read(&mut buf)?;
        h.update(&buf[..n]);
    }
    Ok(h.finalize().into())
}

fn whole(path: &Path, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> io::Result<Option<[u8; 32]>> {
    let mut f = fs::File::open(path)?;
    let mut h = Sha256::new();
    let mut buf = vec![0u8; 1 << 20];
    loop {
        if !control.carry_on() {
            return Ok(None);
        }
        let n = f.read(&mut buf)?;
        if n == 0 {
            return Ok(Some(h.finalize().into()));
        }
        h.update(&buf[..n]);
        progress(n as u64);
    }
}

/// From groups of files with the same length, finds those that really are
/// the same. Files that changed since the index saw them, hard links,
/// and anything unreadable are left out. Biggest saving first.
/// Returns what was found so far if cancelled.
pub fn confirm(candidates: &[Vec<String>], control: &Control, progress: &(dyn Fn(u64) + Sync)) -> Vec<Group> {
    let mut out = Vec::new();
    for group in candidates {
        if !control.carry_on() {
            break;
        }
        // Same length still, a plain file, one name only; one path per inode.
        let mut seen_inodes = std::collections::HashSet::new();
        let mut live: Vec<(&String, u64)> = Vec::new();
        for p in group {
            let Ok(m) = fs::symlink_metadata(p) else { continue };
            if m.is_file() && m.nlink() == 1 && seen_inodes.insert((m.dev(), m.ino())) {
                live.push((p, m.len()));
            }
        }
        let mut by_len: HashMap<u64, Vec<&String>> = HashMap::new();
        for (p, len) in live {
            by_len.entry(len).or_default().push(p);
        }
        for (size, same_len) in by_len {
            if same_len.len() < 2 || size == 0 {
                continue;
            }
            let mut by_edge: HashMap<[u8; 32], Vec<&String>> = HashMap::new();
            for p in same_len {
                if let Ok(e) = edges(Path::new(p), size) {
                    by_edge.entry(e).or_default().push(p);
                }
            }
            for likely in by_edge.into_values().filter(|v| v.len() > 1) {
                let mut by_hash: HashMap<[u8; 32], Vec<&String>> = HashMap::new();
                for p in likely {
                    match whole(Path::new(p), control, progress) {
                        Ok(Some(h)) => by_hash.entry(h).or_default().push(p),
                        Ok(None) => return finish(out),
                        Err(_) => {}
                    }
                }
                for same in by_hash.into_values().filter(|v| v.len() > 1) {
                    let mut paths: Vec<String> = same.into_iter().cloned().collect();
                    paths.sort();
                    // Copies that are clones of each other already share their storage.
                    let mut families = std::collections::HashSet::new();
                    let mut separate = 0u64;
                    for p in &paths {
                        let id = clone_id(Path::new(p));
                        if id == 0 || families.insert(id) {
                            separate += 1;
                        }
                    }
                    out.push(Group { size, paths, reclaim: size * separate.saturating_sub(1) });
                }
            }
        }
    }
    finish(out)
}

fn finish(mut out: Vec<Group>) -> Vec<Group> {
    out.retain(|g| g.reclaim > 0);
    out.sort_by(|a, b| b.reclaim.cmp(&a.reclaim).then_with(|| a.paths.cmp(&b.paths)));
    out
}

fn same_bytes(a: &Path, b: &Path) -> io::Result<bool> {
    let (mut fa, mut fb) = (fs::File::open(a)?, fs::File::open(b)?);
    if fa.metadata()?.len() != fb.metadata()?.len() {
        return Ok(false);
    }
    let (mut ba, mut bb) = (vec![0u8; 1 << 20], vec![0u8; 1 << 20]);
    loop {
        let n = fa.read(&mut ba)?;
        let mut got = 0;
        while got < n {
            let m = fb.read(&mut bb[got..n])?;
            if m == 0 {
                return Ok(false);
            }
            got += m;
        }
        if ba[..n] != bb[..n] {
            return Ok(false);
        }
        if n == 0 {
            return Ok(true);
        }
    }
}

/// Makes every file in `paths` share the storage of the first. Each is
/// compared with the first once more, right before; a file that differs
/// (it changed since it was found) is left alone. Names, places, dates,
/// tags and permissions all stay. Returns the bytes given back.
pub fn share_storage(paths: &[String]) -> io::Result<u64> {
    let Some(keep) = paths.first().map(PathBuf::from) else { return Ok(0) };
    let keep_family = clone_id(&keep);
    let mut reclaimed = 0;
    for other in paths.iter().skip(1).map(PathBuf::from) {
        let meta = fs::symlink_metadata(&other)?;
        if !meta.is_file() || meta.nlink() != 1 || meta.dev() != fs::metadata(&keep)?.dev() {
            continue;
        }
        let family = clone_id(&other);
        if (family != 0 && family == keep_family) || !same_bytes(&keep, &other)? {
            continue;
        }
        let name = other.file_name().unwrap_or_default().to_string_lossy();
        let temp = other.with_file_name(format!(".{name}.ffclone-{}", std::process::id()));
        let _ = fs::remove_file(&temp);
        let (k, t, o) = (cpath(&keep)?, cpath(&temp)?, cpath(&other)?);
        // SAFETY: valid NUL-terminated paths. The clone gets the other
        // file's metadata, then takes its place in one atomic step.
        unsafe {
            if libc::clonefile(k.as_ptr(), t.as_ptr(), 0) != 0 {
                return Err(io::Error::last_os_error());
            }
            if libc::copyfile(o.as_ptr(), t.as_ptr(), std::ptr::null_mut(), libc::COPYFILE_METADATA) != 0 || libc::rename(t.as_ptr(), o.as_ptr()) != 0 {
                let e = io::Error::last_os_error();
                let _ = fs::remove_file(&temp);
                return Err(e);
            }
        }
        reclaimed += meta.len();
    }
    Ok(reclaimed)
}

fn cpath(p: &Path) -> io::Result<CString> {
    CString::new(p.as_os_str().as_bytes()).map_err(|_| io::Error::other("bad path"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_real_duplicates_and_makes_them_share() {
        let d = std::env::temp_dir().join(format!("ff-dups-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(d.join("sub")).unwrap();
        let data: Vec<u8> = (0..3_000_000u32).map(|i| (i * 7 % 253) as u8).collect();
        let mut near = data.clone();
        near[1_500_000] ^= 1; // same length, same edges, different middle
        let p = |n: &str| d.join(n).display().to_string();
        for n in ["a.bin", "sub/b.bin", "c.bin"] {
            fs::write(d.join(n), &data).unwrap();
        }
        fs::write(d.join("near.bin"), &near).unwrap();
        let all = vec![vec![p("a.bin"), p("sub/b.bin"), p("c.bin"), p("near.bin"), p("missing.bin")]];
        let found = confirm(&all, &Control::new(), &|_| {});
        assert_eq!(found, [Group { size: 3_000_000, paths: vec![p("a.bin"), p("c.bin"), p("sub/b.bin")], reclaim: 6_000_000 }]);

        let before = fs::metadata(d.join("sub/b.bin")).unwrap().modified().unwrap();
        assert_eq!(share_storage(&found[0].paths).unwrap(), 6_000_000);
        for n in ["a.bin", "sub/b.bin", "c.bin"] {
            assert!(fs::read(d.join(n)).unwrap() == data, "{n} still holds the same bytes");
        }
        assert_eq!(fs::metadata(d.join("sub/b.bin")).unwrap().modified().unwrap(), before, "its date is kept");
        assert_eq!(fs::read_dir(&d).unwrap().count(), 4, "no leftovers");
        // Now they share: nothing more to reclaim, and doing it again changes nothing.
        assert!(confirm(&all, &Control::new(), &|_| {}).is_empty());
        assert_eq!(share_storage(&found[0].paths).unwrap(), 0);
        fs::remove_dir_all(d).unwrap();
    }
}
