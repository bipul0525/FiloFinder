//! Searching the index: a scan of the names blob for the most selective
//! word, then filters and ranking on the few entries that matched.

use std::collections::HashSet;
use std::time::Instant;

use rayon::prelude::*;

use super::format::*;
use super::volume::{DirRef, Volume};

#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub enum Sort {
    #[default]
    Relevance,
    Name,
    Size,
    Date,
}

#[derive(Clone, Debug, Default)]
pub struct Query {
    /// Words that must all appear: the last one in the name, the others in
    /// the name or in the name of a folder above.
    pub text: String,
    pub folders_only: bool,
    pub files_only: bool,
    /// Any of these kinds (see `format::class`); empty = all.
    pub classes: Vec<u8>,
    /// Any of these extensions, lower case, without the dot.
    pub exts: Vec<String>,
    pub min_size: u64,
    /// 0 = no upper limit.
    pub max_size: u64,
    /// Modified at or after / before (Unix seconds; 0 = no limit).
    pub after: u32,
    pub before: u32,
    /// Only inside this folder (absolute path); empty = everywhere.
    pub under: String,
    /// Only these volumes (ids); empty = all.
    pub volumes: Vec<String>,
    /// Leave out what is inside packages and hidden folders.
    pub skip_buried: bool,
    pub sort: Sort,
    pub limit: u32,
    /// Folders the user opened recently: ranked first.
    pub boost: Vec<String>,
    pub home: String,
    pub now: u32,
}

#[derive(Clone, Copy)]
pub enum Loc {
    Base(u32),
    Extra(u32),
}

#[derive(Clone, Copy)]
struct Hit {
    volume: u32,
    loc: Loc,
    score: i32,
}

#[derive(Clone, Debug, Default)]
pub struct Row {
    pub name: String,
    /// Absolute path of the folder it is in.
    pub parent: String,
    /// Files: bytes. Folders: bytes of everything inside.
    pub size: u64,
    pub modified: u32,
    pub flags: u8,
    pub class: u8,
    pub volume_id: String,
    pub online: bool,
}

#[derive(Default)]
pub struct Results {
    pub rows: Vec<Row>,
    /// How many items matched (rows holds the best `limit`).
    pub total: u64,
    pub micros: u64,
    /// Nothing contained the text, so near matches are shown.
    pub fuzzy: bool,
}

const JUNK_DIRS: &[&str] = &[
    "node_modules", ".git", "target", "build", "dist", "DerivedData", "Caches", "Cache", "vendor", "Pods", ".cache", "site-packages",
    "__pycache__", ".venv", "venv", ".next", ".gradle", ".cargo", ".npm", ".Trash", "tmp",
];

fn lower(b: u8) -> u8 {
    if b.is_ascii_uppercase() { b | 0x20 } else { b }
}

/// Case-insensitive (ASCII) search for `needle` (already lower case).
fn find_ci(hay: &[u8], needle: &[u8]) -> Option<usize> {
    if needle.is_empty() {
        return Some(0);
    }
    if hay.len() < needle.len() {
        return None;
    }
    let first = needle[0];
    let (a, b) = (first, first.to_ascii_uppercase());
    let last_start = hay.len() - needle.len();
    let mut from = 0;
    while from <= last_start {
        let i = from + memchr::memchr2(a, b, &hay[from..=last_start])?;
        if hay[i + 1..i + needle.len()].iter().zip(&needle[1..]).all(|(h, n)| lower(*h) == *n) {
            return Some(i);
        }
        from = i + 1;
    }
    None
}

/// How well `needle` matches at `pos` in `name`.
fn quality(name: &[u8], needle: &[u8], pos: usize) -> i32 {
    if pos == 0 {
        if name.len() == needle.len() {
            return 1000;
        }
        // "report" against "report.pdf": the whole name before the extension.
        if name.get(needle.len()) == Some(&b'.') && !name[needle.len() + 1..].contains(&b'.') {
            return 950;
        }
        return 700;
    }
    let prev = name[pos - 1];
    let here = name[pos];
    let boundary = matches!(prev, b' ' | b'_' | b'-' | b'.' | b'(' | b'[') || (prev.is_ascii_lowercase() && here.is_ascii_uppercase());
    if boundary { 500 } else { 300 }
}

