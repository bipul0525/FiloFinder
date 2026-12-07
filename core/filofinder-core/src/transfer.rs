//! Copies and moves that report how far they are, can be paused and
//! cancelled, and compare the copy with the original before the original
//! is removed. The safety rules of `ops` hold here too: nothing is ever
//! overwritten, a copy appears under its real name only when it is whole,
//! and a cancelled or failed move leaves the original where it was.

use std::ffi::{CString, c_char, c_int, c_void};
use std::fs;
use std::io::{self, Read};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::io::AsRawFd;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use crate::ops::{OpError, OpResult, check_not_into_itself, partial_name, remove_any, rename_excl, same_device, validate_name};

/// Lets another thread pause or cancel a transfer that is under way.
#[derive(Default)]
pub struct Control {
    cancelled: AtomicBool,
    paused: AtomicBool,
}

impl Control {
    pub fn new() -> Control {
        Control::default()
    }

    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::Relaxed);
    }

    pub fn set_paused(&self, paused: bool) {
        self.paused.store(paused, Ordering::Relaxed);
    }

    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::Relaxed)
    }

    pub fn is_paused(&self) -> bool {
        self.paused.load(Ordering::Relaxed)
    }

    /// Waits while paused. Returns false if the transfer was cancelled.
    pub(crate) fn carry_on(&self) -> bool {
        while self.paused.load(Ordering::Relaxed) && !self.is_cancelled() {
            std::thread::sleep(Duration::from_millis(40));
        }
        !self.is_cancelled()
    }
}

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct Measure {
    /// Bytes in regular files.
    pub bytes: u64,
    /// Files, folders and links.
    pub items: u64,
}

/// Adds up what a transfer of `paths` has to move.
pub fn measure(paths: &[PathBuf]) -> Measure {
    fn walk(p: &Path, m: &mut Measure) {
        let Ok(meta) = fs::symlink_metadata(p) else { return };
        m.items += 1;
        if meta.is_dir() {
            if let Ok(dir) = fs::read_dir(p) {
                for e in dir.flatten() {
                    walk(&e.path(), m);
                }
            }
        } else if meta.is_file() {
            m.bytes += meta.len();
        }
    }
    let mut m = Measure::default();
    for p in paths {
        walk(p, &mut m);
    }
    m
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Copy,
    /// On the same volume: a rename. To another volume: copy, compare,
    /// then remove the original.
    Move,
    /// Copy and compare; the original stays (the caller decides what
    /// happens to it, for example moving it to the Trash).
    CopyVerified,
}

/// How much `transfer_item` will report through `progress` for an item of
/// `bytes` bytes: a copy that is compared afterwards is read twice.
pub fn progress_units(src: &Path, dest_dir: &Path, mode: Mode, bytes: u64) -> u64 {
    match mode {
        Mode::Copy => bytes,
        Mode::CopyVerified => bytes * 2,
        Mode::Move => {
            if same_device(src, dest_dir).unwrap_or(false) { bytes } else { bytes * 2 }
        }
    }
}

struct CopyCtx<'a> {
    control: &'a Control,
    progress: &'a (dyn Fn(u64) + Sync),
    /// Bytes of the file now being copied that were reported already.
    file_done: u64,
    /// Bytes reported for the whole item.
    reported: u64,
    /// Never report more than this.
    total: u64,
}

impl CopyCtx<'_> {
    fn report(&mut self, bytes: u64) {
        let bytes = bytes.min(self.total - self.reported);
        if bytes > 0 {
            self.reported += bytes;
            (self.progress)(bytes);
        }
    }
}

