//! Taking things out of an archive: all of it, some of it, or one file to look at.
//!
//! - Clean: system clutter (`.DS_Store`, `__MACOSX/`, `._X` beside `X`, `Thumbs.db`…) stays behind.
//! - Safe: nothing is written outside the destination, links may only point inside it, free
//!   space is checked first, and an entry never writes more than it declares.
//! - Whole or not at all: everything goes into a hidden folder first and is moved into place
//!   at the end. Stopped or failed, it leaves nothing behind.
//! - A download stays a download: the mark macOS puts on files from the internet is passed on,
//!   so an app that comes out of an archive is checked as if it had been downloaded itself.

use std::collections::{HashMap, HashSet};
use std::ffi::CString;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::os::fd::AsRawFd;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{FileExt, OpenOptionsExt, symlink};
use std::path::{Component, Path, PathBuf};
use std::sync::{Mutex, mpsc};
use std::time::{Duration, UNIX_EPOCH};

use rayon::prelude::*;

use super::{Catalog, NONE, ROOT, Shape, catalog, locate, stem, system, tidy, zipdir};
use crate::ops::{OpError, OpResult, unique_name};
use crate::transfer::Control;

#[derive(Debug, Default)]
pub struct Report {
    /// What is in the destination now: one folder, or one item for each that was asked for.
    pub outputs: Vec<PathBuf>,
    pub files: u64,
    pub folders: u64,
    pub bytes: u64,
    pub skipped_junk: u64,
    /// Entries refused for safety (escaping paths, unsafe links).
    pub skipped_unsafe: u64,
    pub failed: Vec<String>,
}

const JUNK: &[&str] = &[
    ".DS_Store", "Icon\r", ".Spotlight-V100", ".fseventsd", ".Trashes", ".TemporaryItems", "Thumbs.db", "desktop.ini", "__MACOSX",
];

fn err(p: &Path) -> impl FnOnce(io::Error) -> OpError + '_ {
    move |e| if e.kind() == io::ErrorKind::Interrupted { OpError::Cancelled } else { OpError::Io(p.to_path_buf(), e) }
}

#[derive(Default)]
struct Plan {
    files: Vec<(u32, PathBuf)>,
    dirs: Vec<(u32, PathBuf)>,
    links: Vec<(u32, PathBuf)>,
    bytes: u64,
    junk: u64,
    refused: u64,
    locked: bool,
}

/// What has to be written for `top` and everything in it, under the name `rel`.
fn plan(c: &Catalog, top: u32, rel: PathBuf, p: &mut Plan) {
    let mut stack = vec![(top, rel)];
    while let Some((n, rel)) = stack.pop() {
        let node = &c.nodes[n as usize];
        match node.shape {
            Shape::File => {
                p.bytes += node.size;
                p.locked |= node.locked;
                p.files.push((n, rel));
                continue;
            }
            Shape::Link => {
                p.locked |= node.locked;
                p.links.push((n, rel));
                continue;
            }
            Shape::Other => {
                p.refused += 1;
                continue;
            }
            Shape::Dir => {}
        }
        // `._X` belongs to macOS only when `X` is there too; a file really named "._config" is kept.
        let apple = c.children(n).any(|k| c.name(k).starts_with("._"));
        let names: HashSet<&str> = if apple { c.children(n).map(|k| c.name(k)).collect() } else { HashSet::new() };
        for k in c.children(n) {
            let name = c.name(k);
            if JUNK.contains(&name) || (apple && name.strip_prefix("._").is_some_and(|x| names.contains(x))) {
                c.walk(k, &mut |j| p.junk += (c.nodes[j as usize].source != NONE) as u64);
                continue;
            }
            stack.push((k, rel.join(name)));
        }
        if !rel.as_os_str().is_empty() {
            p.dirs.push((n, rel));
        }
    }
}

fn plan_all(c: &Catalog) -> Plan {
    let mut p = Plan { refused: c.unsafe_entries, ..Default::default() };
    plan(c, ROOT, PathBuf::new(), &mut p);
    p
}

/// Bytes that taking these places out of their archives writes.
pub fn size_of(paths: &[String]) -> u64 {
    paths
        .iter()
        .filter_map(|p| {
            let (archive, inner) = locate(p)?;
            let c = catalog(&fs::canonicalize(archive).ok()?).ok()?;
            let mut p = Plan::default();
            plan(&c, c.find(inner)?, PathBuf::new(), &mut p);
            Some(p.bytes)
        })
        .sum()
}