/// Subsequence match ("fifi" in "FiloFinder"): returns a small score, higher
/// when the letters are closer together.
fn fuzzy(name: &[u8], needle: &[u8]) -> Option<i32> {
    let mut gaps = 0i32;
    let mut i = 0usize;
    let mut last = None::<usize>;
    for &n in needle {
        loop {
            let b = *name.get(i)?;
            i += 1;
            if lower(b) == n {
                break;
            }
        }
        if let Some(l) = last {
            gaps += (i - 1 - l - 1) as i32;
        }
        last = Some(i - 1);
    }
    // Letters scattered across a long name are a coincidence, not a match.
    if gaps > 2 * needle.len() as i32 {
        return None;
    }
    Some(200 - gaps * 8 - (name.len() as i32 / 4))
}

struct Prepared<'a> {
    q: &'a Query,
    tokens: Vec<Vec<u8>>,
    /// Index of the token scanned for (the last one typed).
    primary: usize,
}

struct VolumeScope {
    under: Option<DirRef>,
    home: Option<u32>,
}

impl Prepared<'_> {
    fn passes(&self, flags: u8, class: u8, size: u64, mtime: u32, name: &str) -> bool {
        let q = self.q;
        let is_dir = flags & F_DIR != 0;
        if q.skip_buried && flags & F_BURIED != 0 {
            return false;
        }
        if q.folders_only && (!is_dir || flags & F_PACKAGE != 0) {
            return false;
        }
        if q.files_only && is_dir && flags & F_PACKAGE == 0 {
            return false;
        }
        if !q.classes.is_empty() && !q.classes.contains(&class) {
            return false;
        }
        if !q.exts.is_empty() {
            let ext = name.rsplit_once('.').map(|(_, e)| e.to_ascii_lowercase()).unwrap_or_default();
            if !q.exts.iter().any(|x| *x == ext) {
                return false;
            }
        }
        if (q.min_size > 0 || q.max_size > 0) && is_dir {
            return false;
        }
        if size < q.min_size || (q.max_size > 0 && size > q.max_size) {
            return false;
        }
        if (q.after > 0 && mtime < q.after) || (q.before > 0 && mtime >= q.before) {
            return false;
        }
        true
    }

    /// Scores a name that passed the filters; `None` if a word is missing.
    /// `ancestors` walks the folder names above, nearest first.
    fn score(&self, name: &str, flags: u8, class: u8, mtime: u32, fuzzy_mode: bool, ancestors: &mut dyn FnMut(&mut dyn FnMut(&str) -> bool)) -> Option<i32> {
        let nb = name.as_bytes();
        let mut score = 0i32;
        let mut missing: Vec<&[u8]> = Vec::new();
        if fuzzy_mode {
            score = fuzzy(nb, &self.tokens[0])?;
        } else {
            for (i, t) in self.tokens.iter().enumerate() {
                match find_ci(nb, t) {
                    Some(pos) => {
                        let q = quality(nb, t, pos);
                        // The last word typed is the one being looked for.
                        score = score.max(if i + 1 == self.tokens.len() { q } else { q / 2 });
                    }
                    None if i + 1 == self.tokens.len() && self.tokens.len() > 1 => return None,
                    None => missing.push(t),
                }
            }
            if self.tokens.len() == 1 && !missing.is_empty() {
                return None;
            }
        }
        let mut depth = 0i32;
        let mut junk = false;
        ancestors(&mut |a: &str| {
            depth += 1;
            if !junk && (JUNK_DIRS.contains(&a) || a == "Library") {
                junk = true;
            }
            missing.retain(|t| find_ci(a.as_bytes(), t).is_none());
            true
        });
        if !missing.is_empty() {
            return None;
        }
        // Near matches are a guess; never guess among build output and app innards.
        if fuzzy_mode && (junk || flags & F_BURIED != 0) {
            return None;
        }
        if flags & F_DIR != 0 {
            score += if class == class::APP { 150 } else { 120 };
        }
        if flags & F_BURIED != 0 {
            score -= 700;
        }
        if flags & F_HIDDEN != 0 {
            score -= 150;
        }
        if junk {
            score -= 600;
        }
        if self.q.now > 0 && mtime > 0 {
            let age = self.q.now.saturating_sub(mtime);
            score += if age < 7 * 86_400 { 30 } else if age < 30 * 86_400 { 15 } else { 0 };
        }
        Some(score - depth * 4 - nb.len() as i32 / 4)
    }
}

