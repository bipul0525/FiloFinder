//! Finding words inside files: walks a folder, reads each file that holds
//! text, and reports the first place the words are in it.
//!
//! Nothing is kept between searches. Plain text and code are read as they
//! are; Word, Excel, PowerPoint, OpenDocument and EPUB files are unpacked in
//! memory. PDFs and old Word files need the system's readers, so those are
//! handed to the caller.

use std::cell::RefCell;
use std::fs::File;
use std::io::{Read, Seek};
use std::path::Path;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicU64, Ordering};

use memchr::{memchr_iter, memchr2, memrchr};
use rayon::{Scope, ThreadPool, ThreadPoolBuilder};

use crate::bulk::{Detail, read_dir_bulk};
use crate::index::format::{class, class_of};
use crate::listing::{Kind, RawEntry, SF_DATALESS, UF_HIDDEN, is_package};
use crate::transfer::Control;

/// Text files longer than this are left out (and counted).
const MAX_TEXT: u64 = 64 * 1024 * 1024;
/// Looked at to tell text from other data.
const HEAD: usize = 8 * 1024;
/// Folders made by tools, not by people. Folders marked with a `CACHEDIR.TAG` are left out too.
const MACHINE_DIRS: &[&str] = &["node_modules", ".git", "DerivedData", "site-packages", "__pycache__", "Pods", ".Trash"];

pub struct Query {
    pub root: String,
    /// Looked for as typed, but in any mix of capitals.
    pub text: String,
    pub hidden: bool,
    /// Stop after this many files.
    pub limit: u32,
    pub home: String,
}

/// A file, as far as a list of results needs to know it.
#[derive(Clone, Debug, Default)]
pub struct Doc {
    pub name: String,
    pub parent: String,
    pub size: u64,
    /// Unix seconds.
    pub modified: u32,
    pub hidden: bool,
}

/// Where the words are, with a little of what is around them.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Match {
    pub before: String,
    pub hit: String,
    pub after: String,
    /// 1-based; 0 in documents, which have no lines.
    pub line: u32,
    pub count: u32,
}

pub trait Sink: Sync {
    fn found(&self, doc: Doc, at: Match);
    /// A PDF or an old Word file: the caller reads it and uses `Needle::find`.
    fn read_with_system(&self, doc: Doc);
}

#[derive(Default, Debug, Clone, Copy, PartialEq, Eq)]
pub struct Summary {
    /// Files whose text was read.
    pub read: u64,
    pub too_long: u64,
    /// Contents are not on this Mac; reading them would download them.
    pub in_cloud: u64,
    /// No permission, damaged, or a format that cannot be read (Pages, Numbers, Keynote).
    pub unreadable: u64,
    pub reached_limit: bool,
}

// MARK: matching

/// Typographic quotes and hard spaces as they are typed.
fn plain(s: &str) -> String {
    s.chars()
        .map(|c| match c {
            '\u{2018}' | '\u{2019}' => '\'',
            '\u{201C}' | '\u{201D}' => '"',
            '\u{00A0}' | '\u{202F}' => ' ',
            c => c,
        })
        .collect()
}

/// Rough order of how often bytes turn up in text, most common first: the search looks for the rarest one.
const COMMON: &[u8] = b" etaoinsrhldcumfpgwybvkxjqz0123456789._-,/\"()=:;'";

/// Words to look for, prepared once.
pub struct Needle {
    lower: String,
    /// Only plain letters: the bytes of a file can be searched as they are.
    simple: bool,
    rare: usize,
}

impl Needle {
    pub fn new(text: &str) -> Option<Needle> {
        let lower = plain(text.trim()).to_lowercase();
        if lower.is_empty() {
            return None;
        }
        let rank = |b: u8| COMMON.iter().position(|c| *c == b).unwrap_or(COMMON.len());
        let rare = (0..lower.len()).max_by_key(|&i| rank(lower.as_bytes()[i])).unwrap_or(0);
        Some(Needle { simple: lower.is_ascii() && !lower.contains(['\'', '"']), rare, lower })
    }

