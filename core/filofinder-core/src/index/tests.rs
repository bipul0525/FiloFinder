use std::fs;
use std::path::PathBuf;
use std::sync::atomic::AtomicBool;

use super::build::ScanCtx;
use super::format::*;
use super::*;

fn tmp(tag: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("ff-index-{tag}-{}", std::process::id()));
    let _ = fs::remove_dir_all(&d);
    fs::create_dir_all(&d).unwrap();
    fs::canonicalize(d).unwrap()
}

/// A small tree with the shapes that matter: nesting, a hidden folder, a
/// package, a clone and a hard link.
fn tree(tag: &str) -> (PathBuf, PathBuf) {
    let d = tmp(tag);
    let root = d.join("vol");
    fs::create_dir_all(root.join("Documents/Reports")).unwrap();
    fs::create_dir_all(root.join("Projects/filofinder/src")).unwrap();
    fs::create_dir_all(root.join("Projects/filofinder/node_modules/left-pad")).unwrap();
    fs::create_dir_all(root.join(".hidden/inner")).unwrap();
    fs::create_dir_all(root.join("Tool.app/Contents")).unwrap();
    fs::write(root.join("Documents/Reports/Annual Report 2026.pdf"), vec![1u8; 20_000]).unwrap();
    fs::write(root.join("Documents/report-draft.txt"), b"draft").unwrap();
    fs::write(root.join("Documents/notes.md"), b"notes").unwrap();
    fs::write(root.join("Projects/filofinder/src/main.rs"), b"fn main() {}").unwrap();
    fs::write(root.join("Projects/filofinder/node_modules/left-pad/report.js"), b"x").unwrap();
    fs::write(root.join(".hidden/inner/report-secret.txt"), b"s").unwrap();
    fs::write(root.join("Tool.app/Contents/report.plist"), b"p").unwrap();
    fs::write(root.join("big.bin"), vec![7u8; 300_000]).unwrap();
    (d, root)
}

fn build(root: &PathBuf, out: &PathBuf) -> BuildStats {
    let opts = BuildOptions { root: root.to_string_lossy().into_owned(), exclude: vec![], also_devices_of: vec![], event_id: 42, fs_uuid: [9; 16] };
    build_volume(&opts, out, &AtomicBool::new(false), &|_| {}).unwrap()
}

fn names(r: &Results) -> Vec<String> {
    r.rows.iter().map(|r| r.name.clone()).collect()
}

fn query(text: &str) -> Query {
    Query { text: text.into(), limit: 100, ..Default::default() }
}

#[test]
fn build_open_and_lookup() {
    let (d, root) = tree("build");
    let file = d.join("v.ffidx");
    let stats = build(&root, &file);
    assert_eq!(stats.entries, 20); // root + 8 files + 11 folders
    let vol = Volume::open("v", &file).unwrap();
    assert_eq!(vol.root(), root.to_str().unwrap());
    assert_eq!(vol.event_id(), 42);
    assert_eq!(vol.base.header.fs_uuid, [9; 16]);

    // Children are sorted by name and found by binary search.
    let docs = vol.resolve_dir(&format!("{}/Documents", root.display())).unwrap();
    let DirRef::Base(d_idx) = docs else { panic!() };
    let kids: Vec<&str> = vol.base.children(d_idx).map(|i| vol.base.name(&vol.base.entries()[i as usize])).collect();
    assert_eq!(kids, ["Reports", "notes.md", "report-draft.txt"]);
    assert!(vol.resolve_dir(&format!("{}/Documents/Nope", root.display())).is_none());

    // Folder totals add up from the leaves.
    assert_eq!(vol.totals(docs), Totals { size: 20_000 + 5 + 5, disk: vol.totals(docs).disk, files: 3 });
    let all = vol.totals(DirRef::Base(0));
    assert_eq!(all.files, 8);
    assert_eq!(all.size, 20_000 + 5 + 5 + 12 + 1 + 1 + 1 + 300_000);
    assert!(all.disk >= 300_000 && all.disk < 400_000, "disk {}", all.disk);
    fs::remove_dir_all(d).unwrap();
}

