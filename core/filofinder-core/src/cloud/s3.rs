//! S3-compatible storage: Cloudflare R2, Backblaze B2, Amazon S3, Wasabi,
//! DigitalOcean Spaces, iDrive e2, Storj, MinIO and the rest.

use std::fs;
use std::io::Read;
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use super::sigv4::{Keys, presign};
use super::xml::{blocks, escape, text};
use super::{Client, CloudError, CloudResult, Entry, Usage, Watched, agent, encode, net, parse_iso, save_body};
use crate::transfer::Control;

/// Files bigger than this go up in parts, so a dropped connection costs
/// one part and not the whole file.
const MULTIPART_OVER: u64 = 64 << 20;
const PART_SIZE: u64 = 16 << 20;
/// Counting what is in a bucket stops here (a thousand listing requests).
const USAGE_LIMIT: u64 = 1_000_000;

pub struct S3 {
    /// "https://<account>.r2.cloudflarestorage.com" (no trailing slash).
    endpoint: String,
    region: String,
    access_key: String,
    secret_key: String,
    /// The account is tied to this bucket: paths start inside it.
    bucket: Option<String>,
    agent: ureq::Agent,
}

struct Target {
    bucket: String,
    key: String,
}

impl S3 {
    pub fn new(endpoint: &str, region: &str, access_key: &str, secret_key: &str, bucket: Option<&str>) -> S3 {
        let mut endpoint = endpoint.trim().trim_end_matches('/').to_string();
        if !endpoint.contains("://") {
            endpoint = format!("https://{endpoint}");
        }
        S3 {
            endpoint,
            region: if region.trim().is_empty() { "us-east-1".into() } else { region.trim().into() },
            access_key: access_key.trim().into(),
            secret_key: secret_key.trim().into(),
            bucket: bucket.map(str::trim).filter(|b| !b.is_empty()).map(String::from),
            agent: agent(),
        }
    }

    fn host(&self) -> &str {
        self.endpoint.split("://").nth(1).unwrap_or(&self.endpoint)
    }