    /// The next match in `hay` at or after `from`, ignoring capitals (plain letters only).
    fn next(&self, hay: &[u8], from: usize) -> Option<usize> {
        let n = self.lower.as_bytes();
        let last = hay.len().checked_sub(n.len())?;
        let (a, b) = (n[self.rare], n[self.rare].to_ascii_uppercase());
        let mut at = from;
        while at <= last {
            let i = at + memchr2(a, b, &hay[at + self.rare..=last + self.rare])?;
            if hay[i..i + n.len()].eq_ignore_ascii_case(n) {
                return Some(i);
            }
            at = i + 1;
        }
        None
    }

    /// The first match in the bytes of a text file, and how many there are.
    fn find_bytes(&self, hay: &[u8]) -> Option<Match> {
        if !self.simple {
            return self.find_lines(&String::from_utf8_lossy(hay));
        }
        let first = self.next(hay, 0)?;
        let mut count = 1;
        let mut at = first + self.lower.len();
        while let Some(i) = self.next(hay, at) {
            count += 1;
            at = i + self.lower.len();
        }
        let start = memrchr(b'\n', &hay[..first]).map_or(0, |i| i + 1);
        let end = first + self.lower.len();
        let stop = memchr2(b'\n', b'\r', &hay[end..]).map_or(hay.len(), |i| end + i);
        let line = memchr_iter(b'\n', &hay[..first]).count() as u32 + 1;
        // Only what is near the words is turned into text: a line can be megabytes long.
        let (near, far) = (start.max(first.saturating_sub(400)), stop.min(end + 1200));
        let tidy = |b: &[u8]| String::from_utf8_lossy(b).trim_matches('\u{FFFD}').to_string();
        Some(cut(&tidy(&hay[near..first]), near > start, &tidy(&hay[first..end]), &tidy(&hay[end..far]), far < stop, line, count))
    }

    /// The same for words with accents, quotes or other scripts: line by line, slower.
    fn find_lines(&self, text: &str) -> Option<Match> {
        let text = plain(text);
        if !text.to_lowercase().contains(&self.lower) {
            return None;
        }
        let mut first: Option<(u32, &str)> = None;
        let mut count = 0;
        for (i, line) in text.lines().enumerate() {
            let here = line.to_lowercase().matches(&self.lower).count() as u32;
            if here > 0 && first.is_none() {
                first = Some((i as u32 + 1, line));
            }
            count += here;
        }
        let (line, whole) = first?;
        // A letter can change length when its case does, so the place is found letter by letter.
        for (start, _) in whole.char_indices() {
            let mut low = String::new();
            for (i, c) in whole[start..].char_indices() {
                low.extend(c.to_lowercase());
                if low.len() >= self.lower.len() {
                    if low == self.lower {
                        let end = start + i + c.len_utf8();
                        return Some(cut(&whole[..start], false, &whole[start..end], &whole[end..], false, line, count));
                    }
                    break;
                }
            }
        }
        None
    }

    /// For text taken out of a document: where its lines end means nothing, so the words may run over them.
    pub fn find(&self, text: &str) -> Option<Match> {
        let flat = plain(text).split_whitespace().collect::<Vec<_>>().join(" ");
        let found = if self.simple { self.find_bytes(flat.as_bytes()) } else { self.find_lines(&flat) };
        found.map(|m| Match { line: 0, ..m })
    }
}