fn free_space(dir: &Path) -> Option<u64> {
    let c = CString::new(dir.as_os_str().as_bytes()).ok()?;
    // SAFETY: all-zero is a valid statfs; the path and out-pointer are valid.
    unsafe {
        let mut st: libc::statfs = std::mem::zeroed();
        (libc::statfs(c.as_ptr(), &mut st) == 0).then(|| st.f_bavail * st.f_bsize as u64)
    }
}

const QUARANTINE: &std::ffi::CStr = c"com.apple.quarantine";

/// The "downloaded from the internet" mark of a file, if it has one.
fn quarantine(path: &Path) -> Option<Vec<u8>> {
    let c = CString::new(path.as_os_str().as_bytes()).ok()?;
    let mut value = vec![0u8; 512];
    // SAFETY: valid strings, and a buffer of the length given.
    let n = unsafe { libc::getxattr(c.as_ptr(), QUARANTINE.as_ptr(), value.as_mut_ptr().cast(), value.len(), 0, 0) };
    (n > 0).then(|| {
        value.truncate(n as usize);
        value
    })
}

/// How the files of one job are made.
struct Maker<'a> {
    base: &'a Path,
    mark: Option<Vec<u8>>,
    control: &'a Control,
    progress: &'a (dyn Fn(u64) + Sync),
}

impl Maker<'_> {
    fn create(&self, rel: &Path, mode: u16) -> io::Result<File> {
        let mode = if mode == 0 { 0o644 } else { mode as u32 | 0o600 };
        let f = OpenOptions::new().write(true).create_new(true).mode(mode).open(self.base.join(rel))?;
        if let Some(m) = &self.mark {
            // SAFETY: an open file, a valid name, and a buffer of the length given.
            unsafe { libc::fsetxattr(f.as_raw_fd(), QUARANTINE.as_ptr(), m.as_ptr().cast(), m.len(), 0, 0) };
        }
        Ok(f)
    }

    fn date(&self, f: &File, modified_ms: i64) {
        if modified_ms > 0 {
            let _ = f.set_modified(UNIX_EPOCH + Duration::from_millis(modified_ms as u64));
        }
    }

    fn discard(&self, rel: &Path) {
        let _ = fs::remove_file(self.base.join(rel));
    }
}

/// Files small enough to be handed to another thread whole.
const SMALL: u64 = 1 << 20;