fn search_volume(vi: u32, vol: &Volume, p: &Prepared, fuzzy_mode: bool) -> Vec<Hit> {
    let q = p.q;
    let scope = VolumeScope {
        under: if q.under.is_empty() { None } else { vol.resolve_dir(&q.under) },
        home: match vol.resolve_dir(&q.home) {
            Some(DirRef::Base(d)) if !q.home.is_empty() => Some(vol.base.dirs()[d as usize].entry),
            _ => None,
        },
    };
    if !q.under.is_empty() && scope.under.is_none() {
        return Vec::new();
    }
    let entries = vol.base.entries();
    let names = vol.base.names();

    let consider_base = |i: u32| -> Option<Hit> {
        if i == 0 || vol.is_dead(i) {
            return None;
        }
        let e = &entries[i as usize];
        let name = vol.base.name(e);
        let size = if e.flags & F_DIR != 0 { 0 } else { e.size };
        if !p.passes(e.flags, e.class, size, e.mtime, name) {
            return None;
        }
        if let Some(under) = scope.under
            && !vol.base_is_under(i, under)
        {
            return None;
        }
        let mut in_home = false;
        let mut score = if p.tokens.is_empty() {
            0
        } else {
            p.score(name, e.flags, e.class, e.mtime, fuzzy_mode, &mut |f| vol.walk_up_base(i, f))?
        };
        if let Some(home) = scope.home {
            let mut up = e.parent;
            while up != u32::MAX {
                if up == home {
                    in_home = true;
                    break;
                }
                up = entries[up as usize].parent;
            }
        }
        if in_home {
            score += 100;
        }
        Some(Hit { volume: vi, loc: Loc::Base(i), score })
    };

    let mut hits: Vec<Hit> = if p.tokens.is_empty() || fuzzy_mode {
        // Filters only (or near matches): every entry is a candidate.
        (1..entries.len() as u32).into_par_iter().filter_map(consider_base).collect()
    } else {
        let needle = &p.tokens[p.primary];
        let chunk = 1 << 20;
        let starts: Vec<usize> = (0..names.len()).step_by(chunk).collect();
        starts
            .par_iter()
            .flat_map_iter(|&start| {
                // Overlap so a match across the chunk border is not missed.
                let end = (start + chunk + needle.len() - 1).min(names.len());
                let hay = &names[start..end];
                let mut out = Vec::new();
                let mut from = 0;
                let mut last_entry = u32::MAX;
                while let Some(pos) = find_ci(&hay[from..], needle) {
                    let off = start + from + pos;
                    from += pos + 1;
                    if off >= start + chunk {
                        break; // belongs to the next chunk
                    }
                    let i = vol.base.entry_at_name_offset(off as u32);
                    if i == last_entry {
                        continue;
                    }
                    let e = &entries[i as usize];
                    // A hit that runs over the end of one name into the next is no match.
                    if off + needle.len() > e.name_off as usize + e.name_len as usize {
                        continue;
                    }
                    last_entry = i;
                    if let Some(h) = consider_base(i) {
                        out.push(h);
                    }
                }
                out
            })
            .collect()
    };

    // The overlay is small: look at each live entry.
    for (x, e) in vol.over.extra.iter().enumerate() {
        if e.dead {
            continue;
        }
        let name = vol.xname(e);
        let size = if e.flags & F_DIR != 0 { 0 } else { e.size };
        if !p.passes(e.flags, e.class, size, e.mtime, name) {
            continue;
        }
        if let Some(under) = scope.under
            && !vol.extra_is_under(x as u32, under)
        {
            continue;
        }
        let score = if p.tokens.is_empty() {
            Some(0)
        } else {
            p.score(name, e.flags, e.class, e.mtime, fuzzy_mode, &mut |f| vol.walk_up_extra(x as u32, f))
        };
        if let Some(score) = score {
            hits.push(Hit { volume: vi, loc: Loc::Extra(x as u32), score });
        }
    }
    hits
}