/// Trims what is around a match to what fits on a row.
fn cut(before: &str, more_before: bool, hit: &str, after: &str, more_after: bool, line: u32, count: u32) -> Match {
    let clean = |s: &str| s.chars().map(|c| if c.is_control() { ' ' } else { c }).collect::<String>();
    let (before, after) = (clean(before), clean(after));
    let before = if more_before { before.as_str() } else { before.trim_start() };
    let long = before.chars().count();
    let mut head: String = before.chars().skip(long.saturating_sub(40)).collect();
    if more_before || long > 40 {
        // From the start of a word, when there is one.
        if let Some(i) = head.find(' ').filter(|i| i + 1 < head.len()) {
            head.drain(..=i);
        }
        head.insert(0, '…');
    }
    let mut tail: String = after.chars().take(200).collect();
    if more_after || after.chars().count() > 200 {
        tail.push('…');
    }
    Match { before: head, hit: clean(hit), after: tail.trim_end().to_string(), line, count }
}

// MARK: reading

enum Read_ {
    Text(Option<Match>),
    NotText,
    TooLong,
    Failed,
}

thread_local! {
    static BUFFER: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}

fn read_text(path: &Path, size: u64, needle: &Needle) -> Read_ {
    BUFFER.with_borrow_mut(|buf| {
        buf.clear();
        let Ok(mut f) = File::open(path) else { return Read_::Failed };
        if (&mut f).take(HEAD as u64).read_to_end(buf).is_err() {
            return Read_::Failed;
        }
        let wide = buf.starts_with(&[0xFF, 0xFE]) || buf.starts_with(&[0xFE, 0xFF]);
        if !wide && memchr::memchr(0, buf).is_some() {
            return Read_::NotText;
        }
        if size > MAX_TEXT {
            return Read_::TooLong;
        }
        if f.take(MAX_TEXT).read_to_end(buf).is_err() {
            return Read_::Failed;
        }
        let found = if wide {
            let big = buf[0] == 0xFE;
            let units: Vec<u16> = buf[2..].chunks_exact(2).map(|c| if big { u16::from_be_bytes([c[0], c[1]]) } else { u16::from_le_bytes([c[0], c[1]]) }).collect();
            needle.find_bytes(String::from_utf16_lossy(&units).as_bytes())
        } else {
            needle.find_bytes(buf)
        };
        if buf.capacity() > 4 * 1024 * 1024 {
            *buf = Vec::new();
        }
        Read_::Text(found)
    })
}

/// The parts of a packed document that hold its words.
fn is_text_part(ext: &str, name: &str) -> bool {
    match ext {
        "docx" => name.starts_with("word/") && ["document", "header", "footer", "footnotes", "endnotes", "comments"].iter().any(|p| name[5..].starts_with(p)),
        "xlsx" => name == "xl/sharedStrings.xml" || name.starts_with("xl/worksheets/sheet"),
        "pptx" => name.starts_with("ppt/slides/slide") || name.starts_with("ppt/notesSlides/notesSlide"),
        "epub" => name.ends_with(".xhtml") || name.ends_with(".html") || name.ends_with(".htm"),
        _ => name == "content.xml",
    }
}

fn entity(name: &str) -> Option<char> {
    Some(match name {
        "amp" => '&',
        "lt" => '<',
        "gt" => '>',
        "quot" => '"',
        "apos" => '\'',
        "nbsp" => ' ',
        n => char::from_u32(match n.strip_prefix("#x") {
            Some(hex) => u32::from_str_radix(hex, 16).ok()?,
            None => n.strip_prefix('#')?.parse().ok()?,
        })?,
    })
}

