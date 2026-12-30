//! Google Drive, over its own API (v3).
//!
//! Drive knows files by id, not by path, and lets several things in one
//! folder share a name. Here every item gets one path all the same: a
//! second "report.pdf" is shown as "report (2).pdf", and a "/" in a name
//! as ":" (which is how macOS keeps such names on disk). The ids behind
//! the paths are remembered from the listings.
//!
//! Signing in happens in the user's own browser (`SignIn`): Google sends
//! the browser back to an address on this Mac, and what it hands over is
//! exchanged for a key that stays here. Nothing passes through a server
//! of ours.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::net::TcpListener;
use std::path::Path;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use sha2::{Digest, Sha256};

use super::{Client, CloudError, CloudResult, Entry, Online, Usage, agent, civil, decode, encode, net, parse_iso, save_body};
use crate::transfer::Control;

type Response = ureq::http::Response<ureq::Body>;

const SCOPE: &str = "https://www.googleapis.com/auth/drive";
/// Only what the app put there or the user picked for it. Google asks for no review of apps that
/// stay within this, and sets no limit on how many people may use them.
const SCOPE_CHOSEN: &str = "https://www.googleapis.com/auth/drive.file";
const FOLDER: &str = "application/vnd.google-apps.folder";
const SHORTCUT: &str = "application/vnd.google-apps.shortcut";
const FIELDS: &str = "nextPageToken,files(id,name,mimeType,size,parents,modifiedTime,createdTime,webViewLink,shortcutDetails(targetId,targetMimeType))";
/// Files go up in pieces of this size (Google wants multiples of 256 KB).
const PIECE: u64 = 16 << 20;
/// How long a listing is trusted when looking for what a new file would replace.
const FRESH: Duration = Duration::from_secs(60);

/// Views at the top of the account that are not folders in it.
const SHARED: &str = "Shared with me";
const DRIVES: &str = "Shared drives";

/// Where Google answers. Tests name a stand-in on this Mac instead.
#[derive(Clone)]
struct Hosts {
    api: String,
    token: String,
    auth: String,
    revoke: String,
}

impl Hosts {
    /// Only an address on this Mac can take Google's place: the keys go nowhere else.
    fn new(stand_in: &str) -> Hosts {
        let s = stand_in.trim().trim_end_matches('/');
        let local = s.strip_prefix("http://127.0.0.1:").is_some_and(|port| !port.is_empty() && port.bytes().all(|b| b.is_ascii_digit()));
        if local {
            Hosts { api: s.into(), token: format!("{s}/token"), auth: format!("{s}/auth"), revoke: format!("{s}/revoke") }
        } else {
            Hosts {
                api: "https://www.googleapis.com".into(),
                token: "https://oauth2.googleapis.com/token".into(),
                auth: "https://accounts.google.com/o/oauth2/v2/auth".into(),
                revoke: "https://oauth2.googleapis.com/revoke".into(),
            }
        }
    }
}

/// An agent that hands every answer back as it came: Google says "308,
/// go on" between the pieces of an upload, which is not a redirect.
fn plain_agent() -> ureq::Agent {
    super::agent_with(0)
}

fn form(fields: &[(&str, &str)]) -> String {
    fields.iter().map(|(k, v)| format!("{k}={}", encode(v, false))).collect::<Vec<_>>().join("&")
}

fn body_text(response: &mut Response) -> String {
    response.body_mut().with_config().limit(64 << 20).read_to_string().unwrap_or_default()
}

fn text<'a>(v: &'a Value, key: &str) -> &'a str {
    v[key].as_str().unwrap_or("")
}

fn is_ok(response: &Response) -> bool {
    response.status().is_success()
}

/// Google's reason for saying no ("rateLimitExceeded", …) and its own words.
fn reason(body: &str) -> (String, String) {
    let v: Value = serde_json::from_str(body).unwrap_or(Value::Null);
    let e = &v["error"];
    (text(&e["errors"][0], "reason").to_string(), text(e, "message").to_string())
}

fn failure(status: u16, body: &str) -> CloudError {
    let (why, words) = reason(body);
    match why.as_str() {
        "accessNotConfigured" => CloudError::Denied("The Google Drive API is not switched on for this client ID yet. Switch it on in Google Cloud, wait a minute, and try again.".into()),
        "storageQuotaExceeded" | "teamDriveFileLimitExceeded" => CloudError::Other("This Google storage is full.".into()),
        "exportSizeLimitExceeded" => CloudError::Other("This document is too big for Google to convert. Open it in the browser and download it there.".into()),
        "cannotDownloadFile" => CloudError::Denied("Its owner does not allow downloads.".into()),
        "cannotDownloadAbusiveFile" => CloudError::Denied("Google marked this file as harmful and does not hand it out.".into()),
        "insufficientPermissions" => CloudError::Denied("Google did not give access to Drive. Sign in again and allow it.".into()),
        _ => match status {
            401 => CloudError::Denied(SIGN_IN_AGAIN.into()),
            403 => CloudError::Denied("You do not have permission to do this in Google Drive.".into()),
            404 => CloudError::NotFound("This is no longer in Google Drive.".into()),
            429 => CloudError::Other("Google is asking for a pause. Try again in a minute.".into()),
            _ if words.is_empty() => CloudError::Other(format!("Google answered with error {status}.")),
            _ => CloudError::Other(format!("Google: {words}")),
        },
    }
}

const SIGN_IN_AGAIN: &str = "Google wants you to sign in again. Use “Sign In Again…” in the account’s menu.";