    fn now() -> i64 {
        SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs() as i64)
    }

    /// A signed address for one request. `path` is "/bucket/key" or "/".
    fn url(&self, method: &str, path: &str, query: &[(&str, &str)], headers: &[(&str, &str)], expires: u32) -> String {
        let keys = Keys { access_key: &self.access_key, secret_key: &self.secret_key, region: &self.region };
        let q = presign(method, self.host(), path, query, headers, &keys, Self::now(), expires);
        format!("{}{}?{q}", self.endpoint, encode(path, true))
    }

    /// Splits "bucket/some/key" (or "some/key" for a single-bucket account).
    fn target(&self, path: &str) -> CloudResult<Target> {
        let path = path.trim_matches('/');
        match &self.bucket {
            Some(b) => Ok(Target { bucket: b.clone(), key: path.to_string() }),
            None => {
                let (bucket, key) = path.split_once('/').unwrap_or((path, ""));
                if bucket.is_empty() {
                    return Err(CloudError::Other("Choose a bucket first.".into()));
                }
                Ok(Target { bucket: bucket.to_string(), key: key.to_string() })
            }
        }
    }

    fn object_path(t: &Target) -> String {
        format!("/{}/{}", t.bucket, t.key)
    }

    /// Turns an error answer into words.
    fn fail(status: u16, body: &str) -> CloudError {
        let code = text(body, "Code").unwrap_or_default();
        let message = text(body, "Message").unwrap_or_default();
        match (status, code.as_str()) {
            (403, _) | (401, _) | (_, "InvalidAccessKeyId") | (_, "SignatureDoesNotMatch") | (_, "AccessDenied") => {
                CloudError::Denied(if message.is_empty() { "The keys were not accepted.".into() } else { format!("The service refused: {message}") })
            }
            (404, _) => CloudError::NotFound(if message.is_empty() { "Not found.".into() } else { message }),
            _ => CloudError::Other(if message.is_empty() { format!("The service answered with error {status}.") } else { message }),
        }
    }

    fn check(mut response: ureq::http::Response<ureq::Body>) -> CloudResult<ureq::http::Response<ureq::Body>> {
        let status = response.status().as_u16();
        if (200..300).contains(&status) {
            return Ok(response);
        }
        let body = response.body_mut().read_to_string().unwrap_or_default();
        Err(Self::fail(status, &body))
    }

    fn get_text(&self, path: &str, query: &[(&str, &str)]) -> CloudResult<String> {
        let response = Self::check(self.agent.get(self.url("GET", path, query, &[], 300)).call().map_err(net)?)?;
        response.into_body().with_config().limit(64 << 20).read_to_string().map_err(net)
    }

    pub fn buckets(&self) -> CloudResult<Vec<Entry>> {
        let xml = self.get_text("/", &[])?;
        Ok(blocks(&xml, "Bucket")
            .into_iter()
            .filter_map(|b| Some(Entry { name: text(b, "Name")?, is_folder: true, size: 0, modified: text(b, "CreationDate").map_or(0, |d| parse_iso(&d)), online: None }))
            .collect())
    }

    /// One page of a listing. Returns the token for the next page, if any.
    fn list_page(&self, bucket: &str, prefix: &str, delimiter: bool, token: Option<&str>, out: &mut Vec<Entry>) -> CloudResult<Option<String>> {
        let mut query: Vec<(&str, &str)> = vec![("list-type", "2"), ("prefix", prefix)];
        if delimiter {
            query.push(("delimiter", "/"));
        }
        if let Some(t) = token {
            query.push(("continuation-token", t));
        }
        let xml = self.get_text(&format!("/{bucket}"), &query)?;
        for p in blocks(&xml, "CommonPrefixes") {
            if let Some(full) = text(p, "Prefix") {
                let name = full[prefix.len().min(full.len())..].trim_end_matches('/');
                if !name.is_empty() {
                    out.push(Entry { name: name.to_string(), is_folder: true, size: 0, modified: 0, online: None });
                }
            }
        }
        for c in blocks(&xml, "Contents") {
            let Some(key) = text(c, "Key") else { continue };
            let name = &key[prefix.len().min(key.len())..];
            // The marker object of a folder ("photos/") is not a file in it.
            if name.is_empty() || (delimiter && name.ends_with('/')) {
                continue;
            }
            out.push(Entry {
                name: name.to_string(),
                is_folder: false,
                size: text(c, "Size").and_then(|s| s.parse().ok()).unwrap_or(0),
                modified: text(c, "LastModified").map_or(0, |d| parse_iso(&d)),
                    online: None,
            });
        }
        let more = text(&xml, "IsTruncated").is_some_and(|t| t == "true");
        Ok(if more { text(&xml, "NextContinuationToken") } else { None })
    }

    /// Every key under a prefix (for deleting or renaming a folder).
    fn keys_under(&self, bucket: &str, prefix: &str) -> CloudResult<Vec<Entry>> {
        let mut all = Vec::new();
        let mut token: Option<String> = None;
        loop {
            token = self.list_page(bucket, prefix, false, token.as_deref(), &mut all)?;
            if token.is_none() {
                return Ok(all);
            }
        }
    }

    fn delete_key(&self, bucket: &str, key: &str) -> CloudResult<()> {
        let url = self.url("DELETE", &format!("/{bucket}/{key}"), &[], &[], 300);
        Self::check(self.agent.delete(url).call().map_err(net)?).map(|_| ())
    }

    fn copy_key(&self, bucket: &str, from: &str, to: &str) -> CloudResult<()> {
        let source = format!("/{bucket}/{}", encode(from, true));
        let url = self.url("PUT", &format!("/{bucket}/{to}"), &[], &[("x-amz-copy-source", &source)], 300);
        let mut response = self.agent.put(url).header("x-amz-copy-source", &source).send_empty().map_err(net)?;
        let status = response.status().as_u16();
        let body = response.body_mut().read_to_string().unwrap_or_default();
        // A copy can fail with status 200 and an error in the body.
        if !(200..300).contains(&status) || body.contains("<Error>") {
            return Err(Self::fail(status, &body));
        }
        Ok(())
    }

    fn put_whole(&self, src: &Path, t: &Target, size: u64, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> CloudResult<()> {
        let file = fs::File::open(src).map_err(|e| CloudError::Other(format!("{}: {e}", src.display())))?;
        let mut body = Watched { inner: file, control, progress };
        let url = self.url("PUT", &Self::object_path(t), &[], &[], 3600);
        let sent = self.agent.put(url).header("Content-Length", size.to_string()).send(ureq::SendBody::from_reader(&mut body));
        if control.is_cancelled() {
            return Err(CloudError::Cancelled);
        }
        Self::check(sent.map_err(net)?).map(|_| ())
    }

    fn put_in_parts(&self, src: &Path, t: &Target, size: u64, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> CloudResult<()> {
        let path = Self::object_path(t);
        let started = Self::check(self.agent.post(self.url("POST", &path, &[("uploads", "")], &[], 300)).send_empty().map_err(net)?)?;
        let xml = started.into_body().read_to_string().map_err(net)?;
        let id = text(&xml, "UploadId").ok_or_else(|| CloudError::Other("The service did not start the upload.".into()))?;
        // At most 10,000 parts: bigger files get bigger parts.
        let part_size = PART_SIZE.max(size.div_ceil(9_000));
        let result = (|| -> CloudResult<Vec<String>> {
            let mut file = fs::File::open(src).map_err(|e| CloudError::Other(format!("{}: {e}", src.display())))?;
            let mut etags = Vec::new();
            let mut left = size;
            let mut number = 1u32;
            while left > 0 {
                let n = left.min(part_size);
                let number_text = number.to_string();
                let url = self.url("PUT", &path, &[("partNumber", &number_text), ("uploadId", &id)], &[], 3600);
                let mut body = Watched { inner: (&mut file).take(n), control, progress };
                let sent = self.agent.put(url).header("Content-Length", n.to_string()).send(ureq::SendBody::from_reader(&mut body));
                if control.is_cancelled() {
                    return Err(CloudError::Cancelled);
                }
                let response = Self::check(sent.map_err(net)?)?;
                let etag = response.headers().get("etag").and_then(|v| v.to_str().ok()).unwrap_or_default().to_string();
                etags.push(etag);
                left -= n;
                number += 1;
            }
            Ok(etags)
        })();
        match result {
            Ok(etags) => {
                let parts: String = etags.iter().enumerate().map(|(i, e)| format!("<Part><PartNumber>{}</PartNumber><ETag>{}</ETag></Part>", i + 1, escape(e))).collect();
                let body = format!("<CompleteMultipartUpload>{parts}</CompleteMultipartUpload>");
                let url = self.url("POST", &path, &[("uploadId", &id)], &[], 300);
                let mut done = self.agent.post(url).header("Content-Type", "application/xml").send(body.as_str()).map_err(net)?;
                let status = done.status().as_u16();
                let answer = done.body_mut().read_to_string().unwrap_or_default();
                if !(200..300).contains(&status) || answer.contains("<Error>") {
                    return Err(Self::fail(status, &answer));
                }
                Ok(())
            }
            Err(e) => {
                // Leave nothing half-uploaded behind (it would be billed).
                let _ = self.agent.delete(self.url("DELETE", &path, &[("uploadId", &id)], &[], 300)).call();
                Err(e)
            }
        }
    }
}

impl Client for S3 {
    fn list(&self, path: &str) -> CloudResult<Vec<Entry>> {
        let path = path.trim_matches('/');
        if self.bucket.is_none() && path.is_empty() {
            return self.buckets();
        }
        let t = self.target(path)?;
        let prefix = if t.key.is_empty() { String::new() } else { format!("{}/", t.key) };
        let mut all = Vec::new();
        let mut token: Option<String> = None;
        loop {
            token = self.list_page(&t.bucket, &prefix, true, token.as_deref(), &mut all)?;
            // A folder with more than 50,000 things in it is shown in part.
            if token.is_none() || all.len() >= 50_000 {
                return Ok(all);
            }
        }
    }

    fn download(&self, path: &str, dest: &Path, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> CloudResult<()> {
        let t = self.target(path)?;
        let response = Self::check(self.agent.get(self.url("GET", &Self::object_path(&t), &[], &[], 3600)).call().map_err(net)?)?;
        save_body(response.into_body().into_reader(), dest, control, progress)
    }

    fn upload(&self, src: &Path, path: &str, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> CloudResult<()> {
        let t = self.target(path)?;
        if !control.carry_on() {
            return Err(CloudError::Cancelled);
        }
        let size = fs::metadata(src).map_err(|e| CloudError::Other(format!("{}: {e}", src.display())))?.len();
        if size > MULTIPART_OVER { self.put_in_parts(src, &t, size, control, progress) } else { self.put_whole(src, &t, size, control, progress) }
    }

    fn delete(&self, path: &str, is_folder: bool) -> CloudResult<()> {
        let t = self.target(path)?;
        if !is_folder {
            return self.delete_key(&t.bucket, &t.key);
        }
        let prefix = format!("{}/", t.key);
        for entry in self.keys_under(&t.bucket, &prefix)? {
            self.delete_key(&t.bucket, &format!("{prefix}{}", entry.name))?;
        }
        // The folder's own marker, if it has one.
        self.delete_key(&t.bucket, &prefix)
    }

    fn make_folder(&self, path: &str) -> CloudResult<()> {
        let t = self.target(path)?;
        if t.key.is_empty() {
            return Err(CloudError::Other("Buckets are made on the service's own website.".into()));
        }
        let url = self.url("PUT", &format!("/{}/{}/", t.bucket, t.key), &[], &[], 300);
        Self::check(self.agent.put(url).header("Content-Length", "0").send_empty().map_err(net)?).map(|_| ())
    }

    fn rename(&self, from: &str, to: &str, is_folder: bool) -> CloudResult<()> {
        let (a, b) = (self.target(from)?, self.target(to)?);
        if a.bucket != b.bucket {
            return Err(CloudError::Other("Moving between buckets is not supported.".into()));
        }
        if !is_folder {
            self.copy_key(&a.bucket, &a.key, &b.key)?;
            return self.delete_key(&a.bucket, &a.key);
        }
        let (from_prefix, to_prefix) = (format!("{}/", a.key), format!("{}/", b.key));
        let keys = self.keys_under(&a.bucket, &from_prefix)?;
        // Copy everything first; remove the old names only when all of it is there.
        for entry in &keys {
            self.copy_key(&a.bucket, &format!("{from_prefix}{}", entry.name), &format!("{to_prefix}{}", entry.name))?;
        }
        if keys.is_empty() {
            self.make_folder(to)?;
        }
        for entry in &keys {
            self.delete_key(&a.bucket, &format!("{from_prefix}{}", entry.name))?;
        }
        self.delete_key(&a.bucket, &from_prefix)
    }

    fn share_link(&self, path: &str, seconds: u32) -> CloudResult<Option<String>> {
        let t = self.target(path)?;
        // Seven days is the longest a signed link can live.
        Ok(Some(self.url("GET", &Self::object_path(&t), &[], &[], seconds.clamp(60, 604_800))))
    }

    fn usage(&self, path: &str) -> CloudResult<Usage> {
        let path = path.trim_matches('/');
        let mut usage = Usage::default();
        let buckets: Vec<(String, String)> = if self.bucket.is_none() && path.is_empty() {
            self.buckets()?.into_iter().map(|b| (b.name, String::new())).collect()
        } else {
            let t = self.target(path)?;
            vec![(t.bucket, if t.key.is_empty() { String::new() } else { format!("{}/", t.key) })]
        };
        for (bucket, prefix) in buckets {
            let mut token: Option<String> = None;
            loop {
                let mut page = Vec::new();
                token = self.list_page(&bucket, &prefix, false, token.as_deref(), &mut page)?;
                usage.objects += page.len() as u64;
                usage.used += page.iter().map(|e| e.size).sum::<u64>();
                if token.is_none() {
                    break;
                }
                if usage.objects >= USAGE_LIMIT {
                    usage.partial = true;
                    return Ok(usage);
                }
            }
        }
        Ok(usage)
    }
}