/// The words in a piece of XML. Paragraphs, cells and line breaks become line ends; other marks
/// disappear, since a word can be split between two of them (`Rep<b>ort</b>`).
fn xml_words(xml: &str, out: &mut String) {
    // In a sheet, a cell with t="s" holds the number of a shared text, not a value; formulas are not shown either.
    let mut skip = "";
    let mut shared = false;
    let mut rest = xml;
    while let Some(open) = rest.find('<') {
        if skip.is_empty() {
            let mut text = &rest[..open];
            while let Some(i) = text.find('&') {
                out.push_str(&text[..i]);
                match text[i..].find(';').and_then(|end| Some((entity(&text[i + 1..i + end])?, end))) {
                    Some((c, end)) => {
                        out.push(c);
                        text = &text[i + end + 1..];
                    }
                    None => {
                        out.push('&');
                        text = &text[i + 1..];
                    }
                }
            }
            out.push_str(text);
        }
        let Some(close) = rest[open..].find('>') else { return };
        let tag = &rest[open + 1..open + close];
        rest = &rest[open + close + 1..];
        let ends = tag.starts_with('/');
        let name = tag.trim_start_matches('/').split([' ', '/', '\t', '\n', '\r']).next().unwrap_or("");
        let local = name.rsplit(':').next().unwrap_or("");
        if ends {
            if local == skip {
                skip = "";
            }
            if matches!(local, "p" | "h" | "si" | "c" | "tr" | "li" | "div" | "h1" | "h2" | "h3" | "h4" | "title") {
                out.push('\n');
            }
        } else if matches!(local, "tab" | "br" | "s" | "line-break") && tag.ends_with('/') {
            out.push(' ');
        } else if name == "c" {
            shared = tag.contains(" t=\"s\"");
        } else if !tag.ends_with('/') && skip.is_empty() {
            skip = match local {
                "v" if shared => "v",
                "f" if name == "f" => "f",
                "instrText" => "instrText",
                "script" => "script",
                "style" if name == "style" => "style",
                _ => "",
            };
        }
    }
}

fn packed_words<R: Read + Seek>(file: R, ext: &str) -> Option<String> {
    let mut zip = zip::ZipArchive::new(file).ok()?;
    let mut names: Vec<String> = zip.file_names().flatten().filter(|n| is_text_part(ext, n)).map(|n| n.into_owned()).collect();
    // slide2 before slide10, and the document itself before its footnotes.
    names.sort_by(|a, b| crate::natural::natural_cmp(a, b));
    let mut out = String::new();
    for name in names {
        let mut raw = Vec::new();
        zip.by_name(&name).ok()?.take(MAX_TEXT).read_to_end(&mut raw).ok()?;
        xml_words(&String::from_utf8_lossy(&raw), &mut out);
        out.push('\n');
        if out.len() as u64 > MAX_TEXT {
            break;
        }
    }
    Some(out)
}

// MARK: walking

/// Its own threads, so that names can still be searched meanwhile, with one left for the window.
fn pool() -> &'static ThreadPool {
    static POOL: OnceLock<ThreadPool> = OnceLock::new();
    POOL.get_or_init(|| {
        let n = std::thread::available_parallelism().map_or(4, |n| n.get());
        ThreadPoolBuilder::new().num_threads(n.saturating_sub(1).max(2)).thread_name(|i| format!("text-search-{i}")).build().expect("threads")
    })
}

struct Walk<'a> {
    query: &'a Query,
    needle: Needle,
    control: &'a Control,
    sink: &'a dyn Sink,
    found: AtomicU64,
    read: AtomicU64,
    too_long: AtomicU64,
    in_cloud: AtomicU64,
    unreadable: AtomicU64,
}