fn token_failure(status: u16, body: &str) -> CloudError {
    let v: Value = serde_json::from_str(body).unwrap_or(Value::Null);
    match text(&v, "error") {
        "invalid_grant" => CloudError::Denied(SIGN_IN_AGAIN.into()),
        "invalid_client" | "unauthorized_client" => CloudError::Denied("Google does not accept this client ID and secret. Copy both again.".into()),
        "" => CloudError::Other(format!("Google’s sign-in answered with error {status}.")),
        other => {
            let words = text(&v, "error_description");
            CloudError::Other(format!("Google’s sign-in said: {}", if words.is_empty() { other } else { words }))
        }
    }
}

/// The client secret and the lasting key, kept as one Keychain entry, with a third line if the
/// key only opens chosen files.
fn pack(secret: &str, refresh: &str, chosen_only: bool) -> String {
    format!("{secret}\n{refresh}{}", if chosen_only { "\nchosen" } else { "" })
}

fn unpack(packed: &str) -> (&str, &str, bool) {
    let mut lines = packed.split('\n');
    let (secret, refresh) = (lines.next().unwrap_or(""), lines.next().unwrap_or(""));
    (secret, refresh, lines.next() == Some("chosen"))
}

/// What Google calls a kind of its own documents, and the ordinary file it can turn one into.
fn online_kind(mime: &str) -> Option<(&'static str, Option<(&'static str, &'static str)>)> {
    let own = mime.strip_prefix("application/vnd.google-apps.")?;
    Some(match own {
        "folder" | "shortcut" => return None,
        "document" => ("Google Doc", Some(("docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document"))),
        "spreadsheet" => ("Google Sheet", Some(("xlsx", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"))),
        "presentation" => ("Google Slides", Some(("pptx", "application/vnd.openxmlformats-officedocument.presentationml.presentation"))),
        "drawing" => ("Google Drawing", Some(("png", "image/png"))),
        "form" => ("Google Form", None),
        "site" => ("Google Site", None),
        "map" => ("Google Map", None),
        "script" => ("Apps Script", None),
        _ => ("Google file", None),
    })
}

/// Something in the account, behind the path it is shown at.
#[derive(Debug, Clone, PartialEq)]
struct Node {
    /// The item itself: what is renamed, moved and deleted.
    id: String,
    /// What it leads to (another id for a shortcut): what is opened and read.
    target: String,
    mime: String,
    link: String,
}

impl Node {
    fn top() -> Node {
        Node { id: "root".into(), target: "root".into(), mime: FOLDER.into(), link: "https://drive.google.com/drive/my-drive".into() }
    }
    fn view(name: &str) -> Node {
        Node { id: String::new(), target: name.into(), mime: FOLDER.into(), link: String::new() }
    }
    fn is_folder(&self) -> bool {
        self.mime == FOLDER
    }
    /// "Shared with me", "Shared drives": a view, not a place things can be put.
    fn is_view(&self) -> bool {
        self.id.is_empty()
    }
}

#[derive(Default)]
struct Known {
    nodes: HashMap<String, Node>,
    listed: HashMap<String, Instant>,
}

impl Known {
    /// Forgets `path` and everything under it.
    fn forget(&mut self, path: &str) {
        let under = format!("{path}/");
        self.nodes.retain(|p, _| p != path && !p.starts_with(&under));
        self.listed.retain(|p, _| p != path && !p.starts_with(&under));
    }
}

/// What fills a Google account, in bytes.
#[derive(Debug, Clone, PartialEq)]
pub struct Space {
    pub used: u64,
    /// None: no limit of its own (some company accounts).
    pub limit: Option<u64>,
    /// Everything in Drive, its Trash included.
    pub drive: u64,
    pub trash: u64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Big {
    pub id: String,
    pub name: String,
    pub bytes: u64,
    pub modified: i64,
    pub link: String,
}

pub struct GDrive {
    hosts: Hosts,
    id: String,
    secret: String,
    refresh: String,
    chosen_only: bool,
    agent: ureq::Agent,
    pieces: ureq::Agent,
    token: Mutex<Option<(String, Instant)>>,
    known: Mutex<Known>,
}

fn split(path: &str) -> (&str, &str) {
    path.rsplit_once('/').unwrap_or(("", path))
}

fn join(folder: &str, name: &str) -> String {
    if folder.is_empty() { name.to_string() } else { format!("{folder}/{name}") }
}

/// A name as it is shown and kept on disk. Names in Drive are free text, and other people
/// choose them: none may lead out of the folder it is in.
fn shown(name: &str) -> String {
    let clean: String = name.chars().map(|c| if c == '/' { ':' } else { c }).filter(|c| !c.is_control()).collect();
    match clean.as_str() {
        "" => "Untitled".into(),
        "." | ".." => clean.replace('.', "_"),
        _ => clean,
    }
}

/// "report.pdf", 2 → "report (2).pdf".
fn numbered(name: &str, n: usize) -> String {
    match name.rfind('.') {
        Some(i) if i > 0 && name.len() - i <= 8 => format!("{} ({n}){}", &name[..i], &name[i..]),
        _ => format!("{name} ({n})"),
    }
}

/// Gives every name in a folder a different one, in order; the first keeps its own.
fn distinct(names: Vec<String>, taken: &[&str]) -> Vec<String> {
    let mut used: HashSet<String> = taken.iter().map(|s| s.to_string()).collect();
    let first: Vec<bool> = names.iter().map(|n| used.insert(n.clone())).collect();
    names
        .into_iter()
        .zip(first)
        .map(|(name, first)| {
            if first {
                return name;
            }
            let free = (2..).map(|n| numbered(&name, n)).find(|c| !used.contains(c)).unwrap_or(name);
            used.insert(free.clone());
            free
        })
        .collect()
}

fn iso(seconds: i64) -> String {
    let (y, m, d) = civil(seconds.div_euclid(86_400));
    let s = seconds.rem_euclid(86_400);
    format!("{y:04}-{m:02}-{d:02}T{:02}:{:02}:{:02}.000Z", s / 3600, s / 60 % 60, s % 60)
}

/// One piece of a file on its way up. Bytes sent a second time (after a
/// broken connection) are not counted a second time.
struct Piece<'a> {
    file: io::Take<fs::File>,
    at: u64,
    counted: &'a mut u64,
    control: &'a Control,
    progress: &'a (dyn Fn(u64) + Sync),
}

impl Read for Piece<'_> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if !self.control.carry_on() {
            return Err(io::Error::other("cancelled"));
        }
        let n = self.file.read(buf)?;
        self.at += n as u64;
        if self.at > *self.counted {
            (self.progress)(self.at - *self.counted);
            *self.counted = self.at;
        }
        Ok(n)
    }
}

