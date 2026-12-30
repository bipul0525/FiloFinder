//! Storage that is not a disk: S3-compatible buckets (Cloudflare R2,
//! Backblaze B2, Amazon S3, Wasabi, MinIO, …), WebDAV servers
//! (Hetzner Storage Box, Koofr, Nextcloud, …) and Google Drive.
//!
//! Everything goes straight from this Mac to the service the user named,
//! with the user's own keys. All kinds answer the same few questions
//! (`Client`): what is in a folder, fetch, send, delete, rename.

mod gdrive;
mod rawhttp;
mod s3;
mod sigv4;
mod webdav;
mod xml;

use std::fs;
use std::io::{self, Read, Write};
use std::path::Path;
use std::time::Duration;

use crate::transfer::Control;

pub use gdrive::{Big, GDrive, Grant, SignIn, Space};
pub use s3::S3;
pub use webdav::WebDav;

#[derive(Debug)]
pub enum CloudError {
    /// The user stopped it.
    Cancelled,
    /// Wrong keys or password, or no permission.
    Denied(String),
    NotFound(String),
    /// Anything else, in words fit to show.
    Other(String),
}

impl std::fmt::Display for CloudError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Cancelled => f.write_str("cancelled"),
            Self::Denied(m) | Self::NotFound(m) | Self::Other(m) => f.write_str(m),
        }
    }
}

impl std::error::Error for CloudError {}

pub type CloudResult<T> = Result<T, CloudError>;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub name: String,
    pub is_folder: bool,
    pub size: u64,
    /// Unix seconds; 0 if the service did not say.
    pub modified: i64,
    /// A document that lives only on the service's website (a Google Doc).
    pub online: Option<Online>,
}

/// A document with no file behind it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Online {
    /// "Google Sheet"
    pub kind: String,
    /// Where it opens in the browser.
    pub link: String,
    /// The kind of file a download of it becomes ("xlsx"), if it can become one.
    pub saves_as: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Usage {
    pub used: u64,
    /// What the service says is left, if it says (WebDAV quota).
    pub available: Option<u64>,
    pub objects: u64,
    /// The count stopped early (a very large bucket): `used` is a lower bound.
    pub partial: bool,
}

/// One account. Paths are "/" separated, without a leading slash; for S3
/// the first part is the bucket (unless the account is tied to one).
pub trait Client: Send + Sync {
    /// What is directly inside `path` ("" is the top).
    fn list(&self, path: &str) -> CloudResult<Vec<Entry>>;
    fn download(&self, path: &str, dest: &Path, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> CloudResult<()>;
    fn upload(&self, src: &Path, path: &str, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> CloudResult<()>;
    fn delete(&self, path: &str, is_folder: bool) -> CloudResult<()>;
    fn make_folder(&self, path: &str) -> CloudResult<()>;
    fn rename(&self, from: &str, to: &str, is_folder: bool) -> CloudResult<()>;
    /// A link anyone can open for `seconds`, where the service has such links.
    fn share_link(&self, path: &str, seconds: u32) -> CloudResult<Option<String>>;
    /// How much is stored under `path`.
    fn usage(&self, path: &str) -> CloudResult<Usage>;
}

pub(crate) fn agent() -> ureq::Agent {
    agent_with(10)
}

pub(crate) fn agent_with(redirects: u32) -> ureq::Agent {
    use ureq::tls::{RootCerts, TlsConfig, TlsProvider};
    ureq::Agent::config_builder()
        // The Mac's own TLS and the certificates the Mac trusts.
        .tls_config(TlsConfig::builder().provider(TlsProvider::NativeTls).root_certs(RootCerts::PlatformVerifier).build())
        .http_status_as_error(false)
        .max_redirects(redirects)
        .timeout_connect(Some(Duration::from_secs(15)))
        .timeout_recv_response(Some(Duration::from_secs(60)))
        .user_agent("FiloFinder")
        .build()
        .new_agent()
}

pub(crate) fn net(e: ureq::Error) -> CloudError {
    CloudError::Other(match e {
        ureq::Error::HostNotFound => "The server could not be found. Check the address.".to_string(),
        ureq::Error::Timeout(_) => "The server took too long to answer.".to_string(),
        ureq::Error::ConnectionFailed => "Could not connect to the server.".to_string(),
        other => other.to_string(),
    })
}

/// Reads from a file while reporting progress; stops when cancelled.
pub(crate) struct Watched<'a, R: Read> {
    pub inner: R,
    pub control: &'a Control,
    pub progress: &'a (dyn Fn(u64) + Sync),
}

impl<R: Read> Read for Watched<'_, R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if !self.control.carry_on() {
            return Err(io::Error::new(io::ErrorKind::Interrupted, "cancelled"));
        }
        let n = self.inner.read(buf)?;
        (self.progress)(n as u64);
        Ok(n)
    }
}