impl Walk<'_> {
    fn over(&self) -> bool {
        self.control.is_cancelled() || self.found.load(Ordering::Relaxed) >= self.query.limit as u64
    }

    fn leaves_out(&self, parent: &str, e: &RawEntry) -> bool {
        MACHINE_DIRS.contains(&e.name.as_str())
            || is_package(&e.name)
            || (e.name == "Library" && parent == self.query.home)
            || (parent == "/" && matches!(e.name.as_str(), "System" | "Library" | "Volumes" | "dev" | "private"))
    }

    fn folder<'s>(&'s self, scope: &Scope<'s>, path: String) {
        if self.over() {
            return;
        }
        let (mut folders, mut files) = (Vec::new(), Vec::new());
        let mut cache = false;
        let mut bad = 0;
        let listed = read_dir_bulk(
            Path::new(&path),
            Detail::Listing,
            &mut |e: RawEntry| {
                cache |= e.name == "CACHEDIR.TAG";
                if !self.query.hidden && (e.name.starts_with('.') || e.flags & UF_HIDDEN != 0) {
                    return;
                }
                match e.kind {
                    Kind::Dir if e.flags & SF_DATALESS != 0 => _ = self.in_cloud.fetch_add(1, Ordering::Relaxed),
                    Kind::Dir if !self.leaves_out(&path, &e) => folders.push(e.name),
                    Kind::File => files.push(e),
                    _ => {}
                }
            },
            &mut bad,
        );
        if listed.is_err() {
            self.unreadable.fetch_add(1, Ordering::Relaxed);
        }
        // The folder that was asked for is always looked into.
        if cache && path != self.query.root {
            return;
        }
        let join = |name: &str| if path == "/" { format!("/{name}") } else { format!("{path}/{name}") };
        for name in folders {
            let inner = join(&name);
            scope.spawn(move |s| self.folder(s, inner));
        }
        while !files.is_empty() {
            let some = files.split_off(files.len().saturating_sub(24));
            let parent = path.clone();
            scope.spawn(move |_| some.into_iter().for_each(|e| self.file(&parent, e)));
        }
    }

    fn file(&self, parent: &str, e: RawEntry) {
        if self.over() || e.size == 0 {
            return;
        }
        let ext = Path::new(&e.name).extension().and_then(|x| x.to_str()).unwrap_or("").to_ascii_lowercase();
        if ext != "svg" && matches!(class_of(&e.name, 0), class::IMAGE | class::VIDEO | class::AUDIO | class::ARCHIVE | class::INSTALLER) {
            return;
        }
        if e.flags & SF_DATALESS != 0 {
            self.in_cloud.fetch_add(1, Ordering::Relaxed);
            return;
        }
        let path = Path::new(parent).join(&e.name);
        let doc = Doc {
            hidden: e.name.starts_with('.') || e.flags & UF_HIDDEN != 0,
            parent: parent.to_string(),
            size: e.size,
            modified: (e.modified_ms / 1000).clamp(0, u32::MAX as i64) as u32,
            name: e.name,
        };
        let result = match ext.as_str() {
            "pdf" | "rtf" | "doc" => return self.sink.read_with_system(doc),
            "pages" | "numbers" | "key" if e.size > 0 && File::open(&path).is_ok_and(|mut f| { let mut b = [0; 2]; f.read_exact(&mut b).is_ok() && &b == b"PK" }) => Read_::Failed,
            "docx" | "xlsx" | "pptx" | "odt" | "ods" | "odp" | "epub" => match File::open(&path).ok().and_then(|f| packed_words(f, &ext)) {
                Some(words) => Read_::Text(self.needle.find(&words)),
                None => Read_::Failed,
            },
            _ => read_text(&path, e.size, &self.needle),
        };
        match result {
            Read_::Text(found) => {
                self.read.fetch_add(1, Ordering::Relaxed);
                if let Some(at) = found
                    && !self.control.is_cancelled()
                    && self.found.fetch_add(1, Ordering::Relaxed) < self.query.limit as u64
                {
                    self.sink.found(doc, at);
                }
            }
            Read_::NotText => {}
            Read_::TooLong => _ = self.too_long.fetch_add(1, Ordering::Relaxed),
            Read_::Failed => _ = self.unreadable.fetch_add(1, Ordering::Relaxed),
        }
    }
}

