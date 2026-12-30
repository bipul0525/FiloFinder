//! Swift-facing API of cloud accounts (S3-compatible, WebDAV, Google Drive).
//! Every call here talks to the network: call them off the main thread.

use std::path::Path;
use std::sync::Arc;

use filofinder_core::cloud as cc;

use crate::{TransferControl, TransferProgress};

#[derive(uniffi::Enum, Clone, Copy, PartialEq, Eq)]
pub enum CloudKind {
    /// Cloudflare R2, Backblaze B2, Amazon S3, Wasabi, MinIO, …
    S3,
    /// Hetzner Storage Box, Koofr, Nextcloud, …
    WebDav,
    GoogleDrive,
}

#[derive(uniffi::Record, Clone)]
pub struct CloudConfig {
    pub kind: CloudKind,
    /// S3: the endpoint. WebDAV: the server's address (with its path, if any).
    /// Google Drive: empty (tests name a stand-in on this Mac).
    pub endpoint: String,
    /// S3 only ("auto" for R2).
    pub region: String,
    /// S3: access key id. WebDAV: user name. Google Drive: client ID.
    pub key: String,
    /// S3: secret access key. WebDAV: password. Google Drive: what `GoogleSignIn` handed back.
    pub secret: String,
    /// S3: tie the account to one bucket (keys that can see only it).
    pub bucket: Option<String>,
}

#[derive(uniffi::Record)]
pub struct CloudEntry {
    pub name: String,
    pub is_folder: bool,
    pub size: u64,
    /// Unix seconds; 0 if unknown.
    pub modified: i64,
    /// A document that lives only on the service's website (a Google Doc).
    pub online: Option<CloudOnline>,
}

#[derive(uniffi::Record)]
pub struct CloudOnline {
    /// "Google Sheet"
    pub kind: String,
    /// Where it opens in the browser.
    pub link: String,
    /// The kind of file a download of it becomes ("xlsx"), if it can become one.
    pub saves_as: Option<String>,
}

#[derive(uniffi::Record)]
pub struct CloudUsage {
    pub used: u64,
    /// What the service says is left, if it says.
    pub available: Option<u64>,
    pub objects: u64,
    /// The count stopped early: `used` is a lower bound.
    pub partial: bool,
}

#[derive(Debug, uniffi::Error)]
pub enum CloudFailure {
    Cancelled { message: String },
    /// Wrong keys or password, or no permission.
    Denied { message: String },
    NotFound { message: String },
    Other { message: String },
}

impl std::fmt::Display for CloudFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Cancelled { message } | Self::Denied { message } | Self::NotFound { message } | Self::Other { message } => f.write_str(message),
        }
    }
}

impl std::error::Error for CloudFailure {}

impl From<cc::CloudError> for CloudFailure {
    fn from(e: cc::CloudError) -> Self {
        let message = e.to_string();
        match e {
            cc::CloudError::Cancelled => Self::Cancelled { message },
            cc::CloudError::Denied(_) => Self::Denied { message },
            cc::CloudError::NotFound(_) => Self::NotFound { message },
            cc::CloudError::Other(_) => Self::Other { message },
        }
    }
}

#[derive(uniffi::Object)]
pub struct CloudClient {
    inner: Box<dyn cc::Client>,
}

#[uniffi::export]
impl CloudClient {
    #[uniffi::constructor]
    pub fn new(config: CloudConfig) -> Arc<Self> {
        let inner: Box<dyn cc::Client> = match config.kind {
            CloudKind::S3 => Box::new(cc::S3::new(&config.endpoint, &config.region, &config.key, &config.secret, config.bucket.as_deref())),
            CloudKind::WebDav => Box::new(cc::WebDav::new(&config.endpoint, &config.key, &config.secret)),
            CloudKind::GoogleDrive => Box::new(cc::GDrive::new(&config.endpoint, &config.key, &config.secret)),
        };
        Arc::new(CloudClient { inner })
    }

    /// What is directly inside `path` ("" is the top; for S3 the first
    /// part of a path is the bucket unless the account is tied to one).
    pub fn list(&self, path: String) -> Result<Vec<CloudEntry>, CloudFailure> {
        Ok(self.inner.list(&path)?.into_iter().map(|e| CloudEntry { name: e.name, is_folder: e.is_folder, size: e.size, modified: e.modified,
            online: e.online.map(|o| CloudOnline { kind: o.kind, link: o.link, saves_as: o.saves_as }) }).collect())
    }

    /// Fetches a file to `dest` (which must not exist yet).
    pub fn download(&self, path: String, dest: String, control: Arc<TransferControl>, progress: Box<dyn TransferProgress>) -> Result<(), CloudFailure> {
        Ok(self.inner.download(&path, Path::new(&dest), control.core(), &|n| progress.advanced(n))?)
    }

    /// Sends the file `src` to `path` (replacing what is there).
    pub fn upload(&self, src: String, path: String, control: Arc<TransferControl>, progress: Box<dyn TransferProgress>) -> Result<(), CloudFailure> {
        Ok(self.inner.upload(Path::new(&src), &path, control.core(), &|n| progress.advanced(n))?)
    }

