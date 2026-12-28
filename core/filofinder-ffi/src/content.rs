//! Swift-facing API of the search for text inside files.

use std::sync::Arc;

use filofinder_core::content as ct;

use crate::TransferControl;

#[derive(uniffi::Record, Clone)]
pub struct TextDoc {
    pub name: String,
    /// The folder it is in.
    pub parent: String,
    pub size: u64,
    /// Unix seconds.
    pub modified: u32,
    pub hidden: bool,
}

/// The first place the words are in a file, with a little of what is around them.
#[derive(uniffi::Record, Clone)]
pub struct TextMatch {
    pub before: String,
    pub hit: String,
    pub after: String,
    /// 1-based; 0 in documents, which have no lines.
    pub line: u32,
    pub count: u32,
}

#[derive(uniffi::Record)]
pub struct TextSearchSummary {
    pub read: u64,
    pub too_long: u64,
    /// Not on this Mac: reading them would download them.
    pub in_cloud: u64,
    pub unreadable: u64,
    pub reached_limit: bool,
}

/// Called from several threads while a search runs.
#[uniffi::export(callback_interface)]
pub trait TextSearchSink: Send + Sync {
    fn found(&self, doc: TextDoc, at: TextMatch);
    /// A PDF, RTF or old Word file: read it with the system and call `find_words`.
    fn read_with_system(&self, doc: TextDoc);
}

fn doc(d: ct::Doc) -> TextDoc {
    TextDoc { name: d.name, parent: d.parent, size: d.size, modified: d.modified, hidden: d.hidden }
}

fn at(m: ct::Match) -> TextMatch {
    TextMatch { before: m.before, hit: m.hit, after: m.after, line: m.line, count: m.count }
}

struct Forward(Box<dyn TextSearchSink>);
impl ct::Sink for Forward {
    fn found(&self, d: ct::Doc, m: ct::Match) {
        self.0.found(doc(d), at(m));
    }
    fn read_with_system(&self, d: ct::Doc) {
        self.0.read_with_system(doc(d));
    }
}

/// Looks for `text` in the files under `root`. Blocking: call it off the main thread.
#[uniffi::export]
pub fn search_text(root: String, text: String, hidden: bool, limit: u32, home: String, control: Arc<TransferControl>, sink: Box<dyn TextSearchSink>) -> TextSearchSummary {
    let s = ct::search(&ct::Query { root, text, hidden, limit, home }, control.core(), &Forward(sink));
    TextSearchSummary { read: s.read, too_long: s.too_long, in_cloud: s.in_cloud, unreadable: s.unreadable, reached_limit: s.reached_limit }
}

/// Looks for `words` in text taken out of a document.
#[uniffi::export]
pub fn find_words(words: String, text: String) -> Option<TextMatch> {
    ct::Needle::new(&words)?.find(&text).map(at)
}