fn row(vol: &Volume, loc: Loc) -> Row {
    match loc {
        Loc::Base(i) => {
            let e = &vol.base.entries()[i as usize];
            let size = if e.flags & F_DIR != 0 { vol.totals(DirRef::Base(e.size as u32)).size } else { e.size };
            Row {
                name: vol.base.name(e).to_string(),
                parent: vol.base_parent_path(i),
                size,
                modified: e.mtime,
                flags: e.flags,
                class: e.class,
                volume_id: vol.id.clone(),
                online: vol.online,
            }
        }
        Loc::Extra(x) => {
            let e = &vol.over.extra[x as usize];
            let size = if e.flags & F_DIR != 0 { vol.totals(DirRef::Extra(e.size as u32)).size } else { e.size };
            Row {
                name: vol.xname(e).to_string(),
                parent: vol.extra_parent_path(x),
                size,
                modified: e.mtime,
                flags: e.flags,
                class: e.class,
                volume_id: vol.id.clone(),
                online: vol.online,
            }
        }
    }
}

pub fn search(volumes: &[Volume], q: &Query) -> Results {
    let started = Instant::now();
    let tokens: Vec<Vec<u8>> = q.text.split_whitespace().map(|t| t.to_lowercase().into_bytes()).collect();
    // The last word is the one that has to be in the name itself, so it
    // is the one scanned for; the others may be in a folder above.
    let primary = tokens.len().saturating_sub(1);
    let p = Prepared { q, tokens, primary };
    let has_filter = q.folders_only || q.files_only || !q.classes.is_empty() || !q.exts.is_empty() || q.min_size > 0 || q.max_size > 0 || q.after > 0 || q.before > 0;
    if p.tokens.is_empty() && !has_filter {
        return Results::default();
    }
    let wanted = |v: &Volume| q.volumes.is_empty() || q.volumes.iter().any(|id| *id == v.id);
    let run = |fuzzy_mode: bool| -> Vec<Hit> {
        volumes.iter().enumerate().filter(|(_, v)| wanted(v)).flat_map(|(i, v)| search_volume(i as u32, v, &p, fuzzy_mode)).collect()
    };
    let mut hits = run(false);
    let mut fuzzy_used = false;
    if hits.is_empty() && p.tokens.len() == 1 && p.tokens[0].len() >= 3 {
        hits = run(true);
        fuzzy_used = !hits.is_empty();
    }
    let total = hits.len() as u64;
    let limit = if q.limit == 0 { 500 } else { q.limit as usize };

    let key = |h: &Hit| -> (u64, u32) {
        let vol = &volumes[h.volume as usize];
        match h.loc {
            Loc::Base(i) => {
                let e = &vol.base.entries()[i as usize];
                (if e.flags & F_DIR != 0 { vol.totals(DirRef::Base(e.size as u32)).size } else { e.size }, e.mtime)
            }
            Loc::Extra(x) => {
                let e = &vol.over.extra[x as usize];
                (if e.flags & F_DIR != 0 { 0 } else { e.size }, e.mtime)
            }
        }
    };
    match q.sort {
        Sort::Relevance | Sort::Name => hits.par_sort_unstable_by(|a, b| b.score.cmp(&a.score)),
        Sort::Size => hits.par_sort_unstable_by_key(|h| std::cmp::Reverse(key(h).0)),
        Sort::Date => hits.par_sort_unstable_by_key(|h| std::cmp::Reverse(key(h).1)),
    }
    // Recently opened folders come first. Paths are only built for the best
    // few thousand, which is where a boost can change what is shown.
    if q.sort == Sort::Relevance && !q.boost.is_empty() {
        let boost: HashSet<&str> = q.boost.iter().map(String::as_str).collect();
        let head = hits.len().min(3000);
        for h in &mut hits[..head] {
            let r = row(&volumes[h.volume as usize], h.loc);
            let full = if r.parent == "/" { format!("/{}", r.name) } else { format!("{}/{}", r.parent, r.name) };
            if boost.contains(full.as_str()) {
                h.score += 400;
            } else if boost.contains(r.parent.as_str()) {
                h.score += 80;
            }
        }
        hits[..head].sort_by(|a, b| b.score.cmp(&a.score));
    }
    hits.truncate(limit);
    let mut rows: Vec<Row> = hits.iter().map(|h| row(&volumes[h.volume as usize], h.loc)).collect();
    if q.sort == Sort::Name {
        rows.sort_by(|a, b| crate::natural::natural_cmp(&a.name, &b.name));
    }
    Results { rows, total, micros: started.elapsed().as_micros() as u64, fuzzy: fuzzy_used }
}