extern "C" fn copy_status(what: c_int, stage: c_int, state: libc::copyfile_state_t, _src: *const c_char, _dst: *const c_char, ctx: *mut c_void) -> c_int {
    // SAFETY: `ctx` is the CopyCtx passed to copyfile_state_set below and outlives the copy.
    let ctx = unsafe { &mut *(ctx as *mut CopyCtx) };
    if !ctx.control.carry_on() {
        return libc::COPYFILE_QUIT;
    }
    if what == libc::COPYFILE_COPY_DATA {
        if stage == libc::COPYFILE_PROGRESS {
            let mut copied: libc::off_t = 0;
            // SAFETY: COPYFILE_STATE_COPIED writes one off_t.
            unsafe { libc::copyfile_state_get(state, libc::COPYFILE_STATE_COPIED as u32, &mut copied as *mut _ as *mut c_void) };
            let copied = copied.max(0) as u64;
            if copied < ctx.file_done {
                ctx.file_done = 0; // a new file
            }
            let delta = copied - ctx.file_done;
            ctx.file_done = copied;
            ctx.report(delta);
        }
    } else if what == libc::COPYFILE_RECURSE_FILE && stage == libc::COPYFILE_START {
        ctx.file_done = 0;
    }
    libc::COPYFILE_CONTINUE
}

fn cstr(p: &Path) -> OpResult<CString> {
    CString::new(p.as_os_str().as_bytes()).map_err(|_| OpError::InvalidName(p.display().to_string()))
}

