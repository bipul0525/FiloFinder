use super::*;
use crate::ops::OpError;
use crate::transfer::Control;
use std::collections::HashSet;
use std::process::Command;

fn tmp(tag: &str) -> PathBuf {
    let d = fs::canonicalize(std::env::temp_dir()).unwrap().join(format!("ff-archive-{tag}-{}", std::process::id()));
    let _ = fs::remove_dir_all(&d);
    fs::create_dir_all(&d).unwrap();
    d
}

/// A folder with everything that is easy to get wrong, packed by the system's own tools.
fn tree(d: &Path) -> PathBuf {
    let s = d.join("src/Trip");
    fs::create_dir_all(s.join("Fotos/übung")).unwrap();
    fs::create_dir_all(s.join("empty")).unwrap();
    fs::write(s.join("Fotos/übung/日本 é.txt"), b"hello").unwrap();
    fs::write(s.join("Fotos/big.bin"), (0..3_000_000u32).map(|i| (i * 7 % 251) as u8).collect::<Vec<_>>()).unwrap();
    fs::write(s.join("Fotos/none"), b"").unwrap();
    fs::write(s.join("run.sh"), b"#!/bin/sh\n").unwrap();
    std::os::unix::fs::symlink("Fotos/big.bin", s.join("link")).unwrap();
    let old = std::time::UNIX_EPOCH + std::time::Duration::from_secs(1_600_000_000);
    File::options().write(true).open(s.join("run.sh")).unwrap().set_modified(old).unwrap();
    fs::set_permissions(s.join("run.sh"), std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
    s
}

fn tar(d: &Path, out: &str, args: &[&str]) -> PathBuf {
    let out = d.join(out);
    let ok = Command::new("/usr/bin/bsdtar").args(args).arg("-cf").arg(&out).arg("-C").arg(d.join("src")).arg("Trip").status().unwrap();
    assert!(ok.success());
    out
}

fn names(l: &Listing) -> Vec<String> {
    (0..l.len()).map(|i| l.row(i).unwrap().name.to_string()).collect()
}

#[test]
fn every_kind_can_be_walked_and_unpacked_the_same() {
    let d = tmp("kinds");
    let src = tree(&d);
    let mac = d.join("mac.zip");
    assert!(Command::new("/usr/bin/ditto").args(["-c", "-k", "--keepParent"]).arg(&src).arg(&mac).status().unwrap().success());
    let all = [
        mac,
        tar(&d, "a.7z", &["--format", "7zip"]),
        tar(&d, "a.tar", &[]),
        tar(&d, "a.tar.gz", &["-z"]),
        tar(&d, "a.tar.xz", &["-J"]),
        tar(&d, "a.tar.bz2", &["-j"]),
        tar(&d, "a.zip", &["--format", "zip"]),
    ];
    for a in all {
        let p = a.to_str().unwrap();
        let l = crate::list_dir(p, false, crate::Backend::Bulk).unwrap();
        assert_eq!(names(&l), ["Trip"], "{p}");
        assert_eq!(l.parent.as_deref(), d.to_str());
        let top = l.row(0).unwrap();
        assert!(top.size_known && top.size >= 3_000_015, "{p}: folders know their size, {}", top.size);
        let trip = crate::list_dir(&format!("{p}/Trip"), false, crate::Backend::Bulk).unwrap();
        assert_eq!(names(&trip), ["empty", "Fotos", "link", "run.sh"], "{p}");
        assert_eq!(trip.path, format!("{p}/Trip"));
        assert_eq!(trip.parent.as_deref(), Some(p));
        assert_eq!(trip.row(2).unwrap().kind, Kind::Symlink);
        assert_eq!(trip.row(3).unwrap().modified_ms, 1_600_000_000_000, "{p}: the date is right, whatever the time zone");
        assert_eq!(crate::list_subfolders(&format!("{p}/Trip"), false).unwrap(), ["empty", "Fotos"]);
        assert!(crate::list_dir(&format!("{p}/Trip/run.sh"), false, crate::Backend::Bulk).is_err());
        assert!(crate::list_dir(&format!("{p}/Trip/nope"), false, crate::Backend::Bulk).is_err());

        // All of it.
        let out = d.join("out");
        fs::create_dir(&out).unwrap();
        let r = extract_all(&a, &out, None, &Control::new(), &|_| {}).unwrap();
        assert!(r.failed.is_empty() && r.skipped_unsafe == 0, "{p}: {r:?}");
        assert_eq!(r.outputs, [out.join("Trip")]);
        let same = Command::new("/usr/bin/diff").arg("-r").arg(&src).arg(out.join("Trip")).status().unwrap();
        assert!(same.success(), "{p}: unpacked is what was packed");
        assert_eq!(fs::read_link(out.join("Trip/link")).unwrap(), Path::new("Fotos/big.bin"));
        assert_eq!(fs::metadata(out.join("Trip/run.sh")).unwrap().modified().unwrap().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs(), 1_600_000_000);
        assert_eq!(std::os::unix::fs::PermissionsExt::mode(&fs::metadata(out.join("Trip/run.sh")).unwrap().permissions()) & 0o777, 0o755);
        fs::remove_dir_all(&out).unwrap();

        // Some of it, twice: the second time beside the first.
        fs::create_dir(&out).unwrap();
        let pick = [format!("{p}/Trip/Fotos/übung"), format!("{p}/Trip/run.sh")];
        assert_eq!(size_of(&pick), 15);
        extract(&pick, &out, None, &Control::new(), &|_| {}).unwrap();
        let r = extract(&pick, &out, None, &Control::new(), &|_| {}).unwrap();
        assert_eq!(r.outputs, [out.join("übung 2"), out.join("run 2.sh")]);
        assert_eq!(fs::read(out.join("übung/日本 é.txt")).unwrap(), b"hello");
        assert_eq!(fs::read_dir(&out).unwrap().count(), 4, "nothing else is left behind");

        // One file, to look at.
        let one = open_copy(&format!("{p}/Trip/run.sh"), &out.join("cache"), None, &Control::new()).unwrap();
        assert_eq!(one.file_name().unwrap(), "run.sh");
        assert!(fs::metadata(&one).unwrap().permissions().readonly());
        assert_eq!(open_copy(&format!("{p}/Trip/run.sh"), &out.join("cache"), None, &Control::new()).unwrap(), one);
        fs::remove_dir_all(&out).unwrap();
    }
    fs::remove_dir_all(d).unwrap();
}

#[test]
fn only_real_archives_are_entered() {
    let d = tmp("locate");
    fs::create_dir_all(d.join("folder.zip/sub")).unwrap();
    fs::write(d.join("file.zip"), b"x").unwrap();
    let p = |s: &str| format!("{}/{s}", d.display());
    assert_eq!(locate(&p("folder.zip/sub")), None, "a folder named like an archive is a folder");
    assert_eq!(locate(&p("missing.zip/sub")), None);
    assert_eq!(locate(&p("plain/sub.txt")), None);
    assert_eq!(locate(&p("file.zip")), Some((p("file.zip").as_str(), "")));
    assert_eq!(locate(&p("file.zip/a/b")), Some((p("file.zip").as_str(), "a/b")));
    assert!(crate::list_dir(&p("file.zip"), false, crate::Backend::Bulk).is_err(), "a file that only has the name is refused");
    assert!(opens_as_folder("A.TAR.GZ") && !opens_as_folder("notes.gz") && !opens_as_folder("x.docx") && can_look_inside("x.docx"));
    assert_eq!((stem("a.b.tar.gz"), stem("photos.zip")), ("a.b", "photos"));
    fs::remove_dir_all(d).unwrap();
}

fn zip_with(path: &Path, entries: &[(&str, &[u8])]) {
    let mut w = zip::ZipWriter::new(File::create(path).unwrap());
    for (name, data) in entries {
        w.start_file(*name, zip::write::SimpleFileOptions::default()).unwrap();
        io::Write::write_all(&mut w, data).unwrap();
    }
    w.finish().unwrap();
}

#[test]
fn hostile_archives_write_nothing_outside() {
    let d = tmp("hostile");
    let out = d.join("in/out");
    fs::create_dir_all(&out).unwrap();
    let z = d.join("evil.zip");
    zip_with(&z, &[("../../escaped.txt", b"x"), ("/abs.txt", b"rooted"), ("ok/./a.txt", b"fine"), ("link/through.txt", b"y")]);
    let r = extract_all(&z, &out, None, &Control::new(), &|_| {}).unwrap();
    assert_eq!(r.skipped_unsafe, 1);
    assert!(!d.join("escaped.txt").exists() && !d.join("in/escaped.txt").exists() && !Path::new("/abs.txt").exists());
    assert_eq!(fs::read(out.join("evil/abs.txt")).unwrap(), b"rooted", "an absolute path is put inside");
    assert_eq!(fs::read(out.join("evil/ok/a.txt")).unwrap(), b"fine");

    // A link that leads out is refused, and a file below it cannot get out either.
    let s = d.join("src/Trip");
    fs::create_dir_all(&s).unwrap();
    std::os::unix::fs::symlink("../../..", s.join("up")).unwrap();
    std::os::unix::fs::symlink("/etc", s.join("etc")).unwrap();
    for a in [tar(&d, "l.tar", &[]), tar(&d, "l.zip", &["--format", "zip"])] {
        let r = extract_all(&a, &out, None, &Control::new(), &|_| {}).unwrap();
        assert_eq!(r.skipped_unsafe, 2, "{}", a.display());
        assert_eq!(fs::read_dir(&r.outputs[0]).unwrap().count(), 0);
    }

    // An entry that says it is smaller than it is.
    let bomb = d.join("bomb.zip");
    zip_with(&bomb, &[("a.bin", &vec![0u8; 2_000_000])]);
    let mut b = fs::read(&bomb).unwrap();
    let at = memchr::memmem::find(&b, b"PK\x01\x02").unwrap();
    b[at + 24..at + 28].copy_from_slice(&1000u32.to_le_bytes());
    fs::write(&bomb, &b).unwrap();
    let r = extract_all(&bomb, &out, None, &Control::new(), &|_| {}).unwrap();
    assert!(r.failed.len() == 1 && r.failed[0].contains("larger than it declares"), "{r:?}");

    // Damaged data is said to be damaged.
    let hurt = d.join("hurt.zip");
    zip_with(&hurt, &[("a.txt", b"some text that is stored here, some text that is stored here")]);
    let mut b = fs::read(&hurt).unwrap();
    let at = memchr::memmem::find(&b, b"PK\x01\x02").unwrap();
    b[at + 16] ^= 0xff;
    fs::write(&hurt, &b).unwrap();
    let r = extract_all(&hurt, &out, None, &Control::new(), &|_| {}).unwrap();
    assert!(r.failed.len() == 1 && r.failed[0].contains("checksum"), "{r:?}");
    fs::remove_dir_all(d).unwrap();
}

#[test]
fn a_password_is_asked_for_and_checked() {
    let d = tmp("password");
    fs::write(d.join("secret.txt"), b"the plan").unwrap();
    fs::write(d.join("é.txt"), b"accent").unwrap();
    assert!(Command::new("/usr/bin/zip").current_dir(&d).args(["-q", "-P", "open sesame", "s.zip", "secret.txt", "é.txt"]).status().unwrap().success());
    let z = d.join("s.zip");
    let out = d.join("out");
    fs::create_dir(&out).unwrap();
    let inside = format!("{}/secret.txt", z.display());
    assert_eq!(names(&crate::list_dir(z.to_str().unwrap(), false, crate::Backend::Bulk).unwrap()), ["secret.txt", "é.txt"]);
    assert!(matches!(extract_all(&z, &out, None, &Control::new(), &|_| {}), Err(OpError::NeedsPassword)));
    assert!(matches!(extract_all(&z, &out, Some("wrong"), &Control::new(), &|_| {}), Err(OpError::WrongPassword)));
    assert_eq!(fs::read_dir(&out).unwrap().count(), 0, "a wrong password leaves nothing");
    let got = open_copy(&inside, &out, Some("open sesame"), &Control::new()).unwrap();
    assert_eq!(fs::read(got).unwrap(), b"the plan");
    let r = extract_all(&z, &out, Some("open sesame"), &Control::new(), &|_| {}).unwrap();
    assert!(r.failed.is_empty() && r.files == 2, "{r:?}");
    assert!(catalog(&z).unwrap().find("e\u{301}.txt").is_some(), "the accent written apart");
    fs::remove_dir_all(d).unwrap();
}

#[test]
fn a_changed_archive_is_read_again_and_a_download_stays_one() {
    let d = tmp("changed");
    let z = d.join("a.zip");
    zip_with(&z, &[("one.txt", b"1")]);
    let list = || names(&crate::list_dir(z.to_str().unwrap(), true, crate::Backend::Bulk).unwrap());
    assert_eq!(list(), ["one.txt"]);
    zip_with(&z, &[("one.txt", b"1"), ("two.txt", b"2"), (".hidden", b"")]);
    assert_eq!(list(), [".hidden", "one.txt", "two.txt"]);
    let mark = "0083;5f5e1000;Safari;";
    assert!(Command::new("/usr/bin/xattr").args(["-w", "com.apple.quarantine", mark]).arg(&z).status().unwrap().success());
    let r = extract_all(&z, &d, None, &Control::new(), &|_| {}).unwrap();
    let out = Command::new("/usr/bin/xattr").args(["-p", "com.apple.quarantine"]).arg(r.outputs[0].join("one.txt")).output().unwrap();
    assert!(String::from_utf8_lossy(&out.stdout).starts_with("0083;"), "{out:?}");
    fs::remove_dir_all(d).unwrap();
}

#[test]
fn stopping_leaves_nothing_behind() {
    let d = tmp("stop");
    tree(&d);
    let out = d.join("out");
    fs::create_dir(&out).unwrap();
    for a in [tar(&d, "a.tar.gz", &["-z"]), tar(&d, "a.zip", &["--format", "zip"])] {
        let control = Control::new();
        assert!(matches!(extract_all(&a, &out, None, &control, &|_| control.cancel()), Err(OpError::Cancelled)));
        assert_eq!(fs::read_dir(&out).unwrap().count(), 0);
    }
    fs::remove_dir_all(d).unwrap();
}

#[test]
fn old_dos_names_and_doubles() {
    let d = tmp("dos");
    let z = d.join("a.zip");
    zip_with(&z, &[("caf?.txt", b"1"), ("dir\\inner.txt", b"2"), ("same.txt", b"old"), ("samE.txt", b"new")]);
    let mut b = fs::read(&z).unwrap();
    // Make it look like it came from DOS: é in the old alphabet, and one name twice.
    for i in memchr::memmem::find_iter(&b.clone(), b"caf?") { b[i + 3] = 0x82; }
    for i in memchr::memmem::find_iter(&b.clone(), b"samE") { b[i + 3] = b'e'; }
    for i in memchr::memmem::find_iter(&b.clone(), b"PK\x01\x02") { b[i + 5] = 0; b[i + 38..i + 42].fill(0); }
    fs::write(&z, &b).unwrap();
    let c = catalog(&z).unwrap();
    let all: HashSet<&str> = c.children(0).map(|k| c.name(k)).collect();
    assert_eq!(all, HashSet::from(["café.txt", "dir", "same.txt"]));
    let r = extract_all(&z, &d, None, &Control::new(), &|_| {}).unwrap();
    assert!(r.failed.is_empty(), "{r:?}");
    assert_eq!(fs::read(r.outputs[0].join("same.txt")).unwrap(), b"new");
    assert_eq!(fs::read(r.outputs[0].join("dir/inner.txt")).unwrap(), b"2");
    fs::remove_dir_all(d).unwrap();
}