#[test]
fn clones_and_hard_links_count_once() {
    let (d, root) = tree("clone");
    // A clone and a hard link of the big file: three names, one copy of the data.
    let big = root.join("big.bin");
    let status = std::process::Command::new("cp").arg("-c").arg(&big).arg(root.join("clone.bin")).status().unwrap();
    assert!(status.success());
    fs::hard_link(&big, root.join("hard.bin")).unwrap();
    let file = d.join("v.ffidx");
    build(&root, &file);
    let vol = Volume::open("v", &file).unwrap();
    let all = vol.totals(DirRef::Base(0));
    assert_eq!(all.size, 20_025 + 3 * 300_000, "logical size counts every name");
    assert!(all.disk < 20_025 + 2 * 300_000, "space on disk counts the shared data once, got {}", all.disk);
    fs::remove_dir_all(d).unwrap();
}

#[test]
fn old_and_big_offers_whole_old_folders_and_skips_projects() {
    use super::suggest::old_and_big;
    let (d, root) = tree("suggest");
    let old = filetime(2020);
    // An old folder of two files, an old big file beside a new one, and an old code project.
    fs::create_dir_all(root.join("Archive me/inner")).unwrap();
    fs::write(root.join("Archive me/a.bin"), vec![0u8; 40_000]).unwrap();
    fs::write(root.join("Archive me/inner/b.bin"), vec![0u8; 40_000]).unwrap();
    fs::write(root.join("Archive me/.DS_Store"), b"new").unwrap();
    fs::create_dir_all(root.join("Mixed")).unwrap();
    fs::write(root.join("Mixed/old-big.mov"), vec![0u8; 90_000]).unwrap();
    fs::write(root.join("Mixed/old-small.txt"), b"x").unwrap();
    fs::write(root.join("Mixed/new.txt"), b"today").unwrap();
    fs::create_dir_all(root.join("Code/src")).unwrap();
    fs::write(root.join("Code/Cargo.toml"), b"[package]").unwrap();
    fs::write(root.join("Code/src/big.bin"), vec![0u8; 90_000]).unwrap();
    for p in ["Archive me/a.bin", "Archive me/inner/b.bin", "Mixed/old-big.mov", "Mixed/old-small.txt", "Code/Cargo.toml", "Code/src/big.bin"] {
        set_mtime(&root.join(p), old);
    }
    let file = d.join("v.ffidx");
    build(&root, &file);
    let vol = Volume::open("v", &file).unwrap();
    let before = filetime(2024);
    let found = old_and_big(&vol, &[root.display().to_string()], 50_000, before, 50);
    let names: Vec<(&str, bool)> = found.iter().map(|c| (c.path.rsplit('/').next().unwrap(), c.is_dir)).collect();
    assert_eq!(names, [("old-big.mov", false), ("Archive me", true)], "{found:?}");
    assert_eq!(found[1].files, 3);
    fs::remove_dir_all(d).unwrap();
}

/// Unix seconds of 1 January of `year`.
fn filetime(year: i64) -> u32 {
    ((year - 1970) * 31_557_600) as u32
}

fn set_mtime(path: &std::path::Path, secs: u32) {
    use std::os::unix::ffi::OsStrExt;
    let c = std::ffi::CString::new(path.as_os_str().as_bytes()).unwrap();
    let t = libc::timeval { tv_sec: secs as libc::time_t, tv_usec: 0 };
    // SAFETY: a valid path and two timevals (access, modification).
    assert_eq!(unsafe { libc::utimes(c.as_ptr(), [t, t].as_ptr()) }, 0);
}