impl GDrive {
    /// `packed` is what `SignIn::wait` handed back. `stand_in` is empty except in tests.
    pub fn new(stand_in: &str, client_id: &str, packed: &str) -> GDrive {
        let (secret, refresh, chosen_only) = unpack(packed);
        GDrive {
            hosts: Hosts::new(stand_in),
            id: client_id.trim().into(),
            secret: secret.into(),
            refresh: refresh.into(),
            chosen_only,
            agent: agent(),
            pieces: plain_agent(),
            token: Mutex::new(None),
            known: Mutex::new(Known::default()),
        }
    }

    // MARK: Asking

    fn token(&self) -> CloudResult<String> {
        let mut held = self.token.lock().unwrap();
        if let Some((token, _)) = held.as_ref().filter(|(_, until)| *until > Instant::now()) {
            return Ok(token.clone());
        }
        if self.refresh.is_empty() {
            return Err(CloudError::Denied(SIGN_IN_AGAIN.into()));
        }
        let fields = form(&[("client_id", &self.id), ("client_secret", &self.secret), ("refresh_token", &self.refresh), ("grant_type", "refresh_token")]);
        let v = ask_token(&self.agent, &self.hosts.token, &fields)?;
        let life = v["expires_in"].as_u64().unwrap_or(3600).saturating_sub(60);
        let token = text(&v, "access_token").to_string();
        *held = Some((token.clone(), Instant::now() + Duration::from_secs(life)));
        Ok(token)
    }

    /// One request, with the key renewed when it ran out and a pause when Google asks for one.
    fn call(&self, send: impl Fn(&str) -> Result<Response, ureq::Error>) -> CloudResult<Response> {
        let mut renewed = false;
        let mut pause = Duration::from_millis(500);
        loop {
            let token = self.token()?;
            let mut response = send(&format!("Bearer {token}")).map_err(net)?;
            if is_ok(&response) {
                return Ok(response);
            }
            let status = response.status().as_u16();
            let body = body_text(&mut response);
            if status == 401 && !renewed {
                renewed = true;
                *self.token.lock().unwrap() = None;
                continue;
            }
            let busy = matches!(status, 429 | 500 | 502 | 503 | 504) || (status == 403 && reason(&body).0.ends_with("ateLimitExceeded"));
            if busy && pause <= Duration::from_secs(8) {
                std::thread::sleep(pause);
                pause *= 2;
                continue;
            }
            return Err(failure(status, &body));
        }
    }

    fn json(&self, send: impl Fn(&str) -> Result<Response, ureq::Error>) -> CloudResult<Value> {
        let mut response = self.call(send)?;
        serde_json::from_str(&body_text(&mut response)).map_err(|_| CloudError::Other("Google’s answer was not understood.".into()))
    }

    fn get(&self, path_and_query: &str) -> CloudResult<Value> {
        let url = format!("{}/drive/v3/{path_and_query}", self.hosts.api);
        self.json(|auth| self.agent.get(&url).header("Authorization", auth).call())
    }

    fn patch(&self, id: &str, query: &str, body: &Value) -> CloudResult<Value> {
        let url = format!("{}/drive/v3/files/{id}?supportsAllDrives=true&fields=id{query}", self.hosts.api);
        let body = body.to_string();
        self.json(|auth| self.agent.patch(&url).header("Authorization", auth).header("Content-Type", "application/json").send(body.as_str()))
    }

    /// Who this account belongs to.
    pub fn email(&self) -> CloudResult<String> {
        Ok(text(&self.get("about?fields=user(emailAddress)")?["user"], "emailAddress").to_string())
    }

    /// Ends the app's access at Google's side.
    pub fn sign_out(&self) -> CloudResult<()> {
        let sent = self.agent.post(&self.hosts.revoke).header("Content-Type", "application/x-www-form-urlencoded").send(form(&[("token", &self.refresh)]).as_str());
        let mut response = sent.map_err(net)?;
        if is_ok(&response) { Ok(()) } else { Err(token_failure(response.status().as_u16(), &body_text(&mut response))) }
    }

    // MARK: Space

    /// What fills the Google account. Drive, Gmail and Photos share one allowance, free or paid.
    pub fn space(&self) -> CloudResult<Space> {
        let v = self.get("about?fields=storageQuota(limit,usage,usageInDrive,usageInDriveTrash)")?;
        let number = |key: &str| text(&v["storageQuota"], key).parse::<u64>().ok();
        let used = number("usage").ok_or_else(|| CloudError::Other("Google did not say how much is used.".into()))?;
        Ok(Space { used, limit: number("limit"), drive: number("usageInDrive").unwrap_or(0), trash: number("usageInDriveTrash").unwrap_or(0) })
    }

