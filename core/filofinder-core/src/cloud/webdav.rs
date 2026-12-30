//! WebDAV servers: Hetzner Storage Box, Koofr, Nextcloud, ownCloud,
//! a NAS, and anything else that speaks it.

use std::fs;
use std::path::Path;

use super::xml::{blocks, has, text};
use super::{Client, CloudError, CloudResult, Entry, Usage, Watched, agent, decode, encode, net, parse_http_date, save_body};
use crate::transfer::Control;

pub struct WebDav {
    /// "https://u123.your-storagebox.de" or "https://cloud.example/remote.php/dav/files/me".
    base: String,
    /// "Basic …"
    auth: String,
    agent: ureq::Agent,
}

pub(super) fn base64(input: &[u8]) -> String {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(input.len().div_ceil(3) * 4);
    for chunk in input.chunks(3) {
        let b = [chunk[0], *chunk.get(1).unwrap_or(&0), *chunk.get(2).unwrap_or(&0)];
        let n = (b[0] as u32) << 16 | (b[1] as u32) << 8 | b[2] as u32;
        out.push(T[(n >> 18) as usize & 63] as char);
        out.push(T[(n >> 12) as usize & 63] as char);
        out.push(if chunk.len() > 1 { T[(n >> 6) as usize & 63] as char } else { '=' });
        out.push(if chunk.len() > 2 { T[n as usize & 63] as char } else { '=' });
    }
    out
}

const PROPFIND: &str = r#"<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:getlastmodified/><d:quota-used-bytes/><d:quota-available-bytes/></d:prop></d:propfind>"#;

impl WebDav {
    pub fn new(base: &str, user: &str, password: &str) -> WebDav {
        let mut base = base.trim().trim_end_matches('/').to_string();
        if !base.contains("://") {
            base = format!("https://{base}");
        }
        WebDav { base, auth: format!("Basic {}", base64(format!("{}:{}", user.trim(), password).as_bytes())), agent: agent() }
    }

    fn url(&self, path: &str, folder: bool) -> String {
        let path = path.trim_matches('/');
        let mut url = if path.is_empty() { format!("{}/", self.base) } else { format!("{}/{}", self.base, encode(path, true)) };
        if folder && !url.ends_with('/') {
            url.push('/');
        }
        url
    }

    /// The path part of the base address ("/remote.php/dav/files/me").
    fn base_path(&self) -> &str {
        let after = self.base.split("://").nth(1).unwrap_or(&self.base);
        after.find('/').map_or("", |i| &after[i..])
    }

    fn fail(status: u16) -> CloudError {
        match status {
            401 | 403 => CloudError::Denied("The name or password was not accepted.".into()),
            404 => CloudError::NotFound("Not found.".into()),
            405 | 412 => CloudError::Other("Something with that name is already there.".into()),
            507 => CloudError::Other("The server is out of space.".into()),
            s => CloudError::Other(format!("The server answered with error {s}.")),
        }
    }

    fn ok(response: ureq::http::Response<ureq::Body>) -> CloudResult<ureq::http::Response<ureq::Body>> {
        let status = response.status().as_u16();
        if (200..300).contains(&status) { Ok(response) } else { Err(Self::fail(status)) }
    }

    /// A request with a method of WebDAV's own (PROPFIND, MKCOL, MOVE).
    fn run(&self, method: &str, url: &str, headers: &[(&str, &str)], body: &str) -> CloudResult<String> {
        let mut all = vec![("Authorization", self.auth.as_str())];
        all.extend_from_slice(headers);
        let answer = super::rawhttp::exchange(method, url, &all, body)?;
        if (200..300).contains(&answer.status) { Ok(answer.body) } else { Err(Self::fail(answer.status)) }
    }

    fn propfind(&self, path: &str, depth: &str) -> CloudResult<String> {
        self.run("PROPFIND", &self.url(path, true), &[("Depth", depth), ("Content-Type", "application/xml")], PROPFIND)
    }
}