#[test]
fn search_ranks_and_filters() {
    let (d, root) = tree("search");
    let file = d.join("v.ffidx");
    build(&root, &file);
    let vols = vec![Volume::open("v", &file).unwrap()];

    // Everything called "report", best first: a word start in a normal
    // folder beats the same word inside node_modules, a hidden folder or an app.
    let r = search(&vols, &query("report"));
    assert_eq!(r.total, 6);
    let n = names(&r);
    assert_eq!(&n[..3], ["Reports", "report-draft.txt", "Annual Report 2026.pdf"]);
    assert!(n[3..].contains(&"report.js".to_string()) && n[3..].contains(&"report-secret.txt".to_string()));
    assert_eq!(r.rows[0].parent, format!("{}/Documents", root.display()));
    assert!(r.rows[0].flags & F_DIR != 0 && r.rows[0].size == 20_000);

    // Case does not matter; several words: the last in the name, others anywhere above.
    assert_eq!(names(&search(&vols, &query("ANNUAL"))), ["Annual Report 2026.pdf"]);
    assert_eq!(names(&search(&vols, &query("filofinder main"))), ["main.rs"]);
    assert_eq!(names(&search(&vols, &query("documents report 2026"))), ["Annual Report 2026.pdf"]);
    assert!(search(&vols, &query("nothing-like-this")).rows.is_empty());

    // Filters.
    let mut q = query("report");
    q.folders_only = true;
    assert_eq!(names(&search(&vols, &q)), ["Reports"]);
    let mut q = query("report");
    q.exts = vec!["pdf".into()];
    assert_eq!(names(&search(&vols, &q)), ["Annual Report 2026.pdf"]);
    let mut q = query("report");
    q.skip_buried = true;
    assert_eq!(search(&vols, &q).total, 4);
    let mut q = query("report");
    q.under = format!("{}/Projects", root.display());
    assert_eq!(names(&search(&vols, &q)), ["report.js"]);
    let mut q = query("");
    q.min_size = 100_000;
    assert_eq!(names(&search(&vols, &q)), ["big.bin"]);
    let mut q = query("");
    q.classes = vec![class::CODE];
    q.skip_buried = true;
    let mut found = names(&search(&vols, &q));
    found.sort();
    assert_eq!(found, ["main.rs", "report.js"]);

    // Something opened recently comes first.
    let mut q = query("report");
    q.boost = vec![format!("{}/Documents/report-draft.txt", root.display())];
    assert_eq!(names(&search(&vols, &q))[0], "report-draft.txt");

    // Nothing contains "anlrep", but the letters appear in order somewhere.
    let r = search(&vols, &query("anlrep"));
    assert!(r.fuzzy);
    assert_eq!(names(&r), ["Annual Report 2026.pdf"]);

    // An empty query finds nothing (it is not "everything").
    assert_eq!(search(&vols, &query("")).total, 0);
    fs::remove_dir_all(d).unwrap();
}