// MARK: plain-language queries

/// A typed query, understood: what is left to match in names, plus filters.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Parsed {
    pub text: String,
    pub folders_only: bool,
    pub classes: Vec<u8>,
    pub exts: Vec<String>,
    pub min_size: u64,
    pub max_size: u64,
    pub after: u32,
    pub before: u32,
    /// A well-known folder named after "in" (absolute path), if any.
    pub under: String,
    /// Where it was downloaded from ("from whatsapp"), if asked.
    pub from: String,
    /// Short labels of the filters that were understood, for the UI.
    pub chips: Vec<String>,
}

fn kind_word(w: &str) -> Option<(Vec<u8>, Vec<&'static str>, bool, &'static str)> {
    // (classes, extensions, folders only, label)
    Some(match w {
        "pdf" | "pdfs" => (vec![], vec!["pdf"], false, "PDFs"),
        "image" | "images" | "photo" | "photos" | "picture" | "pictures" => (vec![class::IMAGE], vec![], false, "Images"),
        "video" | "videos" | "movie" | "movies" => (vec![class::VIDEO], vec![], false, "Videos"),
        "audio" | "music" | "song" | "songs" => (vec![class::AUDIO], vec![], false, "Audio"),
        "document" | "documents" | "doc" | "docs" => (vec![class::DOCUMENT], vec![], false, "Documents"),
        "archive" | "archives" | "zip" | "zips" => (vec![class::ARCHIVE], vec![], false, "Archives"),
        "installer" | "installers" | "dmg" | "dmgs" => (vec![class::INSTALLER], vec![], false, "Installers"),
        "app" | "apps" | "application" | "applications" => (vec![class::APP], vec![], false, "Apps"),
        "folder" | "folders" => (vec![], vec![], true, "Folders"),
        "code" => (vec![class::CODE], vec![], false, "Code"),
        _ => return None,
    })
}

fn size_value(number: &str, unit: &str) -> Option<u64> {
    let n: f64 = number.parse().ok()?;
    let mult = match unit {
        "b" | "bytes" => 1.0,
        "kb" | "k" => 1e3,
        "mb" | "m" => 1e6,
        "gb" | "g" => 1e9,
        "tb" | "t" => 1e12,
        _ => return None,
    };
    Some((n * mult) as u64)
}

/// "10mb" → ("10", "mb")
fn split_size(w: &str) -> (&str, &str) {
    let i = w.find(|c: char| c.is_ascii_alphabetic()).unwrap_or(w.len());
    (&w[..i], &w[i..])
}

/// Start of the local day containing `now`, given the zone offset in seconds.
fn day_start(now: u32, tz: i32) -> u32 {
    let local = now as i64 + tz as i64;
    (local - local.rem_euclid(86_400) - tz as i64) as u32
}