/// Copies `src` to `partial`, reporting `total` bytes in all.
fn copy_tree(src: &Path, partial: &Path, total: u64, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> OpResult<()> {
    let flags = libc::COPYFILE_METADATA | libc::COPYFILE_DATA | libc::COPYFILE_RECURSIVE | libc::COPYFILE_CLONE | libc::COPYFILE_NOFOLLOW | libc::COPYFILE_DATA_SPARSE;
    let (s, p) = (cstr(src)?, cstr(partial)?);
    let mut ctx = CopyCtx { control, progress, file_done: 0, reported: 0, total };
    // SAFETY: the state is allocated and freed here; the callback and its
    // context live for the whole call.
    let rc = unsafe {
        let state = libc::copyfile_state_alloc();
        let callback: libc::copyfile_callback_t = Some(copy_status);
        libc::copyfile_state_set(state, libc::COPYFILE_STATE_STATUS_CB as u32, std::mem::transmute::<libc::copyfile_callback_t, *const c_void>(callback));
        libc::copyfile_state_set(state, libc::COPYFILE_STATE_STATUS_CTX as u32, &mut ctx as *mut CopyCtx as *const c_void);
        let rc = libc::copyfile(s.as_ptr(), p.as_ptr(), state, flags);
        let err = io::Error::last_os_error();
        libc::copyfile_state_free(state);
        if rc == 0 { Ok(()) } else { Err(err) }
    };
    match rc {
        Ok(()) => {
            // Clones and empty files report nothing on the way: settle up.
            let rest = ctx.total - ctx.reported;
            ctx.report(rest);
            Ok(())
        }
        Err(e) => {
            let _ = remove_any(partial);
            if control.is_cancelled() { Err(OpError::Cancelled) } else { Err(OpError::Io(src.to_path_buf(), e)) }
        }
    }
}

/// Reads both files to the end and says whether every byte is the same.
/// The copy is pushed to the drive first and read without the cache where
/// the system allows, so what is compared is what the drive holds.
fn same_bytes(a: &Path, b: &Path, control: &Control, progress: &mut dyn FnMut(u64)) -> OpResult<bool> {
    let io_a = |e| OpError::Io(a.to_path_buf(), e);
    let io_b = |e| OpError::Io(b.to_path_buf(), e);
    let mut fa = fs::File::open(a).map_err(io_a)?;
    let mut fb = fs::File::open(b).map_err(io_b)?;
    // SAFETY: plain fcntl/fsync calls on open descriptors.
    unsafe {
        libc::fsync(fb.as_raw_fd());
        libc::fcntl(fb.as_raw_fd(), libc::F_NOCACHE, 1);
    }
    const CHUNK: usize = 1 << 20;
    let mut ba = vec![0u8; CHUNK];
    let mut bb = vec![0u8; CHUNK];
    loop {
        if !control.carry_on() {
            return Err(OpError::Cancelled);
        }
        let n = read_full(&mut fa, &mut ba).map_err(io_a)?;
        let m = read_full(&mut fb, &mut bb).map_err(io_b)?;
        if n != m || ba[..n] != bb[..m] {
            return Ok(false);
        }
        if n == 0 {
            return Ok(true);
        }
        progress(n as u64);
    }
}

fn read_full(f: &mut fs::File, buf: &mut [u8]) -> io::Result<usize> {
    let mut filled = 0;
    while filled < buf.len() {
        match f.read(&mut buf[filled..]) {
            Ok(0) => break,
            Ok(n) => filled += n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(filled)
}

/// Compares a copy with its original: the same names at every level, the
/// same link targets, and the same bytes in every file.
fn same_content(a: &Path, b: &Path, control: &Control, progress: &mut dyn FnMut(u64)) -> OpResult<bool> {
    let (Ok(ma), Ok(mb)) = (fs::symlink_metadata(a), fs::symlink_metadata(b)) else { return Ok(false) };
    let (ta, tb) = (ma.file_type(), mb.file_type());
    if ta.is_dir() != tb.is_dir() || ta.is_symlink() != tb.is_symlink() {
        return Ok(false);
    }
    if ta.is_symlink() {
        return Ok(fs::read_link(a).ok() == fs::read_link(b).ok());
    }
    if !ta.is_dir() {
        if !ta.is_file() {
            return Ok(true); // sockets, pipes: nothing to compare
        }
        return Ok(ma.len() == mb.len() && same_bytes(a, b, control, progress)?);
    }
    let names = |p: &Path| -> Option<Vec<std::ffi::OsString>> {
        let mut v: Vec<_> = fs::read_dir(p).ok()?.filter_map(|e| e.ok().map(|e| e.file_name())).collect();
        v.sort();
        Some(v)
    };
    let (Some(na), Some(nb)) = (names(a), names(b)) else { return Ok(false) };
    if na != nb {
        return Ok(false);
    }
    for n in &na {
        if !same_content(&a.join(n), &b.join(n), control, progress)? {
            return Ok(false);
        }
    }
    Ok(true)
}

/// Copies or moves `src` into `dest_dir` as `name`; never overwrites.
/// `progress` is called with bytes as they are done (see `progress_units`
/// for what they add up to). Returns the new path.
pub fn transfer_item(src: &Path, dest_dir: &Path, name: &str, mode: Mode, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> OpResult<PathBuf> {
    validate_name(name)?;
    check_not_into_itself(src, dest_dir)?;
    let target = dest_dir.join(name);
    if fs::symlink_metadata(&target).is_ok() {
        return Err(OpError::Exists(target));
    }
    if !control.carry_on() {
        return Err(OpError::Cancelled);
    }
    let bytes = measure(&[src.to_path_buf()]).bytes;
    if mode == Mode::Move && same_device(src, dest_dir)? {
        rename_excl(src, &target)?;
        progress(bytes);
        return Ok(target);
    }
    let partial = dest_dir.join(partial_name(name));
    let _ = remove_any(&partial); // left over from a crash
    copy_tree(src, &partial, bytes, control, progress)?;
    if mode != Mode::Copy {
        let mut verified = 0u64;
        let mut report = |n: u64| {
            let n = n.min(bytes - verified);
            verified += n;
            progress(n);
        };
        let same = same_content(src, &partial, control, &mut report);
        match same {
            Ok(true) => progress(bytes - verified),
            Ok(false) => {
                let _ = remove_any(&partial);
                return Err(OpError::Io(src.to_path_buf(), io::Error::other("the copy did not match the original, so the original was kept")));
            }
            Err(e) => {
                let _ = remove_any(&partial);
                return Err(e);
            }
        }
    }
    if let Err(e) = rename_excl(&partial, &target) {
        let _ = remove_any(&partial);
        return Err(e);
    }
    if mode == Mode::Move {
        remove_any(src).map_err(|e| OpError::Io(src.to_path_buf(), e))?;
    }
    Ok(target)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::AtomicU64;

    fn tmp(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("ff-transfer-{tag}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    fn tree(d: &Path) -> PathBuf {
        let src = d.join("src");
        fs::create_dir_all(src.join("inner")).unwrap();
        fs::write(src.join("a.bin"), vec![7u8; 3_000_000]).unwrap();
        fs::write(src.join("inner/b.txt"), b"hello").unwrap();
        fs::write(src.join("empty"), b"").unwrap();
        std::os::unix::fs::symlink("/etc", src.join("link")).unwrap();
        src
    }

    #[test]
    fn copy_reports_every_byte_and_keeps_the_original() {
        let d = tmp("copy");
        let src = tree(&d);
        fs::create_dir(d.join("out")).unwrap();
        let done = AtomicU64::new(0);
        let total = measure(&[src.clone()]);
        assert_eq!(total, Measure { bytes: 3_000_005, items: 6 });
        let to = transfer_item(&src, &d.join("out"), "src", Mode::Copy, &Control::new(), &|n| {
            done.fetch_add(n, Ordering::Relaxed);
        })
        .unwrap();
        assert_eq!(done.load(Ordering::Relaxed), total.bytes);
        assert_eq!(fs::read(to.join("inner/b.txt")).unwrap(), b"hello");
        assert!(fs::symlink_metadata(to.join("link")).unwrap().file_type().is_symlink());
        assert!(src.join("a.bin").exists());
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn verified_copy_reads_twice_and_matches() {
        let d = tmp("verify");
        let src = tree(&d);
        fs::create_dir(d.join("out")).unwrap();
        let done = AtomicU64::new(0);
        transfer_item(&src, &d.join("out"), "copy", Mode::CopyVerified, &Control::new(), &|n| {
            done.fetch_add(n, Ordering::Relaxed);
        })
        .unwrap();
        assert_eq!(done.load(Ordering::Relaxed), 2 * 3_000_005);
        assert_eq!(progress_units(&src, &d.join("out"), Mode::CopyVerified, 3_000_005), 2 * 3_000_005);
        assert!(src.exists() && d.join("out/copy/a.bin").exists());
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn a_copy_that_differs_is_caught() {
        let d = tmp("differs");
        fs::write(d.join("a"), vec![1u8; 2_000_000]).unwrap();
        let mut other = vec![1u8; 2_000_000];
        other[1_500_000] = 2;
        fs::write(d.join("b"), other).unwrap();
        assert!(!same_content(&d.join("a"), &d.join("b"), &Control::new(), &mut |_| {}).unwrap());
        fs::write(d.join("c"), vec![1u8; 2_000_000]).unwrap();
        assert!(same_content(&d.join("a"), &d.join("c"), &Control::new(), &mut |_| {}).unwrap());
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn cancelling_leaves_the_original_and_no_leftovers() {
        let d = tmp("cancel");
        let src = tree(&d);
        fs::create_dir(d.join("out")).unwrap();
        let control = Control::new();
        // Cancel as soon as the first bytes are reported.
        let r = transfer_item(&src, &d.join("out"), "src", Mode::CopyVerified, &control, &|_| control.cancel());
        assert!(matches!(r, Err(OpError::Cancelled)), "{r:?}");
        assert!(src.join("a.bin").exists() && src.join("inner/b.txt").exists());
        assert_eq!(fs::read_dir(d.join("out")).unwrap().count(), 0, "nothing is left in the destination");
        // Cancelled before it starts: nothing happens at all.
        let r = transfer_item(&src, &d.join("out"), "src", Mode::Move, &control, &|_| {});
        assert!(matches!(r, Err(OpError::Cancelled)));
        assert!(src.exists());
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn move_on_one_volume_is_a_rename() {
        let d = tmp("move");
        let src = tree(&d);
        fs::create_dir(d.join("out")).unwrap();
        let done = AtomicU64::new(0);
        transfer_item(&src, &d.join("out"), "moved", Mode::Move, &Control::new(), &|n| {
            done.fetch_add(n, Ordering::Relaxed);
        })
        .unwrap();
        assert!(!src.exists() && d.join("out/moved/a.bin").exists());
        assert_eq!(done.load(Ordering::Relaxed), 3_000_005);
        // Never over an existing name.
        fs::write(d.join("x"), b"1").unwrap();
        fs::write(d.join("out/x"), b"2").unwrap();
        assert!(matches!(transfer_item(&d.join("x"), &d.join("out"), "x", Mode::Move, &Control::new(), &|_| {}), Err(OpError::Exists(_))));
        fs::remove_dir_all(d).unwrap();
    }
}