/// Writes a response body to `dest` (through a partial name, so a broken
/// download never looks like the file). Never overwrites.
pub(crate) fn save_body(mut body: impl Read, dest: &Path, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> CloudResult<()> {
    let io_err = |e: io::Error| CloudError::Other(format!("{}: {e}", dest.display()));
    if fs::symlink_metadata(dest).is_ok() {
        return Err(CloudError::Other(format!("“{}” already exists", dest.file_name().unwrap_or_default().to_string_lossy())));
    }
    let name = dest.file_name().unwrap_or_default().to_string_lossy();
    let partial = dest.with_file_name(format!(".{name}.ffpartial-{}", std::process::id()));
    let mut out = fs::File::create(&partial).map_err(io_err)?;
    let mut buf = vec![0u8; 256 * 1024];
    let result = (|| -> CloudResult<()> {
        loop {
            if !control.carry_on() {
                return Err(CloudError::Cancelled);
            }
            let n = match body.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => n,
                Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                Err(e) => return Err(CloudError::Other(format!("The download stopped: {e}"))),
            };
            out.write_all(&buf[..n]).map_err(io_err)?;
            progress(n as u64);
        }
        out.sync_all().map_err(io_err)?;
        Ok(())
    })();
    drop(out);
    match result {
        Ok(()) => crate::ops::rename_excl(&partial, dest).map_err(|e| {
            let _ = fs::remove_file(&partial);
            CloudError::Other(e.to_string())
        }),
        Err(e) => {
            let _ = fs::remove_file(&partial);
            Err(e)
        }
    }
}