    pub fn delete(&self, path: String, is_folder: bool) -> Result<(), CloudFailure> {
        Ok(self.inner.delete(&path, is_folder)?)
    }

    pub fn make_folder(&self, path: String) -> Result<(), CloudFailure> {
        Ok(self.inner.make_folder(&path)?)
    }

    pub fn rename(&self, from: String, to: String, is_folder: bool) -> Result<(), CloudFailure> {
        Ok(self.inner.rename(&from, &to, is_folder)?)
    }

    /// A link anyone can open for `seconds`; None where the service has no such links.
    pub fn share_link(&self, path: String, seconds: u32) -> Result<Option<String>, CloudFailure> {
        Ok(self.inner.share_link(&path, seconds)?)
    }

    /// How much is stored under `path`. Can take a while for a big bucket.
    pub fn usage(&self, path: String) -> Result<CloudUsage, CloudFailure> {
        let u = self.inner.usage(&path)?;
        Ok(CloudUsage { used: u.used, available: u.available, objects: u.objects, partial: u.partial })
    }
}

/// Signing in to Google in the user's own browser: open `url`, then `wait`.
#[derive(uniffi::Object)]
pub struct GoogleSignIn {
    inner: cc::SignIn,
}

#[derive(uniffi::Record)]
pub struct GoogleGrant {
    /// The account's secret (for the Keychain and `CloudConfig`).
    pub secret: String,
    pub email: String,
}

#[uniffi::export]
impl GoogleSignIn {
    /// `stand_in` is empty except in tests. `chosen_only`: ask for the files the user picks and the
    /// app adds, not for the whole Drive. `pick_from`: let them pick now, in this account.
    #[uniffi::constructor]
    pub fn new(stand_in: String, client_id: String, client_secret: String, chosen_only: bool, pick_from: Option<String>) -> Result<Arc<Self>, CloudFailure> {
        Ok(Arc::new(GoogleSignIn { inner: cc::SignIn::start(&stand_in, &client_id, &client_secret, chosen_only, pick_from.as_deref())? }))
    }

    pub fn url(&self) -> String {
        self.inner.url()
    }

    /// Waits for the browser to come back (up to `seconds`). Call it off the main thread.
    pub fn wait(&self, seconds: u32) -> Result<GoogleGrant, CloudFailure> {
        let g = self.inner.wait(std::time::Duration::from_secs(seconds.into()))?;
        Ok(GoogleGrant { secret: g.packed, email: g.email })
    }

    pub fn cancel(&self) {
        self.inner.cancel();
    }
}

/// Whose Google Drive this is.
#[uniffi::export]
pub fn google_email(config: CloudConfig) -> Result<String, CloudFailure> {
    Ok(cc::GDrive::new(&config.endpoint, &config.key, &config.secret).email()?)
}

/// Ends the app's access at Google's side.
#[uniffi::export]
pub fn google_sign_out(config: CloudConfig) -> Result<(), CloudFailure> {
    Ok(cc::GDrive::new(&config.endpoint, &config.key, &config.secret).sign_out()?)
}

/// What fills a Google account, in bytes. Drive, Gmail and Photos share one allowance.
#[derive(uniffi::Record, Clone)]
pub struct GoogleSpace {
    pub used: u64,
    /// None: no limit of its own.
    pub limit: Option<u64>,
    /// Everything in Drive, its Trash included.
    pub drive: u64,
    pub trash: u64,
}

#[derive(uniffi::Record, Clone)]
pub struct GoogleBigFile {
    pub id: String,
    pub name: String,
    pub bytes: u64,
    pub modified: i64,
    pub link: String,
}

/// Looking after the room in one Google account.
#[derive(uniffi::Object)]
pub struct GoogleStorage {
    inner: cc::GDrive,
}

#[uniffi::export]
impl GoogleStorage {
    #[uniffi::constructor]
    pub fn new(config: CloudConfig) -> Arc<Self> {
        Arc::new(GoogleStorage { inner: cc::GDrive::new(&config.endpoint, &config.key, &config.secret) })
    }

    pub fn space(&self) -> Result<GoogleSpace, CloudFailure> {
        let s = self.inner.space()?;
        Ok(GoogleSpace { used: s.used, limit: s.limit, drive: s.drive, trash: s.trash })
    }

    /// The user's own files that take the most room, biggest first.
    pub fn biggest(&self, count: u32) -> Result<Vec<GoogleBigFile>, CloudFailure> {
        Ok(self.inner.biggest(count)?.into_iter().map(|b| GoogleBigFile { id: b.id, name: b.name, bytes: b.bytes, modified: b.modified, link: b.link }).collect())
    }

    /// Puts one of them in the Drive's Trash.
    pub fn bin(&self, id: String) -> Result<(), CloudFailure> {
        Ok(self.inner.bin(&id)?)
    }

    /// Deletes what is in the Drive's Trash for good.
    pub fn empty_trash(&self) -> Result<(), CloudFailure> {
        Ok(self.inner.empty_trash()?)
    }
}