    /// The user's own files that take the most room, biggest first.
    pub fn biggest(&self, count: u32) -> CloudResult<Vec<Big>> {
        let q = encode("'me' in owners and trashed = false", false);
        let v = self.get(&format!("files?q={q}&orderBy={}&pageSize={}&fields=files(id,name,mimeType,quotaBytesUsed,modifiedTime,webViewLink)&supportsAllDrives=true&includeItemsFromAllDrives=true",
            encode("quotaBytesUsed desc", false), count.clamp(1, 1000)))?;
        let files = v["files"].as_array().cloned().unwrap_or_default();
        Ok(files.iter().filter_map(|f| {
            let bytes = text(f, "quotaBytesUsed").parse().ok().filter(|n| *n > 0)?;
            Some(Big { id: text(f, "id").into(), name: shown(text(f, "name")), bytes, modified: parse_iso(text(f, "modifiedTime")), link: text(f, "webViewLink").into() })
        }).collect())
    }

    /// Puts one of `biggest` in the Drive's Trash. It takes up room until the Trash is emptied.
    pub fn bin(&self, id: &str) -> CloudResult<()> {
        self.patch(&encode(id, false), "", &json!({ "trashed": true })).map(|_| ())
    }

    /// Deletes what is in the Drive's Trash for good.
    pub fn empty_trash(&self) -> CloudResult<()> {
        let url = format!("{}/drive/v3/files/trash", self.hosts.api);
        self.call(|auth| self.agent.delete(&url).header("Authorization", auth).call()).map(|_| ())
    }

    // MARK: Paths

    /// Every page of a file query.
    fn query(&self, q: &str) -> CloudResult<Vec<Value>> {
        let base = format!("files?q={}&pageSize=1000&fields={}&orderBy=createdTime&supportsAllDrives=true&includeItemsFromAllDrives=true", encode(q, false), encode(FIELDS, false));
        self.pages(&base, "files")
    }

    fn pages(&self, base: &str, list: &str) -> CloudResult<Vec<Value>> {
        let mut out = Vec::new();
        let mut next = String::new();
        loop {
            let mut v = self.get(&if next.is_empty() { base.to_string() } else { format!("{base}&pageToken={}", encode(&next, false)) })?;
            if let Value::Array(items) = v[list].take() {
                out.extend(items);
            }
            next = text(&v, "nextPageToken").to_string();
            if next.is_empty() {
                return Ok(out);
            }
        }
    }

    /// Lists `path`, whose node is known, and remembers what is in it.
    fn look(&self, path: &str, node: &Node) -> CloudResult<Vec<Entry>> {
        if !node.is_folder() {
            return Err(CloudError::Other("This is not a folder.".into()));
        }
        let mut views: Vec<&str> = Vec::new();
        let items = if node.is_view() && node.target == DRIVES {
            let mut drives = self.pages("drives?pageSize=100&fields=nextPageToken,drives(id,name)", "drives")?;
            for d in &mut drives {
                d["mimeType"] = FOLDER.into();
            }
            drives
        } else if node.is_view() {
            self.query("sharedWithMe = true and trashed = false")?
        } else if path.is_empty() && self.chosen_only {
            // What was picked can lie anywhere in the Drive, in folders this key does not open:
            // everything that is in no folder we can see is at the top here.
            let all = self.query("trashed = false")?;
            let ids: HashSet<String> = all.iter().map(|f| text(f, "id").to_string()).collect();
            all.into_iter().filter(|f| !f["parents"].as_array().is_some_and(|up| up.iter().any(|p| ids.contains(p.as_str().unwrap_or(""))))).collect()
        } else {
            if path.is_empty() {
                views.push(SHARED);
                // Only accounts of a company or school have these; not worth failing over.
                if self.get("drives?pageSize=1&fields=drives(id)").is_ok_and(|v| v["drives"].as_array().is_some_and(|d| !d.is_empty())) {
                    views.push(DRIVES);
                }
            }
            self.query(&format!("'{}' in parents and trashed = false", node.target))?
        };
        let names = distinct(items.iter().map(|f| shown(text(f, "name"))).collect(), &views);
        let mut found: Vec<(Entry, Node)> = views
            .iter()
            .map(|v| (Entry { name: v.to_string(), is_folder: true, size: 0, modified: 0, online: None }, Node::view(v)))
            .collect();
        for (f, name) in items.iter().zip(names) {
            let (id, mut target, mut mime) = (text(f, "id").to_string(), text(f, "id").to_string(), text(f, "mimeType").to_string());
            if mime == SHORTCUT {
                target = text(&f["shortcutDetails"], "targetId").to_string();
                mime = text(&f["shortcutDetails"], "targetMimeType").to_string();
            }
            let link = text(f, "webViewLink").to_string();
            let online = online_kind(&mime).map(|(kind, export)| Online { kind: kind.into(), link: link.clone(), saves_as: export.map(|(ext, _)| ext.into()) });
            let entry = Entry {
                name,
                is_folder: mime == FOLDER,
                // Google counts a size for its own documents too, but there is no file of that size.
                size: if online.is_some() { 0 } else { text(f, "size").parse().unwrap_or(0) },
                modified: parse_iso(text(f, "modifiedTime")),
                online,
            };
            found.push((entry, Node { id, target, mime, link }));
        }
        let mut known = self.known.lock().unwrap();
        // What went away, or is now something else, is forgotten with all that was under it.
        let now: HashMap<String, &Node> = found.iter().map(|(e, n)| (join(path, &e.name), n)).collect();
        let gone: Vec<String> = known.nodes.iter().filter(|(p, n)| split(p).0 == path && now.get(*p) != Some(n)).map(|(p, _)| p.clone()).collect();
        gone.iter().for_each(|p| known.forget(p));
        for (p, n) in now {
            known.nodes.insert(p, n.clone());
        }
        known.listed.insert(path.to_string(), Instant::now());
        drop(known);
        Ok(found.into_iter().map(|(e, _)| e).collect())
    }