/// RFC 3986 percent-encoding as S3 and WebDAV want it. `keep_slash`
/// leaves "/" alone (paths).
pub(crate) fn encode(s: &str, keep_slash: bool) -> String {
    let mut out = String::with_capacity(s.len() + 8);
    for &b in s.as_bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => out.push(b as char),
            b'/' if keep_slash => out.push('/'),
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

pub(crate) fn decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() {
            let hex = |c: u8| (c as char).to_digit(16);
            if let (Some(hi), Some(lo)) = (hex(b[i + 1]), hex(b[i + 2])) {
                out.push((hi * 16 + lo) as u8);
                i += 3;
                continue;
            }
        }
        out.push(b[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Days since 1970-01-01 → (year, month, day).
pub(crate) fn civil(days: i64) -> (i64, u32, u32) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    (yoe + era * 400 + i64::from(m <= 2), m, d)
}

/// (year, month, day, h, m, s) UTC → Unix seconds.
pub(crate) fn unix(y: i64, m: u32, d: u32, h: u32, mi: u32, s: u32) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let era = y.div_euclid(400);
    let yoe = y.rem_euclid(400);
    let mp = if m > 2 { m - 3 } else { m + 9 } as i64;
    let doy = (153 * mp + 2) / 5 + d as i64 - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    (era * 146_097 + doe - 719_468) * 86_400 + h as i64 * 3600 + mi as i64 * 60 + s as i64
}

/// "2026-12-05T10:11:12.000Z" → Unix seconds.
pub(crate) fn parse_iso(s: &str) -> i64 {
    let n = |r: std::ops::Range<usize>| s.get(r).and_then(|x| x.parse::<u32>().ok());
    match (n(0..4), n(5..7), n(8..10), n(11..13), n(14..16), n(17..19)) {
        (Some(y), Some(m), Some(d), Some(h), Some(mi), Some(sec)) => unix(y as i64, m, d, h, mi, sec),
        _ => 0,
    }
}

/// "Sat, 05 Dec 2026 10:11:12 GMT" → Unix seconds.
pub(crate) fn parse_http_date(s: &str) -> i64 {
    let parts: Vec<&str> = s.split_whitespace().collect();
    if parts.len() < 5 {
        return 0;
    }
    let month = match parts[2] {
        "Jan" => 1, "Feb" => 2, "Mar" => 3, "Apr" => 4, "May" => 5, "Jun" => 6,
        "Jul" => 7, "Aug" => 8, "Sep" => 9, "Oct" => 10, "Nov" => 11, "Dec" => 12,
        _ => return 0,
    };
    let t: Vec<u32> = parts[4].split(':').filter_map(|x| x.parse().ok()).collect();
    match (parts[1].parse::<u32>(), parts[3].parse::<i64>(), t.as_slice()) {
        (Ok(d), Ok(y), [h, mi, sec]) => unix(y, month, d, *h, *mi, *sec),
        _ => 0,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dates_and_encoding() {
        assert_eq!(civil(0), (1970, 1, 1));
        assert_eq!(civil(20_427), (2025, 12, 5));
        assert_eq!(unix(2013, 5, 24, 0, 0, 0), 1_369_353_600);
        assert_eq!(parse_iso("2013-05-24T00:00:00.000Z"), 1_369_353_600);
        assert_eq!(parse_http_date("Fri, 24 May 2013 00:00:00 GMT"), 1_369_353_600);
        assert_eq!(encode("a b/ç+.txt", true), "a%20b/%C3%A7%2B.txt");
        assert_eq!(encode("a/b", false), "a%2Fb");
        assert_eq!(decode("a%20b/%C3%A7%2B.txt"), "a b/ç+.txt");
        assert_eq!(decode("100%"), "100%");
    }
}

/// Against `scripts/mock_cloud.py` (which checks every signature itself).
/// Skipped unless MOCK_S3, MOCK_DAV and MOCK_DRIVE name its addresses:
///
///   scripts/mock_cloud.py 18790 &
///   MOCK_S3=http://127.0.0.1:18790 MOCK_DAV=http://127.0.0.1:18791 MOCK_DRIVE=http://127.0.0.1:18792 cargo test -p filofinder-core mock
#[cfg(test)]
mod mock_tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    fn scratch(tag: &str) -> std::path::PathBuf {
        let d = std::env::temp_dir().join(format!("ff-cloud-{tag}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    fn names(mut entries: Vec<Entry>) -> Vec<String> {
        entries.sort_by(|a, b| a.name.cmp(&b.name));
        entries.into_iter().map(|e| if e.is_folder { format!("{}/", e.name) } else { format!("{}={}", e.name, e.size) }).collect()
    }

    /// The same walk through both kinds of account.
    fn exercise(client: &dyn Client, top: &str, links: bool) {
        let d = scratch(&format!("walk-{}", if links { "s3" } else if top.is_empty() { "dav" } else { "drive" }));
        let control = Control::new();
        let sent = AtomicU64::new(0);
        let count = |n: u64| {
            sent.fetch_add(n, Ordering::Relaxed);
        };
        let at = |p: &str| if top.is_empty() { p.to_string() } else { format!("{top}/{p}") };
        fs::write(d.join("a.txt"), b"hello cloud").unwrap();
        fs::write(d.join("odd name & more.bin"), vec![7u8; 300_000]).unwrap();

        client.make_folder(&at("Trip 2026")).unwrap();
        client.upload(&d.join("a.txt"), &at("Trip 2026/a.txt"), &control, &count).unwrap();
        client.upload(&d.join("odd name & more.bin"), &at("Trip 2026/odd name & more.bin"), &control, &count).unwrap();
        client.upload(&d.join("a.txt"), &at("top.txt"), &control, &count).unwrap();
        assert_eq!(sent.load(Ordering::Relaxed), 11 + 300_000 + 11, "every byte sent is reported");

        assert_eq!(names(client.list(&at("")).unwrap()), ["Trip 2026/", "top.txt=11"]);
        let inside = client.list(&at("Trip 2026")).unwrap();
        assert_eq!(names(inside.clone()), ["a.txt=11", "odd name & more.bin=300000"]);
        assert!(inside.iter().all(|e| e.modified > 1_700_000_000), "dates are read: {inside:?}");

        sent.store(0, Ordering::Relaxed);
        client.download(&at("Trip 2026/odd name & more.bin"), &d.join("back.bin"), &control, &count).unwrap();
        assert_eq!(fs::read(d.join("back.bin")).unwrap(), vec![7u8; 300_000]);
        assert_eq!(sent.load(Ordering::Relaxed), 300_000);
        // Never over an existing file.
        assert!(client.download(&at("top.txt"), &d.join("back.bin"), &control, &count).is_err());

        client.rename(&at("top.txt"), &at("Trip 2026/moved.txt"), false).unwrap();
        client.rename(&at("Trip 2026"), &at("Trip"), true).unwrap();
        assert_eq!(names(client.list(&at("")).unwrap()), ["Trip/"]);
        assert_eq!(names(client.list(&at("Trip")).unwrap()), ["a.txt=11", "moved.txt=11", "odd name & more.bin=300000"]);

        match client.share_link(&at("Trip/a.txt"), 3600).unwrap() {
            // A Google Drive link opens for people with access, on Google's website.
            Some(link) if link.starts_with("https://drive.google.com/") => {}
            Some(link) => {
                assert!(links);
                // Anyone with the link can read it, with no keys of their own.
                let mut got = agent().get(&link).call().unwrap();
                assert_eq!(got.body_mut().read_to_string().unwrap(), "hello cloud");
            }
            None => assert!(!links),
        }

        client.delete(&at("Trip/a.txt"), false).unwrap();
        assert_eq!(names(client.list(&at("Trip")).unwrap()), ["moved.txt=11", "odd name & more.bin=300000"]);
        client.delete(&at("Trip"), true).unwrap();
        assert!(client.list(&at("")).unwrap().is_empty());

        // Cancelled before it starts: nothing is sent, nothing is left.
        control.cancel();
        assert!(matches!(client.upload(&d.join("a.txt"), &at("never.txt"), &control, &count), Err(CloudError::Cancelled)));
        assert!(matches!(client.download(&at("never.txt"), &d.join("never.txt"), &control, &count), Err(CloudError::Cancelled) | Err(CloudError::NotFound(_))));
        assert!(client.list(&at("")).unwrap().is_empty());
        assert!(!d.join("never.txt").exists());
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn mock_s3() {
        let Ok(endpoint) = std::env::var("MOCK_S3") else { return };
        let s3 = S3::new(&endpoint, "auto", "TESTKEY", "TESTSECRET", None);
        assert_eq!(names(s3.list("").unwrap()), ["docs/", "photos/"]);
        exercise(&s3, "photos", true);
        // An account tied to one bucket starts inside it.
        exercise(&S3::new(&endpoint, "auto", "TESTKEY", "TESTSECRET", Some("docs")), "", true);
        // Many small files: listings arrive in pages, usage adds them up.
        let d = scratch("pages");
        fs::write(d.join("x"), b"12345").unwrap();
        for i in 0..7 {
            s3.upload(&d.join("x"), &format!("photos/many/f{i}"), &Control::new(), &|_| {}).unwrap();
        }
        assert_eq!(s3.list("photos/many").unwrap().len(), 7);
        assert_eq!(s3.usage("photos").unwrap(), Usage { used: 35, available: None, objects: 7, partial: false });
        s3.delete("photos/many", true).unwrap();
        // Wrong keys are told apart from other failures.
        assert!(matches!(S3::new(&endpoint, "auto", "TESTKEY", "wrong", None).list(""), Err(CloudError::Denied(_))));
        assert!(matches!(S3::new(&endpoint, "auto", "nobody", "TESTSECRET", None).list(""), Err(CloudError::Denied(_))));
        assert!(matches!(s3.list("no-such-bucket"), Err(CloudError::NotFound(_))));
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn mock_s3_big_file_goes_up_in_parts() {
        let Ok(endpoint) = std::env::var("MOCK_S3") else { return };
        let s3 = S3::new(&endpoint, "auto", "TESTKEY", "TESTSECRET", Some("docs"));
        let d = scratch("parts");
        let big: Vec<u8> = (0..70_000_000u32).map(|i| (i % 251) as u8).collect();
        fs::write(d.join("big.bin"), &big).unwrap();
        let sent = AtomicU64::new(0);
        s3.upload(&d.join("big.bin"), "big.bin", &Control::new(), &|n| {
            sent.fetch_add(n, Ordering::Relaxed);
        })
        .unwrap();
        assert_eq!(sent.load(Ordering::Relaxed), 70_000_000);
        s3.download("big.bin", &d.join("back.bin"), &Control::new(), &|_| {}).unwrap();
        assert!(fs::read(d.join("back.bin")).unwrap() == big, "the parts came back as one file, in order");
        s3.delete("big.bin", false).unwrap();
        fs::remove_dir_all(d).unwrap();
    }

    /// What a browser does: opens the page, and follows it back to the app.
    fn sign_in(base: &str, id: &str, secret: &str) -> CloudResult<Grant> {
        sign_in_for(base, id, secret, false, None)
    }

    fn sign_in_for(base: &str, id: &str, secret: &str, chosen_only: bool, pick_from: Option<&str>) -> CloudResult<Grant> {
        let s = SignIn::start(base, id, secret, chosen_only, pick_from)?;
        let url = s.url();
        std::thread::scope(|t| {
            let back = url.split("redirect_uri=").nth(1).map(|r| decode(r.split('&').next().unwrap())).unwrap();
            t.spawn(move || {
                // Someone else knocks first, without knowing the secret word: turned away.
                assert_eq!(agent().get(format!("{back}/?code=stolen&state=guess")).call().unwrap().status().as_u16(), 404);
                assert_eq!(agent().get(&url).call().unwrap().status().as_u16(), 200);
            });
            s.wait(Duration::from_secs(10))
        })
    }

    #[test]
    fn mock_google_drive() {
        let Ok(base) = std::env::var("MOCK_DRIVE") else { return };
        // Signing in: a wrong secret, a no, and a yes.
        assert!(matches!(sign_in(&base, "TESTCLIENT", "wrong"), Err(CloudError::Denied(_))));
        assert!(matches!(sign_in(&base, "REFUSED", "x"), Err(CloudError::Cancelled)));
        let s = SignIn::start(&base, "TESTCLIENT", "x", false, None).unwrap();
        s.cancel();
        assert!(matches!(s.wait(Duration::from_secs(5)), Err(CloudError::Cancelled)));
        let grant = sign_in(&base, "TESTCLIENT", "TESTCLIENTSECRET").unwrap();
        assert_eq!(grant.email, "someone@example.com");
        let drive = GDrive::new(&base, "TESTCLIENT", &grant.packed);
        let d = scratch("drive");
        let control = Control::new();
        let quiet = |_: u64| {};

        // Google's own documents, twins, a "/" in a name, a shortcut; nothing from the Trash.
        assert_eq!(names(drive.list("").unwrap()), ["Shared with me/", "Work/"]);
        let work = drive.list("Work").unwrap();
        assert_eq!(names(work.clone()), ["Budget=0", "Letter=0", "Sign-up=0", "To the trip/", "Trip/", "in:out.txt=5", "twin (2).txt=6", "twin.txt=5"]);
        let sheet = work.iter().find(|e| e.name == "Budget").unwrap().online.clone().unwrap();
        assert_eq!((sheet.kind.as_str(), sheet.saves_as.as_deref()), ("Google Sheet", Some("xlsx")));
        let fetch = |path: &str, to: &str| drive.download(path, &d.join(to), &control, &quiet).map(|_| fs::read_to_string(d.join(to)).unwrap());
        assert_eq!(fetch("Work/twin (2).txt", "t2").unwrap(), "second");
        assert_eq!(fetch("Work/in:out.txt", "s").unwrap(), "slash");
        assert_eq!(fetch("Work/To the trip/map.txt", "m").unwrap(), "a map");
        assert!(fetch("Work/Budget", "b").unwrap().contains("spreadsheetml"));
        assert!(fetch("Work/Sign-up", "f").is_err());
        // A deep path asked for first, by a client that has listed nothing yet.
        let cold = GDrive::new(&base, "TESTCLIENT", &grant.packed);
        cold.download("Work/Trip/map.txt", &d.join("cold"), &control, &quiet).unwrap();

        // Shared by others: readable, not changeable, and no name leads out of its folder.
        assert_eq!(names(drive.list("Shared with me/From a friend").unwrap()), ["__/", "hello.txt=8"]);
        assert!(matches!(drive.delete("Shared with me/From a friend", true), Err(CloudError::Denied(_))));
        assert!(drive.make_folder("Shared with me/new").is_err());
        assert!(drive.upload(&d.join("m"), "Shared with me/m", &control, &quiet).is_err());
        assert!(drive.delete("Shared with me", true).is_err());

        // The same walk as every other kind of account, in a folder of its own.
        drive.make_folder("walk").unwrap();
        assert!(drive.make_folder("walk").is_err(), "no second folder of the same name");
        exercise(&drive, "walk", false);

        // Many requests in a row outlive a key, a pause, and a page.
        fs::write(d.join("x"), b"12345").unwrap();
        for i in 0..30 {
            drive.upload(&d.join("x"), &format!("walk/deep/er/f{i}"), &control, &quiet).unwrap();
        }
        assert_eq!(cold.list("walk/deep/er").unwrap().len(), 30);
        // A file that is already there gets a new version, not a twin. So does an empty one.
        fs::write(d.join("x"), b"").unwrap();
        drive.upload(&d.join("x"), "walk/deep/er/f0", &control, &quiet).unwrap();
        drive.upload(&d.join("x"), "walk/deep/er/none", &control, &quiet).unwrap();
        fs::write(d.join("x"), b"longer than before").unwrap();
        cold.upload(&d.join("x"), "walk/deep/er/f1", &control, &quiet).unwrap();
        let now = names(cold.list("walk/deep/er").unwrap());
        assert_eq!((now.len(), &now[0], &now[1], &now[30]), (31, &"f0=0".to_string(), &"f1=18".to_string(), &"none=0".to_string()));
        // Moved behind this client's back: the path is looked up again.
        drive.rename("walk/deep", "walk/moved", true).unwrap();
        assert!(matches!(cold.list("walk/deep/er/nothing"), Err(CloudError::NotFound(_))));
        assert_eq!(cold.list("walk/moved/er").unwrap().len(), 31);

        // A big file goes up in pieces, through broken connections, and is counted once.
        let big: Vec<u8> = (0..40_000_000u32).map(|i| (i % 251) as u8).collect();
        fs::write(d.join("big"), &big).unwrap();
        let sent = AtomicU64::new(0);
        drive.upload(&d.join("big"), "walk/big", &control, &|n| { sent.fetch_add(n, Ordering::Relaxed); }).unwrap();
        assert_eq!(sent.load(Ordering::Relaxed), 40_000_000);
        drive.download("walk/big", &d.join("big back"), &control, &quiet).unwrap();
        assert!(fs::read(d.join("big back")).unwrap() == big, "the pieces came back as one file, in order");
        // Stopped part-way: nothing is left behind.
        let stop = Control::new();
        assert!(matches!(drive.upload(&d.join("big"), "walk/half", &stop, &|_| stop.cancel()), Err(CloudError::Cancelled)));
        assert!(!names(drive.list("walk").unwrap()).iter().any(|n| n.starts_with("half")));

        let u = drive.usage("").unwrap();
        assert!(u.used > 5_000_000_000 && u.used + u.available.unwrap() == 15_000_000_000);
        assert!(drive.share_link("Work/Trip", 0).unwrap().unwrap().starts_with("https://drive.google.com/"));
        drive.delete("walk", true).unwrap();
        assert_eq!(names(drive.list("").unwrap()), ["Shared with me/", "Work/"]);

        // An account of a company: the drives its people share.
        let company = GDrive::new(&base, "TESTCOMPANY", &sign_in(&base, "TESTCOMPANY", "TESTCLIENTSECRET").unwrap().packed);
        assert_eq!(names(company.list("").unwrap()), ["Shared drives/", "Shared with me/", "Work/"]);
        assert_eq!(names(company.list("Shared drives").unwrap()), ["Team/"]);
        company.upload(&d.join("x"), "Shared drives/Team/new.txt", &control, &quiet).unwrap();
        assert_eq!(names(company.list("Shared drives/Team").unwrap()), ["new.txt=18", "plan.txt=8"]);
        company.delete("Shared drives/Team/new.txt", false).unwrap();
        assert!(company.delete("Shared drives/Team", true).is_err() && company.make_folder("Shared drives/Mine").is_err());

        // What fills the account, and making room in it.
        let before = company.space().unwrap();
        assert!(before.limit == Some(15_000_000_000) && before.used > before.drive && before.drive >= before.trash);
        fs::write(d.join("fat"), vec![7u8; 900_000]).unwrap();
        company.upload(&d.join("fat"), "fat.bin", &control, &quiet).unwrap();
        let big = company.biggest(2).unwrap();
        assert_eq!((big[0].name.as_str(), big[0].bytes, big.len()), ("fat.bin", 900_000, 2));
        company.bin(&big[0].id).unwrap();
        assert_eq!(company.space().unwrap().trash, before.trash + 900_000);
        assert!(company.biggest(9).unwrap().iter().all(|b| b.name != "fat.bin"));
        company.empty_trash().unwrap();
        assert_eq!(company.space().unwrap().trash, 0);

        // A key for chosen files only: it sees what the app adds and what the user picks.
        let few = |pick| GDrive::new(&base, "TESTCLIENT", &sign_in_for(&base, "TESTCLIENT", "TESTCLIENTSECRET", true, pick).unwrap().packed);
        let chosen = few(None);
        assert!(chosen.list("").unwrap().is_empty());
        chosen.upload(&d.join("x"), "Mine/x.txt", &control, &quiet).unwrap();
        assert_eq!(names(chosen.list("").unwrap()), ["Mine/"]);
        assert_eq!(names(chosen.list("Mine").unwrap()), ["x.txt=18"]);
        assert!(chosen.space().unwrap().used > 0);
        assert!(chosen.empty_trash().is_err(), "not with this key");
        let chosen = few(Some("someone@example.com"));
        // "map.txt" was picked. It is in a folder this key does not open, so it is at the top.
        assert_eq!(names(chosen.list("").unwrap()), ["Mine/", "map.txt=5"]);
        chosen.download("map.txt", &d.join("picked"), &control, &quiet).unwrap();
        chosen.delete("Mine", true).unwrap();

        // Signed out at Google's side: said as such.
        drive.sign_out().unwrap();
        assert!(matches!(GDrive::new(&base, "TESTCLIENT", &grant.packed).list(""), Err(CloudError::Denied(m)) if m.contains("sign in again")));
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn mock_webdav() {
        let Ok(base) = std::env::var("MOCK_DAV") else { return };
        let dav = WebDav::new(&base, "dav", "davpass");
        exercise(&dav, "", false);
        assert_eq!(dav.usage("").unwrap(), Usage { used: 123_456, available: Some(1_000_000), objects: 0, partial: false });
        assert!(matches!(WebDav::new(&base, "dav", "wrong").list(""), Err(CloudError::Denied(_))));
        // A base address with a path in it (Nextcloud style).
        dav.make_folder("remote").unwrap();
        exercise(&WebDav::new(&format!("{base}/remote"), "dav", "davpass"), "", false);
        dav.delete("remote", true).unwrap();
    }
}