/// Understands filters typed in plain words or as `key:value`.
///
/// Plain words only count as filters when the query reads like a sentence
/// (it has a word such as "in", "from", "over", "this", "today"). A single
/// word like "photos" stays a name search.
pub fn parse(input: &str, home: &str, now: u32, tz_offset: i32) -> Parsed {
    let mut p = Parsed::default();
    let words: Vec<String> = input.split_whitespace().map(str::to_string).collect();
    let lowered: Vec<String> = words.iter().map(|w| w.to_lowercase()).collect();
    const MARKERS: &[&str] = &["in", "from", "over", "under", "larger", "bigger", "smaller", "than", "today", "yesterday", "this", "last", "older", "newer", "modified"];
    let sentence = lowered.iter().any(|w| MARKERS.contains(&w.as_str())) && lowered.len() >= 2;
    let today = day_start(now, tz_offset);
    let mut rest: Vec<&str> = Vec::new();
    let mut i = 0;
    while i < words.len() {
        let w = lowered[i].as_str();
        let next = lowered.get(i + 1).map(String::as_str);
        let next2 = lowered.get(i + 2).map(String::as_str);
        // key:value operators always work.
        if let Some((k, v)) = w.split_once(':')
            && !v.is_empty()
        {
            match k {
                "ext" => {
                    p.exts.push(v.trim_start_matches('.').to_string());
                    p.chips.push(format!(".{}", v.trim_start_matches('.')));
                }
                "kind" | "is" => {
                    if let Some((classes, exts, folders, label)) = kind_word(v) {
                        p.classes.extend(classes);
                        p.exts.extend(exts.iter().map(|e| e.to_string()));
                        p.folders_only |= folders;
                        p.chips.push(label.to_string());
                    }
                }
                "from" => {
                    p.from = words[i][5..].to_string();
                    p.chips.push(format!("From {}", p.from));
                }
                "size" => {
                    let (op, value) = if let Some(v) = v.strip_prefix('>') { ('>', v) } else if let Some(v) = v.strip_prefix('<') { ('<', v) } else { ('>', v) };
                    let (n, u) = split_size(value);
                    if let Some(bytes) = size_value(n, u) {
                        if op == '>' { p.min_size = bytes } else { p.max_size = bytes }
                        p.chips.push(format!("{} {} {}", if op == '>' { "Over" } else { "Under" }, n, u.to_uppercase()));
                    }
                }
                _ => rest.push(&words[i]),
            }
            i += 1;
            continue;
        }
        if !sentence {
            rest.push(&words[i]);
            i += 1;
            continue;
        }
        if let Some((classes, exts, folders, label)) = kind_word(w) {
            p.classes.extend(classes);
            p.exts.extend(exts.iter().map(|e| e.to_string()));
            p.folders_only |= folders;
            p.chips.push(label.to_string());
            i += 1;
            continue;
        }
        match (w, next, next2) {
            ("today", ..) => {
                p.after = today;
                p.chips.push("Today".into());
                i += 1;
            }
            ("yesterday", ..) => {
                p.after = today - 86_400;
                p.before = today;
                p.chips.push("Yesterday".into());
                i += 1;
            }
            ("this" | "last", Some(unit @ ("week" | "month" | "year")), _) => {
                let days = match unit {
                    "week" => 7,
                    "month" => 30,
                    _ => 365,
                };
                if w == "this" {
                    p.after = today - (days - 1) * 86_400;
                } else {
                    p.after = today - (2 * days - 1) * 86_400;
                    p.before = today - (days - 1) * 86_400;
                }
                p.chips.push(format!("{} {unit}", if w == "this" { "This" } else { "Last" }));
                i += 2;
            }
            ("older", Some("than"), Some(n)) if n.parse::<u32>().is_ok() => {
                let unit = lowered.get(i + 3).map(String::as_str).unwrap_or("days");
                let days = n.parse::<u32>().unwrap()
                    * match unit.trim_end_matches('s') {
                        "week" => 7,
                        "month" => 30,
                        "year" => 365,
                        _ => 1,
                    };
                p.before = today.saturating_sub(days * 86_400);
                p.chips.push(format!("Older than {n} {unit}"));
                i += 4;
            }
            ("over" | "under", Some(v), _) | ("larger" | "bigger" | "smaller", Some("than"), Some(v)) => {
                let consumed = if matches!(w, "over" | "under") { 2 } else { 3 };
                let (n, mut u) = split_size(v);
                let mut used = consumed;
                if u.is_empty() {
                    u = lowered.get(i + consumed).map(String::as_str).unwrap_or("");
                    used += 1;
                }
                match size_value(n, u) {
                    Some(bytes) => {
                        let less = matches!(w, "under" | "smaller");
                        if less { p.max_size = bytes } else { p.min_size = bytes }
                        p.chips.push(format!("{} {} {}", if less { "Under" } else { "Over" }, n, u.to_uppercase()));
                        i += used;
                    }
                    None => {
                        rest.push(&words[i]);
                        i += 1;
                    }
                }
            }
            ("in", Some(place), _) => {
                let known = ["downloads", "desktop", "documents", "pictures", "movies", "music", "applications"];
                if known.contains(&place) {
                    let proper = format!("{}{}", &place[..1].to_uppercase(), &place[1..]);
                    p.under = if place == "applications" { "/Applications".into() } else { format!("{home}/{proper}") };
                    p.chips.push(format!("In {proper}"));
                } else {
                    // Any other folder name: must appear somewhere in the path.
                    rest.insert(0, &words[i + 1]);
                }
                i += 2;
            }
            ("from", Some(y), _) if y.len() == 4 && y.parse::<u32>().is_ok_and(|y| (1990..2100).contains(&y)) => {
                // "from 2024": that calendar year (approximate to the day in UTC).
                let y: i64 = y.parse().unwrap();
                let days = |y: i64| (y - 1970) * 365 + (y - 1969) / 4 - (y - 1901) / 100 + (y - 1601) / 400;
                p.after = (days(y) * 86_400) as u32;
                p.before = (days(y + 1) * 86_400) as u32;
                p.chips.push(format!("From {y}"));
                i += 2;
            }
            ("from", Some("this" | "last" | "today" | "yesterday"), _) | ("modified", ..) => i += 1,
            ("from", Some(_), _) => {
                p.from = words[i + 1].clone();
                p.chips.push(format!("From {}", p.from));
                i += 2;
            }
            _ => {
                rest.push(&words[i]);
                i += 1;
            }
        }
    }
    p.text = rest.join(" ");
    p
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn case_insensitive_find_and_quality() {
        assert_eq!(find_ci(b"My Report.PDF", b"report"), Some(3));
        assert_eq!(find_ci(b"abc", b"abcd"), None);
        assert_eq!(find_ci(b"aab", b"ab"), Some(1));
        assert_eq!(quality(b"report", b"report", 0), 1000);
        assert_eq!(quality(b"report.pdf", b"report", 0), 950);
        assert_eq!(quality(b"reporting.pdf", b"report", 0), 700);
        assert_eq!(quality(b"my report.pdf", b"report", 3), 500);
        assert_eq!(quality(b"FiloFinder", b"finder", 4), 500);
        assert_eq!(quality(b"xreport", b"report", 1), 300);
        assert!(fuzzy(b"FiloFinder", b"fifi").is_some());
        assert!(fuzzy(b"Finder", b"fifi").is_none());
    }

    #[test]
    fn plain_language() {
        let now = 1_800_000_000; // some day in 2027
        let p = parse("pdfs in downloads from this month over 10 mb", "/Users/me", now, 0);
        assert_eq!(p.exts, ["pdf"]);
        assert_eq!(p.under, "/Users/me/Downloads");
        assert_eq!(p.min_size, 10_000_000);
        assert!(p.after > 0 && p.before == 0);
        assert_eq!(p.text, "");
        assert_eq!(p.chips, ["PDFs", "In Downloads", "This month", "Over 10 MB"]);

        // One plain word stays a name search.
        assert_eq!(parse("photos", "/Users/me", now, 0), Parsed { text: "photos".into(), ..Default::default() });
        // Operators always work, and the rest is text.
        let p = parse("invoice ext:pdf size:>1mb", "/Users/me", now, 0);
        assert_eq!((p.text.as_str(), p.exts.as_slice(), p.min_size), ("invoice", &["pdf".to_string()][..], 1_000_000));
        let p = parse("videos larger than 2gb", "/Users/me", now, 0);
        assert_eq!((p.classes.as_slice(), p.min_size), (&[class::VIDEO][..], 2_000_000_000));
        let p = parse("report from whatsapp", "/Users/me", now, 0);
        assert_eq!((p.text.as_str(), p.from.as_str()), ("report", "whatsapp"));
        let p = parse("notes in projects", "/Users/me", now, 0);
        assert_eq!(p.text, "projects notes");
        let p = parse("images yesterday", "/Users/me", now, 0);
        assert_eq!(p.before - p.after, 86_400);
        let p = parse("folders older than 2 years", "/Users/me", now, 0);
        assert!(p.folders_only && p.before > 0 && p.before < now - 700 * 86_400);
    }
}