    fn find(&self, path: &str) -> CloudResult<Node> {
        let path = path.trim_matches('/');
        if path.is_empty() {
            return Ok(Node::top());
        }
        if let Some(n) = self.known.lock().unwrap().nodes.get(path) {
            return Ok(n.clone());
        }
        let (folder, name) = split(path);
        let above = self.find(folder)?;
        self.look(folder, &above)?;
        self.known.lock().unwrap().nodes.get(path).cloned().ok_or_else(|| CloudError::NotFound(format!("“{name}” is no longer in Google Drive.")))
    }

    /// Does `work` with what is at `path`. If Google no longer knows it, the
    /// path is looked up afresh, once.
    fn with<T>(&self, path: &str, work: impl Fn(&Node) -> CloudResult<T>) -> CloudResult<T> {
        let path = path.trim_matches('/');
        match self.find(path).and_then(|n| work(&n)) {
            Err(CloudError::NotFound(_)) if !path.is_empty() => {
                let mut known = self.known.lock().unwrap();
                known.forget(path.split('/').next().unwrap_or(path));
                drop(known);
                self.find(path).and_then(|n| work(&n))
            }
            other => other,
        }
    }

    /// What is at `path` now, if anything: from a listing no older than a minute.
    fn existing(&self, path: &str) -> CloudResult<Option<Node>> {
        let (folder, _) = split(path);
        let fresh = self.known.lock().unwrap().listed.get(folder).is_some_and(|t| t.elapsed() < FRESH);
        if !fresh {
            self.with(folder, |n| self.look(folder, n).map(|_| ()))?;
        }
        Ok(self.known.lock().unwrap().nodes.get(path).cloned())
    }

    /// The folder at `path` that something is to be put in, made (with the ones above it) if it is
    /// not there. The views at the top are not places, but the folders in them are.
    fn place(&self, path: &str) -> CloudResult<Node> {
        if path.is_empty() {
            return Ok(Node::top());
        }
        let (above, name) = split(path);
        match self.existing(path) {
            Ok(Some(n)) if n.is_view() => Err(CloudError::Other(format!("“{}” is only a list. Open a folder in it, or one of your own.", n.target))),
            Ok(Some(n)) if n.is_folder() => Ok(n),
            Ok(Some(_)) => Err(CloudError::Other(format!("“{name}” is a file, not a folder."))),
            Ok(None) | Err(CloudError::NotFound(_)) => {
                let parent = self.place(above)?;
                self.create_folder(path, name, &parent)
            }
            Err(e) => Err(e),
        }
    }

    fn create_folder(&self, path: &str, name: &str, parent: &Node) -> CloudResult<Node> {
        let url = format!("{}/drive/v3/files?supportsAllDrives=true&fields=id,webViewLink", self.hosts.api);
        let body = json!({ "name": name, "mimeType": FOLDER, "parents": [parent.target] }).to_string();
        let v = self.json(|auth| self.agent.post(&url).header("Authorization", auth).header("Content-Type", "application/json").send(body.as_str()))?;
        let id = text(&v, "id").to_string();
        let node = Node { target: id.clone(), id, mime: FOLDER.into(), link: text(&v, "webViewLink").into() };
        let mut known = self.known.lock().unwrap();
        known.nodes.insert(path.to_string(), node.clone());
        known.listed.insert(path.to_string(), Instant::now()); // new, so known to be empty
        Ok(node)
    }

    // MARK: Sending

    /// How much of an upload has arrived: None when all of it has.
    fn arrived(&self, session: &str, size: u64) -> CloudResult<Option<u64>> {
        let mut response = self.pieces.put(session).header("Content-Range", format!("bytes */{size}")).header("Content-Length", "0").send_empty().map_err(net)?;
        match response.status().as_u16() {
            200 | 201 => Ok(None),
            308 => Ok(Some(received(&response))),
            s => Err(failure(s, &body_text(&mut response))),
        }
    }