/// Writes everything planned below `base`. Returns what failed.
fn write(archive: &Path, c: &Catalog, p: &Plan, base: &Path, password: Option<&str>, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> OpResult<(Vec<String>, u64)> {
    let mut dirs: Vec<&PathBuf> = p.dirs.iter().map(|d| &d.1).collect();
    dirs.sort_unstable();
    for d in dirs {
        let d = base.join(d);
        fs::create_dir_all(&d).map_err(err(&d))?;
    }
    let maker = Maker { base, mark: quarantine(archive), control, progress };
    let plain = !p.locked && c.packed.as_ref().is_some_and(|t| p.files.iter().chain(&p.links).all(|(n, _)| t[c.nodes[*n as usize].source as usize].is_plain()));
    let mut targets: HashMap<u32, String> = HashMap::new();
    let mut failed = if let (true, Some(table)) = (plain, &c.packed) {
        zip(archive, c, table, p, &maker, &mut targets)?
    } else {
        others(archive, c, p, &maker, password, &mut targets)?
    };
    if control.is_cancelled() {
        return Err(OpError::Cancelled);
    }
    // Links last, so that nothing is ever written through one, and only if they stay inside.
    let mut refused = 0;
    for (n, rel) in &p.links {
        let made = targets.get(n).is_some_and(|t| stays_inside(rel, t) && symlink(t, base.join(rel)).is_ok());
        refused += !made as u64;
    }
    // Putting files in a folder changed its date.
    for (n, rel) in &p.dirs {
        let node = &c.nodes[*n as usize];
        if node.modified_ms > 0 {
            if let Ok(d) = File::open(base.join(rel)) {
                maker.date(&d, node.modified_ms);
            }
        }
    }
    failed.sort_unstable();
    Ok((failed, refused))
}

fn stays_inside(rel: &Path, target: &str) -> bool {
    if target.is_empty() || target.starts_with('/') {
        return false;
    }
    let mut depth = 0;
    rel.parent().unwrap_or(Path::new("")).join(target).components().all(|c| {
        match c {
            Component::ParentDir => depth -= 1,
            Component::Normal(_) => depth += 1,
            _ => {}
        }
        depth >= 0
    })
}

/// A ZIP: every core takes files, all reading from the one open archive.
fn zip(archive: &Path, c: &Catalog, table: &[zipdir::Packed], p: &Plan, maker: &Maker, targets: &mut HashMap<u32, String>) -> OpResult<Vec<String>> {
    let file = File::open(archive).map_err(err(archive))?;
    let packed = |n: u32| &table[c.nodes[n as usize].source as usize];
    // The largest first keeps every core busy until the end.
    let mut order: Vec<&(u32, PathBuf)> = p.files.iter().collect();
    order.sort_by_key(|(n, _)| std::cmp::Reverse(c.nodes[*n as usize].size));
    let failed = order
        .par_iter()
        .map_init(zipdir::Buffers::default, |buffers, (n, rel)| {
            let node = &c.nodes[*n as usize];
            let mut make = || -> io::Result<()> {
                if !maker.control.carry_on() {
                    return Err(super::stopped());
                }
                let mut out = maker.create(rel, node.mode)?;
                zipdir::unpack(&file, packed(*n), buffers, maker.control, |bytes| {
                    out.write_all(bytes)?;
                    (maker.progress)(bytes.len() as u64);
                    Ok(())
                })?;
                maker.date(&out, node.modified_ms);
                Ok(())
            };
            make().err().map(|e| {
                if e.kind() != io::ErrorKind::AlreadyExists {
                    maker.discard(rel);
                }
                format!("{}: {e}", rel.display())
            })
        })
        .flatten()
        .collect();
    let mut buffers = zipdir::Buffers::default();
    for (n, _) in &p.links {
        let mut t = Vec::new();
        if packed(*n).size < 4096 && zipdir::unpack(&file, packed(*n), &mut buffers, maker.control, |b| { t.extend_from_slice(b); Ok(()) }).is_ok() {
            targets.insert(*n, String::from_utf8_lossy(&t).into_owned());
        }
    }
    Ok(failed)
}

/// Every other kind can only be read from front to back. One thread unpacks; the small files,
/// where making the file takes longer than unpacking it, are written by others meanwhile.
fn others(archive: &Path, c: &Catalog, p: &Plan, maker: &Maker, password: Option<&str>, targets: &mut HashMap<u32, String>) -> OpResult<Vec<String>> {
    let is_zip = c.packed.is_some();
    // A ZIP read this way comes in another order than its table, so its entries are matched by name.
    let by_name: HashMap<String, u32> = if is_zip { p.files.iter().chain(&p.links).map(|(n, _)| (system::composed(c.path(*n)), *n)).collect() } else { HashMap::new() };
    let mut wanted: HashMap<u32, &PathBuf> = p.files.iter().chain(&p.links).map(|(n, rel)| (*n, rel)).collect();
    let by_source: HashMap<u32, u32> = if is_zip { HashMap::new() } else { wanted.keys().map(|n| (c.nodes[*n as usize].source, *n)).collect() };
    let failures = Mutex::new(Vec::new());
    let fail = |rel: &Path, e: &dyn std::fmt::Display| failures.lock().unwrap_or_else(|p| p.into_inner()).push(format!("{}: {e}", rel.display()));
    let mut reader = system::Reader::open(archive, password).map_err(err(archive))?;
    let mut twins: Vec<(u32, String)> = Vec::new();

    let (send, take) = mpsc::sync_channel::<(u32, Vec<u8>)>(64);
    let take = Mutex::new(take);
    let rels = wanted.clone();
    let read = std::thread::scope(|s| -> OpResult<()> {
        // Moved in, so that it closes however this ends and the writers stop.
        let send = send;
        for _ in 0..std::thread::available_parallelism().map_or(4, |n| n.get()).clamp(2, 6) {
            s.spawn(|| {
                loop {
                    let Ok((n, data)) = take.lock().unwrap_or_else(|p| p.into_inner()).recv() else { return };
                    let (rel, node) = (rels[&n], &c.nodes[n as usize]);
                    let made = maker.create(rel, node.mode).and_then(|mut f| {
                        f.write_all(&data)?;
                        maker.date(&f, node.modified_ms);
                        Ok(())
                    });
                    match made {
                        Ok(()) => (maker.progress)(data.len() as u64),
                        Err(e) => fail(rel, &e),
                    }
                }
            });
        }
        let mut source = 0;
        while !wanted.is_empty() {
            if !maker.control.carry_on() {
                return Err(OpError::Cancelled);
            }
            let item = match reader.next() {
                Ok(Some(i)) => i,
                Ok(None) => break,
                Err(e) => return Err(unreadable(archive, e, is_zip, password)),
            };
            let n = if is_zip { tidy(&item.name).and_then(|t| by_name.get(&*t).copied()) } else { by_source.get(&source).copied() };
            source += 1;
            let Some(n) = n else { continue };
            let Some(rel) = wanted.remove(&n) else { continue };
            let node = &c.nodes[n as usize];
            if node.shape == Shape::Link {
                let mut t = item.link.unwrap_or_default();
                if t.is_empty() {
                    let mut raw = Vec::new();
                    while let Ok(Some((b, _))) = reader.block() {
                        raw.extend_from_slice(b);
                        if raw.len() > 4096 { break }
                    }
                    t = String::from_utf8_lossy(&raw).into_owned();
                }
                targets.insert(n, t);
                continue;
            }
            if let Some(first) = item.same_as {
                twins.push((n, first));
                continue;
            }
            let limit = if node.size_known { node.size } else { u64::MAX };
            let mut data = Vec::new();
            let mut out = None;
            if limit > SMALL {
                match maker.create(rel, node.mode) {
                    Ok(f) => out = Some(f),
                    Err(e) => {
                        fail(rel, &e);
                        continue;
                    }
                }
            } else {
                data.reserve_exact(limit as usize);
            }
            let mut end = 0;
            let result = loop {
                if !maker.control.carry_on() {
                    return Err(OpError::Cancelled);
                }
                match reader.block() {
                    Ok(None) => break Ok(()),
                    Ok(Some((b, at))) => {
                        end = at + b.len() as u64;
                        if end > limit {
                            break Err(io::Error::other("entry is larger than it declares (possible zip bomb)"));
                        }
                        if let Some(f) = &out {
                            if let Err(e) = f.write_all_at(b, at) {
                                break Err(e);
                            }
                            (maker.progress)(b.len() as u64);
                        } else {
                            data.resize(at as usize, 0);
                            data.extend_from_slice(b);
                        }
                    }
                    Err(e) => {
                        let e = unreadable(archive, e, is_zip, password);
                        if matches!(e, OpError::NeedsPassword | OpError::WrongPassword) {
                            return Err(e);
                        }
                        break Err(io::Error::other(e.to_string()));
                    }
                }
            };
            if let Err(e) = result {
                fail(rel, &e);
                if out.is_some() {
                    maker.discard(rel);
                }
                continue;
            }
            match out {
                Some(f) => {
                    // A file that ends in a hole has no block there.
                    if limit != u64::MAX && end < limit {
                        let _ = f.set_len(limit);
                    }
                    maker.date(&f, node.modified_ms);
                }
                None => {
                    data.resize(limit as usize, 0);
                    if send.send((n, data)).is_err() {
                        return Err(OpError::Io(archive.to_path_buf(), io::Error::other("the files could not be written")));
                    }
                }
            }
        }
        Ok(())
    });
    read?;
    for (n, first) in twins {
        let rel = rels[&n];
        let from = tidy(&first).and_then(|t| c.find(&t)).and_then(|k| rels.get(&k));
        match from {
            Some(from) => {
                if let Err(e) = fs::copy(maker.base.join(from), maker.base.join(rel)) {
                    fail(rel, &e);
                }
            }
            None => fail(rel, &format!("it is a second name for “{first}”, which has to be taken out with it")),
        }
    }
    for rel in wanted.values() {
        fail(rel, &"it could not be found in the archive");
    }
    Ok(failures.into_inner().unwrap_or_else(|p| p.into_inner()))
}

fn unreadable(archive: &Path, e: io::Error, is_zip: bool, password: Option<&str>) -> OpError {
    let said = e.to_string().to_lowercase();
    if said.contains("passphrase") || said.contains("password") || said.contains("encrypt") || said.contains("crypto") {
        if !is_zip {
            return OpError::Io(archive.to_path_buf(), io::Error::other(super::LOCKED));
        }
        return if password.is_some() { OpError::WrongPassword } else { OpError::NeedsPassword };
    }
    OpError::Io(archive.to_path_buf(), e)
}

/// A hidden folder in `dest` that is gone again unless it was moved into place.
struct Partial(PathBuf);

impl Partial {
    fn new(dest: &Path, name: &str) -> OpResult<Partial> {
        static NEXT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
        let n = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let p = dest.join(format!(".{name}.ffpartial-{}-{n}", std::process::id()));
        fs::create_dir(&p).map_err(err(&p))?;
        Ok(Partial(p))
    }
}

impl Drop for Partial {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn check(archive: &Path, c: &Catalog, p: &Plan, dest: &Path, password: Option<&str>) -> OpResult<()> {
    if p.locked && c.packed.is_none() {
        return Err(OpError::Io(archive.to_path_buf(), io::Error::other(super::LOCKED)));
    }
    if p.locked && password.is_none() {
        return Err(OpError::NeedsPassword);
    }
    match free_space(dest) {
        Some(free) if p.bytes > free => Err(OpError::Io(
            dest.to_path_buf(),
            io::Error::other(format!("not enough space: needs {} MB, {} MB free", p.bytes / 1_000_000, free / 1_000_000)),
        )),
        _ => Ok(()),
    }
}

/// Unpacks a whole archive into `dest`. An archive with one folder at its top becomes that
/// folder; anything else goes into a folder named after the archive.
pub fn extract_all(archive: &Path, dest: &Path, password: Option<&str>, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> OpResult<Report> {
    let c = catalog(archive).map_err(err(archive))?;
    let p = plan_all(&c);
    check(archive, &c, &p, dest, password)?;
    let file_name = archive.file_name().map_or_else(|| "Archive".into(), |s| s.to_string_lossy().into_owned());
    let own = stem(&file_name);
    let partial = Partial::new(dest, own)?;
    let (failed, refused) = write(archive, &c, &p, &partial.0, password, control, progress)?;

    let top: Vec<_> = fs::read_dir(&partial.0).map_err(err(&partial.0))?.filter_map(Result::ok).collect();
    let (from, name) = match &top[..] {
        [one] if one.file_type().is_ok_and(|t| t.is_dir()) => (one.path(), one.file_name().to_string_lossy().into_owned()),
        _ => (partial.0.clone(), own.to_string()),
    };
    let out = dest.join(unique_name(dest, &name));
    fs::rename(&from, &out).map_err(err(&out))?;
    Ok(report(&p, failed, refused, vec![out]))
}

fn report(p: &Plan, failed: Vec<String>, refused: u64, outputs: Vec<PathBuf>) -> Report {
    Report {
        files: (p.files.len() - failed.len().min(p.files.len())) as u64,
        folders: p.dirs.len() as u64,
        bytes: p.bytes,
        skipped_junk: p.junk,
        skipped_unsafe: p.refused + refused,
        failed,
        outputs,
    }
}

/// Takes some items out of one archive and puts them in `dest`, beside what is there.
pub fn extract(paths: &[String], dest: &Path, password: Option<&str>, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> OpResult<Report> {
    let gone = |p: &str| OpError::Io(PathBuf::from(p), io::Error::from(io::ErrorKind::NotFound));
    let mut whole = Report::default();
    // Items of the same archive are read in one pass.
    let mut groups: Vec<(String, Vec<&str>)> = Vec::new();
    for p in paths {
        let (archive, inner) = locate(p).ok_or_else(|| gone(p))?;
        match groups.iter_mut().find(|g| g.0 == archive) {
            Some(g) => g.1.push(inner),
            None => groups.push((archive.to_string(), vec![inner])),
        }
    }
    for (archive, inners) in groups {
        let archive = fs::canonicalize(&archive).map_err(err(Path::new(&archive)))?;
        let c = catalog(&archive).map_err(err(&archive))?;
        let partial = Partial::new(dest, "items")?;
        let mut p = Plan::default();
        let mut tops: Vec<String> = Vec::new();
        for inner in inners {
            let n = c.find(inner).ok_or_else(|| gone(inner))?;
            let name = if n == ROOT { stem(&archive.file_name().unwrap_or_default().to_string_lossy()).to_string() } else { c.name(n).to_string() };
            // Two items of one name, from different folders.
            let mut own = name.clone();
            let mut i = 2;
            while tops.iter().any(|t| t.eq_ignore_ascii_case(&own)) {
                own = match name.rsplit_once('.') {
                    Some((a, b)) if !a.is_empty() => format!("{a} {i}.{b}"),
                    _ => format!("{name} {i}"),
                };
                i += 1;
            }
            plan(&c, n, PathBuf::from(&own), &mut p);
            tops.push(own);
        }
        check(&archive, &c, &p, dest, password)?;
        let (failed, refused) = write(&archive, &c, &p, &partial.0, password, control, progress)?;
        let mut outputs = Vec::new();
        for t in tops {
            let from = partial.0.join(&t);
            if fs::symlink_metadata(&from).is_err() {
                continue; // it failed, and the report says so
            }
            let out = dest.join(unique_name(dest, &t));
            fs::rename(&from, &out).map_err(err(&out))?;
            outputs.push(out);
        }
        let r = report(&p, failed, refused, outputs);
        whole.outputs.extend(r.outputs);
        whole.failed.extend(r.failed);
        whole.files += r.files;
        whole.folders += r.folders;
        whole.bytes += r.bytes;
        whole.skipped_junk += r.skipped_junk;
        whole.skipped_unsafe += r.skipped_unsafe;
    }
    Ok(whole)
}

/// A real file with what is at a place in an archive, to open or to look at. Kept in `cache`,
/// so asking again is instant, and write-protected: a change to it would not reach the archive.
pub fn open_copy(path: &str, cache: &Path, password: Option<&str>, control: &Control) -> OpResult<PathBuf> {
    let gone = || OpError::Io(PathBuf::from(path), io::Error::from(io::ErrorKind::NotFound));
    let (archive, inner) = locate(path).ok_or_else(gone)?;
    let archive = fs::canonicalize(archive).map_err(err(Path::new(archive)))?;
    let c = catalog(&archive).map_err(err(&archive))?;
    let n = c.find(inner).filter(|&n| n != ROOT).ok_or_else(gone)?;
    let node = &c.nodes[n as usize];
    let stamp = super::stamp(&archive).map_err(err(&archive))?;
    let mut h = std::collections::hash_map::DefaultHasher::new();
    std::hash::Hash::hash(&(&archive, stamp, n), &mut h);
    let dir = cache.join(format!("{:016x}", std::hash::Hasher::finish(&h)));
    let out = dir.join(c.name(n));
    if fs::symlink_metadata(&out).is_ok_and(|m| node.shape != Shape::File || !node.size_known || m.len() == node.size) {
        return Ok(out);
    }
    fs::create_dir_all(&dir).map_err(err(&dir))?;
    let r = extract(&[path.to_string()], &dir, password, control, &|_| {})?;
    if let Some(e) = r.failed.first() {
        return Err(OpError::Io(PathBuf::from(path), io::Error::other(e.clone())));
    }
    let out = r.outputs.into_iter().next().ok_or_else(gone)?;
    if node.shape == Shape::File {
        let _ = fs::set_permissions(&out, std::os::unix::fs::PermissionsExt::from_mode(0o400 | (node.mode as u32 & 0o500)));
    }
    Ok(out)
}

/// The contents of one file in an ordinary ZIP, kept in memory: for thumbnails. None if it is
/// larger than `max`, needs a password, or is in a kind of archive that has to be read from the start.
pub fn peek(path: &str, max: u64) -> Option<Vec<u8>> {
    let (archive, inner) = locate(path)?;
    let archive = fs::canonicalize(archive).ok()?;
    let c = catalog(&archive).ok()?;
    let node = &c.nodes[c.find(inner)? as usize];
    let entry = c.packed.as_ref()?.get(node.source as usize)?;
    if node.shape != Shape::File || node.locked || node.size > max || !entry.is_plain() {
        return None;
    }
    let mut out = Vec::with_capacity(node.size as usize);
    zipdir::unpack(&File::open(&archive).ok()?, entry, &mut zipdir::Buffers::default(), &Control::new(), |b| {
        out.extend_from_slice(b);
        Ok(())
    })
    .ok()?;
    Some(out)
}
