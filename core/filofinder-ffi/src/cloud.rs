//! Swift-facing API of cloud accounts (S3-compatible and WebDAV).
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
}

#[derive(uniffi::Record, Clone)]
pub struct CloudConfig {
    pub kind: CloudKind,
    /// S3: the endpoint. WebDAV: the server's address (with its path, if any).
    pub endpoint: String,
    /// S3 only ("auto" for R2).
    pub region: String,
    /// S3: access key id. WebDAV: user name.
    pub key: String,
    /// S3: secret access key. WebDAV: password.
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
        };
        Arc::new(CloudClient { inner })
    }

    /// What is directly inside `path` ("" is the top; for S3 the first
    /// part of a path is the bucket unless the account is tied to one).
    pub fn list(&self, path: String) -> Result<Vec<CloudEntry>, CloudFailure> {
        Ok(self.inner.list(&path)?.into_iter().map(|e| CloudEntry { name: e.name, is_folder: e.is_folder, size: e.size, modified: e.modified }).collect())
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