    fn send_pieces(&self, src: &Path, session: &str, size: u64, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> CloudResult<Value> {
        let io_err = |e: io::Error| CloudError::Other(format!("{}: {e}", src.display()));
        let mut at = 0u64;
        let mut counted = 0u64;
        let mut tries = 0;
        loop {
            let len = PIECE.min(size - at);
            let mut file = fs::File::open(src).map_err(io_err)?;
            file.seek(SeekFrom::Start(at)).map_err(io_err)?;
            let mut piece = Piece { file: file.take(len), at, counted: &mut counted, control, progress };
            let sent = self
                .pieces
                .put(session)
                .header("Content-Length", len.to_string())
                .header("Content-Range", format!("bytes {at}-{}/{size}", at + len - 1))
                .send(ureq::SendBody::from_reader(&mut piece));
            if control.is_cancelled() {
                let _ = self.pieces.delete(session).call(); // nothing half-sent is left waiting
                return Err(CloudError::Cancelled);
            }
            let problem = match sent {
                Ok(mut response) => match response.status().as_u16() {
                    200 | 201 => return serde_json::from_str(&body_text(&mut response)).map_err(|_| CloudError::Other("Google’s answer was not understood.".into())),
                    308 => {
                        let now = received(&response);
                        if now > at {
                            tries = 0;
                        }
                        at = now;
                        None
                    }
                    s if s >= 500 || s == 429 => Some(failure(s, &body_text(&mut response))),
                    s => return Err(failure(s, &body_text(&mut response))),
                },
                Err(e) => Some(net(e)),
            };
            tries += 1;
            if let Some(problem) = problem {
                if tries > 5 {
                    return Err(problem);
                }
                std::thread::sleep(Duration::from_millis(400 << tries));
                match self.arrived(session, size) {
                    Ok(Some(now)) => at = now,
                    // All of it arrived, only the answer was lost.
                    Ok(None) => return Ok(Value::Null),
                    Err(_) => {}
                }
            } else if tries > 5 {
                return Err(CloudError::Other("Google stopped taking the file.".into()));
            }
        }
    }
}

/// "bytes=0-42" → 43.
fn received(response: &Response) -> u64 {
    response.headers().get("Range").and_then(|r| r.to_str().ok()).and_then(|r| r.rsplit('-').next()?.trim().parse::<u64>().ok()).map_or(0, |last| last + 1)
}

fn ask_token(agent: &ureq::Agent, url: &str, fields: &str) -> CloudResult<Value> {
    let mut response = agent.post(url).header("Content-Type", "application/x-www-form-urlencoded").send(fields).map_err(net)?;
    let body = body_text(&mut response);
    if !is_ok(&response) {
        return Err(token_failure(response.status().as_u16(), &body));
    }
    let v: Value = serde_json::from_str(&body).unwrap_or(Value::Null);
    if text(&v, "access_token").is_empty() { Err(CloudError::Other("Google’s sign-in gave no key.".into())) } else { Ok(v) }
}

impl Client for GDrive {
    fn list(&self, path: &str) -> CloudResult<Vec<Entry>> {
        let path = path.trim_matches('/');
        self.with(path, |n| self.look(path, n))
    }

    fn download(&self, path: &str, dest: &Path, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> CloudResult<()> {
        if control.is_cancelled() {
            return Err(CloudError::Cancelled);
        }
        let response = self.with(path, |n| {
            let what = match online_kind(&n.mime) {
                Some((_, Some((_, mime)))) => format!("/export?mimeType={}", encode(mime, false)),
                Some((kind, None)) => return Err(CloudError::Other(format!("A {kind} can only be opened in the browser."))),
                None => "?alt=media&supportsAllDrives=true".into(),
            };
            let url = format!("{}/drive/v3/files/{}{what}", self.hosts.api, n.target);
            self.call(|auth| self.agent.get(&url).header("Authorization", auth).call())
        })?;
        save_body(response.into_body().into_reader(), dest, control, progress)
    }

    fn upload(&self, src: &Path, path: &str, control: &Control, progress: &(dyn Fn(u64) + Sync)) -> CloudResult<()> {
        if !control.carry_on() {
            return Err(CloudError::Cancelled);
        }
        let path = path.trim_matches('/');
        let (folder, name) = split(path);
        let meta = fs::metadata(src).map_err(|e| CloudError::Other(format!("{}: {e}", src.display())))?;
        let size = meta.len();
        let modified = meta.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0, |d| d.as_secs() as i64);
        let parent = self.place(folder)?;
        // An ordinary file of that name gets a new version (Google keeps the old one a while).
        // A folder or a Google document is never written over.
        let old = self.existing(path)?.filter(|n| !n.is_folder() && online_kind(&n.mime).is_none());
        let mut about = json!({ "modifiedTime": iso(modified) });
        if old.is_none() {
            about["name"] = name.into();
            about["parents"] = json!([parent.target]);
        }
        let about = about.to_string();
        let v = if size == 0 && old.is_none() {
            let url = format!("{}/drive/v3/files?supportsAllDrives=true&fields=id,mimeType,webViewLink", self.hosts.api);
            self.json(|auth| self.agent.post(&url).header("Authorization", auth).header("Content-Type", "application/json").send(about.as_str()))?
        } else if size == 0 {
            let url = format!("{}/upload/drive/v3/files/{}?uploadType=media&supportsAllDrives=true&fields=id,mimeType,webViewLink", self.hosts.api, old.as_ref().unwrap().target);
            self.json(|auth| self.agent.patch(&url).header("Authorization", auth).header("Content-Type", "application/octet-stream").send(""))?
        } else {
            let query = "uploadType=resumable&supportsAllDrives=true&fields=id,mimeType,webViewLink";
            let begin = |auth: &str| {
                let request = match &old {
                    Some(n) => self.agent.patch(format!("{}/upload/drive/v3/files/{}?{query}", self.hosts.api, n.target)),
                    None => self.agent.post(format!("{}/upload/drive/v3/files?{query}", self.hosts.api)),
                };
                request.header("Authorization", auth).header("Content-Type", "application/json; charset=UTF-8").header("X-Upload-Content-Length", size.to_string()).send(about.as_str())
            };
            let answer = self.call(begin)?;
            let session = answer.headers().get("Location").and_then(|l| l.to_str().ok()).unwrap_or("").to_string();
            if session.is_empty() {
                return Err(CloudError::Other("Google did not say where to send the file.".into()));
            }
            self.send_pieces(src, &session, size, control, progress)?
        };
        let mut known = self.known.lock().unwrap();
        match (old, text(&v, "id")) {
            (Some(_), _) => {}
            // The answer was lost on the way: look again next time.
            (None, "") => {
                known.listed.remove(folder);
            }
            (None, id) => {
                let node = Node { id: id.into(), target: id.into(), mime: text(&v, "mimeType").into(), link: text(&v, "webViewLink").into() };
                known.nodes.entry(path.to_string()).or_insert(node);
            }
        }
        Ok(())
    }