/// Looks for `query.text` in every file under `query.root`. Blocking; `sink` is called from several threads.
pub fn search(query: &Query, control: &Control, sink: &dyn Sink) -> Summary {
    let Some(needle) = Needle::new(&query.text) else { return Summary::default() };
    let walk = Walk {
        query,
        needle,
        control,
        sink,
        found: AtomicU64::new(0),
        read: AtomicU64::new(0),
        too_long: AtomicU64::new(0),
        in_cloud: AtomicU64::new(0),
        unreadable: AtomicU64::new(0),
    };
    pool().scope(|s| walk.folder(s, query.root.clone()));
    Summary {
        read: walk.read.into_inner(),
        too_long: walk.too_long.into_inner(),
        in_cloud: walk.in_cloud.into_inner(),
        unreadable: walk.unreadable.into_inner(),
        reached_limit: walk.found.into_inner() >= query.limit as u64,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::io::Write;
    use std::sync::Mutex;

    #[derive(Default)]
    struct Seen(Mutex<Vec<(String, Match)>>, Mutex<Vec<String>>);
    impl Sink for Seen {
        fn found(&self, doc: Doc, at: Match) {
            self.0.lock().unwrap().push((doc.name, at));
        }
        fn read_with_system(&self, doc: Doc) {
            self.1.lock().unwrap().push(doc.name);
        }
    }

    fn scratch(tag: &str) -> std::path::PathBuf {
        let d = std::env::temp_dir().join(format!("filo-content-{tag}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    fn look(root: &Path, text: &str, hidden: bool, limit: u32) -> (Vec<(String, Match)>, Vec<String>, Summary) {
        let seen = Seen::default();
        let q = Query { root: root.to_string_lossy().into(), text: text.into(), hidden, limit, home: "/nobody".into() };
        let sum = search(&q, &Control::new(), &seen);
        let (mut a, mut b) = (seen.0.into_inner().unwrap(), seen.1.into_inner().unwrap());
        a.sort_by(|x, y| x.0.cmp(&y.0));
        b.sort();
        (a, b, sum)
    }

    fn packed(path: &Path, parts: &[(&str, &str)]) {
        let mut z = zip::ZipWriter::new(File::create(path).unwrap());
        for (name, xml) in parts {
            z.start_file(*name, zip::write::SimpleFileOptions::default()).unwrap();
            z.write_all(xml.as_bytes()).unwrap();
        }
        z.finish().unwrap();
    }

    #[test]
    fn finds_text_and_says_where() {
        let d = scratch("plain");
        fs::create_dir_all(d.join("a/b")).unwrap();
        fs::write(d.join("a/b/notes.txt"), "first\n\tThe INVOICE is due.\ninvoice again\n").unwrap();
        fs::write(d.join("photo.txt"), b"in\0voice invoice").unwrap(); // not text
        fs::write(d.join("invoice.txt"), "only its name\n").unwrap();
        fs::write(d.join("wide.txt"), [0xFF, 0xFE].into_iter().chain("an invoice".encode_utf16().flat_map(u16::to_le_bytes)).collect::<Vec<u8>>()).unwrap();
        fs::write(d.join("x.pdf"), "%PDF").unwrap();
        let (found, system, sum) = look(&d, "  invoice ", false, 100);
        assert_eq!(found.iter().map(|f| f.0.as_str()).collect::<Vec<_>>(), ["notes.txt", "wide.txt"]);
        assert_eq!(found[0].1, Match { before: "The ".into(), hit: "INVOICE".into(), after: " is due.".into(), line: 2, count: 2 });
        assert_eq!(system, ["x.pdf"]);
        assert_eq!((sum.read, sum.unreadable, sum.reached_limit), (3, 0, false));
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn leaves_out_hidden_files_caches_and_packages() {
        let d = scratch("skip");
        for f in [".env", "node_modules/x.js", "target/CACHEDIR.TAG", "target/out.txt", "Some.app/in.txt", "Target Client/plan.txt", "build/list.txt"] {
            fs::create_dir_all(d.join(f).parent().unwrap()).unwrap();
            fs::write(d.join(f), "the word").unwrap();
        }
        assert_eq!(look(&d, "word", false, 100).0.iter().map(|f| f.0.as_str()).collect::<Vec<_>>(), ["list.txt", "plan.txt"]);
        assert_eq!(look(&d, "word", true, 100).0.len(), 3);
        // Asked for by name, such a folder is looked into.
        assert_eq!(look(&d.join("target"), "word", false, 100).0.len(), 2);
        assert!(look(&d, "word", false, 1).2.reached_limit);
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn reads_office_documents() {
        let d = scratch("office");
        packed(&d.join("letter.docx"), &[("word/document.xml", "<w:p><w:r><w:t>Annual Rep</w:t></w:r><w:r><w:t>ort &amp; plan</w:t></w:r></w:p><w:p><w:t>it&#8217;s next</w:t></w:p>"), ("word/styles.xml", "<x>budget</x>")]);
        packed(&d.join("sums.xlsx"), &[("xl/sharedStrings.xml", "<sst><si><t>Rent</t></si></sst>"), ("xl/worksheets/sheet1.xml", "<row><c r=\"A1\" t=\"s\"><v>777</v></c><c r=\"B1\"><f>A9+4500</f><v>1250</v></c></row>")]);
        packed(&d.join("talk.pptx"), &[("ppt/slides/slide1.xml", "<a:p><a:t>Hello Lisbon</a:t></a:p>")]);
        fs::write(d.join("broken.docx"), "not a zip").unwrap();
        let names = |t: &str| look(&d, t, false, 9).0.into_iter().map(|f| f.0).collect::<Vec<_>>();
        assert_eq!(names("report & plan it's"), ["letter.docx"]);
        assert_eq!(names("rent"), ["sums.xlsx"]);
        assert_eq!(names("1250"), ["sums.xlsx"]);
        assert_eq!(names("lisbon"), ["talk.pptx"]);
        for hidden in ["budget", "777", "4500"] {
            assert!(names(hidden).is_empty(), "{hidden}");
        }
        assert_eq!(look(&d, "rent", false, 9).2.unreadable, 1);
        fs::remove_dir_all(d).unwrap();
    }

    #[test]
    fn other_scripts_accents_and_quotes() {
        let n = |t: &str| Needle::new(t).unwrap();
        assert_eq!(n("CAFÉ").find_bytes("un\nle café noir".as_bytes()).unwrap(), Match { before: "le ".into(), hit: "café".into(), after: " noir".into(), line: 2, count: 1 });
        assert_eq!(n("नमस्ते").find_bytes("जी नमस्ते दुनिया".as_bytes()).unwrap().hit, "नमस्ते");
        assert!(n("don't").find_bytes("I don’t know".as_bytes()).is_some());
        assert_eq!(n("istanbul").find_bytes("İ istanbul".as_bytes()).unwrap().hit, "istanbul");
        assert!(n("two words").find("two\n   words").is_some());
        assert!(Needle::new("   ").is_none());
    }

    #[test]
    fn long_lines_are_cut_and_matches_at_the_edges_are_found() {
        let line = format!("{} needle {}", "é".repeat(3000), "ü".repeat(3000));
        let m = Needle::new("needle").unwrap().find_bytes(line.as_bytes()).unwrap();
        assert!(m.before.starts_with('…') && m.after.ends_with('…') && m.before.chars().count() < 60 && m.after.chars().count() < 210);
        for hay in ["zq", "zq and", "and zq", "zzq"] {
            assert_eq!(Needle::new("ZQ").unwrap().find_bytes(hay.as_bytes()).unwrap().count, 1, "{hay}");
        }
        assert!(Needle::new("longer than it").unwrap().find_bytes(b"long").is_none());
    }

    #[test]
    fn a_cancelled_search_reports_nothing() {
        let d = scratch("cancel");
        fs::write(d.join("a.txt"), "word").unwrap();
        let (seen, control) = (Seen::default(), Control::new());
        control.cancel();
        let q = Query { root: d.to_string_lossy().into(), text: "word".into(), hidden: false, limit: 9, home: String::new() };
        assert_eq!(search(&q, &control, &seen), Summary::default());
        assert!(seen.0.into_inner().unwrap().is_empty());
        fs::remove_dir_all(d).unwrap();
    }
}