#[test]
fn changes_on_disk_are_followed() {
    let (d, root) = tree("changes");
    let file = d.join("v.ffidx");
    build(&root, &file);
    let mut vol = Volume::open("v", &file).unwrap();
    let root_s = root.to_str().unwrap().to_string();
    let ctx = || ScanCtx::new(&root_s, vec![], &[]);
    let before = vol.totals(DirRef::Base(0));
    let docs = format!("{root_s}/Documents");

    // New file, changed file, deleted file in one folder.
    fs::write(root.join("Documents/new report.txt"), vec![0u8; 1000]).unwrap();
    fs::write(root.join("Documents/notes.md"), b"much longer notes").unwrap();
    fs::remove_file(root.join("Documents/report-draft.txt")).unwrap();
    assert_eq!(vol.reconcile(&docs, false, &ctx()), 3);
    let find = |vol: Volume, text: &str| -> (Volume, Vec<String>) {
        let vols = vec![vol];
        let mut n = names(&search(&vols, &query(text)));
        n.sort();
        (vols.into_iter().next().unwrap(), n)
    };
    let (v, n) = find(vol, "report");
    vol = v;
    assert!(n.contains(&"new report.txt".to_string()) && !n.contains(&"report-draft.txt".to_string()), "{n:?}");
    let after = vol.totals(DirRef::Base(0));
    assert_eq!(after.files, before.files);
    assert_eq!(after.size as i64 - before.size as i64, 1000 + 17 - 5 - 5);
    // Nothing changed since: listing again records nothing.
    assert_eq!(vol.reconcile(&docs, false, &ctx()), 0);

    // A new folder with content; the event names the new folder itself.
    fs::create_dir_all(root.join("Projects/newproj/deep")).unwrap();
    fs::write(root.join("Projects/newproj/deep/report-final.txt"), b"abc").unwrap();
    vol.reconcile(&format!("{root_s}/Projects/newproj/deep"), false, &ctx());
    let (v, n) = find(vol, "report-final");
    vol = v;
    assert_eq!(n, ["report-final.txt"]);
    let vols = vec![vol];
    assert_eq!(search(&vols, &query("report-final")).rows[0].parent, format!("{root_s}/Projects/newproj/deep"));
    vol = vols.into_iter().next().unwrap();
    assert_eq!(vol.totals(vol.resolve_dir(&format!("{root_s}/Projects/newproj")).unwrap()), Totals { size: 3, disk: 4096, files: 1 });

    // A change inside the new (overlay) folder.
    fs::write(root.join("Projects/newproj/deep/second.txt"), b"12345").unwrap();
    assert_eq!(vol.reconcile(&format!("{root_s}/Projects/newproj/deep"), false, &ctx()), 1);
    assert_eq!(vol.totals(vol.resolve_dir(&format!("{root_s}/Projects/newproj")).unwrap()).files, 2);

    // A whole folder removed; the event names the folder that is gone.
    fs::remove_dir_all(root.join("Projects/filofinder")).unwrap();
    vol.reconcile(&format!("{root_s}/Projects/filofinder/src"), false, &ctx());
    let (v, n) = find(vol, "main");
    vol = v;
    assert!(n.is_empty(), "{n:?}");
    assert!(vol.resolve_dir(&format!("{root_s}/Projects/filofinder")).is_none());

    // Totals still equal a fresh build of the same tree, and so does
    // everything else after the changes are merged into a new file.
    let fresh_file = d.join("fresh.ffidx");
    build(&root, &fresh_file);
    let fresh = Volume::open("f", &fresh_file).unwrap();
    assert_eq!(vol.totals(DirRef::Base(0)), fresh.totals(DirRef::Base(0)));
    assert!(vol.over.weight > 0);
    vol.compact(77).unwrap();
    assert_eq!(vol.over.weight, 0);
    assert_eq!(vol.event_id(), 77);
    assert_eq!(vol.base.entries().len(), fresh.base.entries().len());
    assert_eq!(vol.base.names(), fresh.base.names());
    assert_eq!(vol.totals(DirRef::Base(0)), fresh.totals(DirRef::Base(0)));
    let (_, n) = find(vol, "report");
    assert_eq!(n.len(), 6, "{n:?}"); // Reports, Annual…, new report, report-final, report-secret, report.plist
    fs::remove_dir_all(d).unwrap();
}

#[test]
fn recursive_rescan_and_store() {
    let (d, root) = tree("store");
    let mut store = Store::new(d.join("idx"));
    build(&root, &store.file_for("vol-1"));
    store.attach("vol-1").unwrap();
    let root_s = root.to_str().unwrap().to_string();
    // Several changes at different depths, reported as one "rescan below".
    fs::write(root.join("Documents/Reports/q3.pdf"), b"q3").unwrap();
    fs::write(root.join("Projects/filofinder/src/lib.rs"), b"lib").unwrap();
    let ctx = ScanCtx::new(&root_s, vec![], &[]);
    assert_eq!(store.volume_mut("vol-1").unwrap().reconcile(&root_s, true, &ctx), 2);
    assert_eq!(store.folder_totals(&format!("{root_s}/Documents/Reports")).unwrap().files, 2);
    assert!(store.volume_for_path(&format!("{root_s}/x")).is_some());
    assert!(store.volume_for_path("/somewhere/else").is_none());

    // An unplugged drive keeps its index and says so in results.
    store.volume_mut("vol-1").unwrap().online = false;
    let r = search(&store.volumes, &query("q3"));
    assert_eq!((r.rows.len(), r.rows[0].online), (1, false));
    assert!(store.volume_for_path(&root_s).is_none());
    // Mounted somewhere else next time: paths follow.
    let v = store.volume_mut("vol-1").unwrap();
    v.online = true;
    v.root_override = Some("/Volumes/Elsewhere".into());
    assert_eq!(search(&store.volumes, &query("q3")).rows[0].parent, "/Volumes/Elsewhere/Documents/Reports");
    store.forget("vol-1");
    assert!(store.volumes.is_empty() && !store.file_for("vol-1").exists());
    fs::remove_dir_all(d).unwrap();
}