    /// Into the account's own Trash, where Google keeps it for 30 days.
    fn delete(&self, path: &str, _is_folder: bool) -> CloudResult<()> {
        let path = path.trim_matches('/');
        self.with(path, |n| {
            if path.is_empty() || n.is_view() || split(path).0 == DRIVES {
                return Err(CloudError::Other("This cannot be deleted here.".into()));
            }
            self.patch(&n.id, "", &json!({ "trashed": true })).map(|_| ())
        })?;
        self.known.lock().unwrap().forget(path);
        Ok(())
    }

    fn make_folder(&self, path: &str) -> CloudResult<()> {
        let path = path.trim_matches('/');
        let (above, name) = split(path);
        let parent = self.place(above)?;
        if self.existing(path)?.is_some() {
            return Err(CloudError::Other("Something with that name is already there.".into()));
        }
        self.create_folder(path, name, &parent).map(|_| ())
    }

    fn rename(&self, from: &str, to: &str, _is_folder: bool) -> CloudResult<()> {
        let (from, to) = (from.trim_matches('/'), to.trim_matches('/'));
        let ((old_folder, _), (new_folder, name)) = (split(from), split(to));
        if self.existing(to)?.is_some() {
            return Err(CloudError::Other("Something with that name is already there.".into()));
        }
        let mut query = String::new();
        if old_folder != new_folder {
            query = format!("&addParents={}&removeParents={}", self.place(new_folder)?.target, self.place(old_folder)?.target);
        }
        self.with(from, |n| {
            if n.is_view() || old_folder == DRIVES {
                return Err(CloudError::Other("This cannot be renamed here.".into()));
            }
            self.patch(&n.id, &query, &json!({ "name": name })).map(|_| ())
        })?;
        let mut known = self.known.lock().unwrap();
        known.forget(from);
        known.listed.remove(new_folder);
        Ok(())
    }

    /// The item's own address. It opens for whoever already has access: nothing is made public.
    fn share_link(&self, path: &str, _seconds: u32) -> CloudResult<Option<String>> {
        self.with(path, |n| Ok(Some(n.link.clone()).filter(|l| !l.is_empty())))
    }

    /// What the whole Google account holds (Gmail and Photos count too), against what it may.
    fn usage(&self, _path: &str) -> CloudResult<Usage> {
        let s = self.space()?;
        Ok(Usage { used: s.used, available: s.limit.map(|l| l.saturating_sub(s.used)), objects: 0, partial: false })
    }
}

// MARK: Signing in

/// A sign-in under way: the page to open in the browser, and a door on this Mac that Google
/// sends the browser back to.
pub struct SignIn {
    hosts: Hosts,
    stand_in: String,
    door: TcpListener,
    back: String,
    id: String,
    secret: String,
    verifier: String,
    state: String,
    chosen_only: bool,
    /// Google shows this account's files to pick from.
    pick_from: Option<String>,
    stopped: AtomicBool,
}

/// What a finished sign-in hands back.
pub struct Grant {
    /// For `GDrive::new`, and for the Keychain.
    pub packed: String,
    pub email: String,
}

fn random() -> CloudResult<String> {
    let mut bytes = [0u8; 32];
    fs::File::open("/dev/urandom").and_then(|mut f| f.read_exact(&mut bytes)).map_err(|e| CloudError::Other(e.to_string()))?;
    Ok(url64(&bytes))
}

fn url64(bytes: &[u8]) -> String {
    super::webdav::base64(bytes).trim_end_matches('=').replace('+', "-").replace('/', "_")
}

impl SignIn {
    /// `chosen_only`: ask for the files the user picks and the app adds, not for the whole Drive.
    /// `pick_from`: let the user pick such files now, in this account (its address).
    pub fn start(stand_in: &str, client_id: &str, client_secret: &str, chosen_only: bool, pick_from: Option<&str>) -> CloudResult<SignIn> {
        let door = TcpListener::bind("127.0.0.1:0").and_then(|d| d.set_nonblocking(true).map(|_| d));
        let door = door.map_err(|e| CloudError::Other(format!("This Mac could not wait for Google’s answer: {e}")))?;
        let port = door.local_addr().map_err(|e| CloudError::Other(e.to_string()))?.port();
        Ok(SignIn {
            hosts: Hosts::new(stand_in),
            stand_in: stand_in.into(),
            door,
            back: format!("http://127.0.0.1:{port}"),
            id: client_id.trim().into(),
            secret: client_secret.trim().into(),
            verifier: random()?,
            state: random()?,
            chosen_only,
            pick_from: pick_from.map(Into::into),
            stopped: AtomicBool::new(false),
        })
    }

    /// The page to open in the browser.
    pub fn url(&self) -> String {
        let challenge = url64(&Sha256::digest(self.verifier.as_bytes()));
        let mut fields = vec![
            ("client_id", self.id.as_str()), ("redirect_uri", &self.back), ("response_type", "code"), ("scope", self.scope()), ("code_challenge", &challenge),
            ("code_challenge_method", "S256"), ("state", &self.state), ("access_type", "offline"),
        ];
        match &self.pick_from {
            Some(email) => fields.extend([("prompt", "consent"), ("trigger_onepick", "true"), ("allow_multiple", "true"), ("allow_folder_selection", "true"), ("login_hint", email)]),
            None => fields.push(("prompt", "consent select_account")),
        }
        let fields = form(&fields);
        format!("{}?{fields}", self.hosts.auth)
    }

    fn scope(&self) -> &'static str {
        if self.chosen_only { SCOPE_CHOSEN } else { SCOPE }
    }

    pub fn cancel(&self) {
        self.stopped.store(true, Ordering::Relaxed);
    }