impl Client for WebDav {
    fn list(&self, path: &str) -> CloudResult<Vec<Entry>> {
        let xml = self.propfind(path, "1")?;
        let me = format!("{}/{}", self.base_path().trim_end_matches('/'), path.trim_matches('/'));
        let me = me.trim_end_matches('/');
        let mut out = Vec::new();
        for r in blocks(&xml, "response") {
            let Some(href) = text(r, "href") else { continue };
            // Some servers answer with whole addresses; keep the path.
            let href = href.split("://").nth(1).and_then(|h| h.find('/').map(|i| h[i..].to_string())).unwrap_or(href);
            let full = decode(href.trim_end_matches('/'));
            if full == me || full.is_empty() {
                continue; // the folder itself
            }
            let name = full.rsplit('/').next().unwrap_or(&full).to_string();
            out.push(Entry {
                name,
                is_folder: has(r, "collection"),
                size: text(r, "getcontentlength").and_then(|s| s.parse().ok()).unwrap_or(0),
                modified: text(r, "getlastmodified").map_or(0, |d| parse_http_date(&d)),
                online: None,
            });
        }
        Ok(out)
    }

    fn download(&self, path: &str, dest: &Path, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> CloudResult<()> {
        let response = Self::ok(self.agent.get(self.url(path, false)).header("Authorization", &self.auth).call().map_err(net)?)?;
        save_body(response.into_body().into_reader(), dest, control, progress)
    }

    fn upload(&self, src: &Path, path: &str, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> CloudResult<()> {
        if !control.carry_on() {
            return Err(CloudError::Cancelled);
        }
        let size = fs::metadata(src).map_err(|e| CloudError::Other(format!("{}: {e}", src.display())))?.len();
        let file = fs::File::open(src).map_err(|e| CloudError::Other(format!("{}: {e}", src.display())))?;
        let mut body = Watched { inner: file, control, progress };
        let sent = self
            .agent
            .put(self.url(path, false))
            .header("Authorization", &self.auth)
            .header("Content-Length", size.to_string())
            .send(ureq::SendBody::from_reader(&mut body));
        if control.is_cancelled() {
            return Err(CloudError::Cancelled);
        }
        Self::ok(sent.map_err(net)?).map(|_| ())
    }

    fn delete(&self, path: &str, is_folder: bool) -> CloudResult<()> {
        Self::ok(self.agent.delete(self.url(path, is_folder)).header("Authorization", &self.auth).call().map_err(net)?).map(|_| ())
    }

    fn make_folder(&self, path: &str) -> CloudResult<()> {
        self.run("MKCOL", &self.url(path, true), &[], "").map(|_| ())
    }

    fn rename(&self, from: &str, to: &str, is_folder: bool) -> CloudResult<()> {
        let to = self.url(to, is_folder);
        self.run("MOVE", &self.url(from, is_folder), &[("Destination", &to), ("Overwrite", "F")], "").map(|_| ())
    }

    fn share_link(&self, _path: &str, _seconds: u32) -> CloudResult<Option<String>> {
        Ok(None)
    }

    fn usage(&self, path: &str) -> CloudResult<Usage> {
        let xml = self.propfind(path, "0")?;
        let number = |name: &str| text(&xml, name).and_then(|s| s.parse::<i64>().ok()).filter(|n| *n >= 0).map(|n| n as u64);
        match number("quota-used-bytes") {
            Some(used) => Ok(Usage { used, available: number("quota-available-bytes"), objects: 0, partial: false }),
            None => Err(CloudError::Other("This server does not say how much is used.".into())),
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn base64_matches_the_standard() {
        assert_eq!(super::base64(b"user:pass"), "dXNlcjpwYXNz");
        assert_eq!(super::base64(b"a"), "YQ==");
        assert_eq!(super::base64(b"ab"), "YWI=");
    }
}
