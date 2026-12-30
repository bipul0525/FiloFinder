//! Swift-facing API of the Markdown preview.

#[derive(uniffi::Record)]
pub struct MarkdownPage {
    pub html: String,
    /// It shows pictures that would have to be fetched from the web.
    pub web_pictures: bool,
}

/// Turns Markdown into the inside of an HTML page.
#[uniffi::export]
pub fn markdown_page(text: String) -> MarkdownPage {
    let p = filofinder_core::markdown::page(&text);
    MarkdownPage { html: p.html, web_pictures: p.web_pictures }
}