    /// Waits until the browser comes back, then collects the key.
    pub fn wait(&self, limit: Duration) -> CloudResult<Grant> {
        let code = self.answer(limit)?;
        let fields = form(&[
            ("client_id", &self.id), ("client_secret", &self.secret), ("code", &code), ("code_verifier", &self.verifier),
            ("grant_type", "authorization_code"), ("redirect_uri", &self.back),
        ]);
        let v = ask_token(&agent(), &self.hosts.token, &fields)?;
        if !text(&v, "scope").split(' ').any(|s| s == self.scope()) {
            return Err(CloudError::Denied("Google did not give access to Drive. Sign in again and allow it.".into()));
        }
        let refresh = text(&v, "refresh_token");
        if refresh.is_empty() {
            return Err(CloudError::Other("Google gave no lasting key. Try again.".into()));
        }
        let packed = pack(&self.secret, refresh, self.chosen_only);
        // Only for show: signing in has worked by now, even if the Drive API is not switched on yet.
        let email = GDrive::new(&self.stand_in, &self.id, &packed).email().unwrap_or_default();
        Ok(Grant { packed, email })
    }

    fn answer(&self, limit: Duration) -> CloudResult<String> {
        let until = Instant::now() + limit;
        loop {
            if self.stopped.load(Ordering::Relaxed) {
                return Err(CloudError::Cancelled);
            }
            if Instant::now() > until {
                return Err(CloudError::Other("Nobody signed in, so FiloFinder stopped waiting.".into()));
            }
            let Ok((mut stream, _)) = self.door.accept() else {
                std::thread::sleep(Duration::from_millis(80));
                continue;
            };
            let _ = stream.set_nonblocking(false);
            let _ = stream.set_read_timeout(Some(Duration::from_secs(1)));
            let mut raw = Vec::new();
            let mut buf = [0u8; 4096];
            // Browsers also knock without asking for anything: that is not the answer.
            while !raw.windows(4).any(|w| w == b"\r\n\r\n") && raw.len() < 32_768 {
                match stream.read(&mut buf) {
                    Ok(n) if n > 0 => raw.extend_from_slice(&buf[..n]),
                    _ => break,
                }
            }
            let head = String::from_utf8_lossy(&raw);
            let target = head.split_whitespace().nth(1).unwrap_or("");
            let query = target.split_once('?').map_or("", |(_, q)| q);
            let field = |name: &str| query.split('&').filter_map(|p| p.split_once('=')).find(|(k, _)| *k == name).map(|(_, v)| decode(&v.replace('+', " ")));
            // Only the page this sign-in opened knows `state`; anything else is turned away.
            if field("state").as_deref() != Some(self.state.as_str()) {
                reply(&mut stream, "404 Not Found", "Nothing here", "");
                continue;
            }
            if let Some(code) = field("code") {
                reply(&mut stream, "200 OK", "Google Drive is connected", "You can close this tab and go back to FiloFinder.");
                return Ok(code);
            }
            reply(&mut stream, "200 OK", "Not connected", "You can close this tab.");
            return Err(match field("error").as_deref() {
                Some("access_denied") | None => CloudError::Cancelled,
                Some(other) => CloudError::Other(format!("Google’s sign-in said: {other}")),
            });
        }
    }
}

fn reply(stream: &mut impl Write, status: &str, title: &str, words: &str) {
    let page = format!(
        "<!doctype html><html lang=en><meta charset=utf-8><meta name=color-scheme content=\"light dark\"><title>{title}</title>\
         <body style=\"font:16px -apple-system,sans-serif;display:grid;place-content:center;min-height:90vh;text-align:center\"><h1 style=\"font-size:22px\">{title}</h1><p>{words}</p>"
    );
    let _ = write!(stream, "HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{page}", page.len());
    let _ = stream.flush();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_are_safe_and_distinct() {
        assert_eq!(shown("a/b"), "a:b");
        assert_eq!(shown(".."), "__");
        assert_eq!(shown("../../etc"), "..:..:etc");
        assert_eq!(shown("x\n\0"), "x");
        assert_eq!(shown(""), "Untitled");
        let d = |names: &[&str], taken: &[&str]| distinct(names.iter().map(|s| s.to_string()).collect(), taken);
        assert_eq!(d(&["a.pdf", "a.pdf", "a (2).pdf", "a.pdf"], &[]), ["a.pdf", "a (3).pdf", "a (2).pdf", "a (4).pdf"]);
        assert_eq!(d(&["Shared with me", "Trip", "Trip"], &["Shared with me"]), ["Shared with me (2)", "Trip", "Trip (2)"]);
        assert_eq!(numbered(".hidden", 2), ".hidden (2)");
    }

    #[test]
    fn dates_go_back_and_forth() {
        assert_eq!(iso(1_369_353_600), "2013-05-24T00:00:00.000Z");
        assert_eq!(parse_iso(&iso(1_798_502_399)), 1_798_502_399);
    }

    #[test]
    fn keys_go_only_to_google_or_this_mac() {
        assert_eq!(Hosts::new("").token, "https://oauth2.googleapis.com/token");
        assert_eq!(Hosts::new("https://evil.example").token, "https://oauth2.googleapis.com/token");
        assert_eq!(Hosts::new("http://127.0.0.1:80@evil.example").token, "https://oauth2.googleapis.com/token");
        assert_eq!(Hosts::new("http://127.0.0.1:18792").token, "http://127.0.0.1:18792/token");
    }

    #[test]
    fn the_challenge_matches_the_standard() {
        // RFC 7636, appendix B.
        assert_eq!(url64(&Sha256::digest(b"dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM");
    }
}
