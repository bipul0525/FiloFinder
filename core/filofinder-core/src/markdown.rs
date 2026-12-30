//! Markdown, as GitHub and VS Code read it, turned into HTML for the
//! preview. HTML written inside the file is kept: the page it is shown on
//! runs no scripts and loads nothing by itself.

use std::collections::HashMap;

use pulldown_cmark::{CowStr, Event, Options, Parser, Tag, TagEnd, html};

pub struct Page {
    pub html: String,
    /// It shows pictures that would have to be fetched from the web.
    pub web_pictures: bool,
}

pub fn page(text: &str) -> Page {
    let options = Options::ENABLE_TABLES
        | Options::ENABLE_FOOTNOTES
        | Options::ENABLE_STRIKETHROUGH
        | Options::ENABLE_TASKLISTS
        | Options::ENABLE_GFM
        | Options::ENABLE_YAML_STYLE_METADATA_BLOCKS;
    let mut events: Vec<Event> = Parser::new_ext(text, options).collect();
    let web_pictures = events.iter().any(|e| match e {
        Event::Start(Tag::Image { dest_url, .. }) => is_web(dest_url),
        Event::Html(h) | Event::InlineHtml(h) => {
            let h = h.to_lowercase();
            (h.contains("<img") || h.contains("<source")) && (h.contains("http://") || h.contains("https://"))
        }
        _ => false,
    });
    name_headings(&mut events);
    let mut out = String::with_capacity(text.len() * 3 / 2);
    html::push_html(&mut out, events.into_iter());
    Page { html: out, web_pictures }
}

fn is_web(link: &str) -> bool {
    let l = link.trim_start().to_ascii_lowercase();
    l.starts_with("http://") || l.starts_with("https://") || l.starts_with("//")
}

/// Gives each heading the id GitHub gives it, so a table of contents works.
fn name_headings(events: &mut [Event]) {
    let mut used: HashMap<String, usize> = HashMap::new();
    let mut open: Option<usize> = None;
    let mut words = String::new();
    for i in 0..events.len() {
        match &events[i] {
            Event::Start(Tag::Heading { .. }) => {
                open = Some(i);
                words.clear();
            }
            Event::Text(t) | Event::Code(t) if open.is_some() => words.push_str(t),
            Event::End(TagEnd::Heading(_)) => {
                let Some(start) = open.take() else { continue };
                let slug: String = words
                    .trim()
                    .to_lowercase()
                    .chars()
                    .filter_map(|c| if c == ' ' { Some('-') } else { (c.is_alphanumeric() || c == '-' || c == '_').then_some(c) })
                    .collect();
                let n = used.entry(slug.clone()).or_insert(0);
                let name = if *n == 0 { slug } else { format!("{slug}-{n}") };
                *n += 1;
                if let Event::Start(Tag::Heading { id, .. }) = &mut events[start] {
                    *id = Some(CowStr::from(name));
                }
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn github_markdown() {
        let p = page("---\ntitle: hidden\n---\n# Hello, *World* `x`\n\n## Same\n## Same\n\n| a | b |\n|---|--:|\n| 1 | 2 |\n\n- [x] done\n- [ ] not\n\n~~old~~ 1 < 2\n\n```rust\nlet a = \"<b>\";\n```\n\n> [!NOTE]\n> look\n");
        for part in ["<h1 id=\"hello-world-x\">", "<h2 id=\"same\">", "<h2 id=\"same-1\">", "<table>", "text-align: right", "type=\"checkbox\"", "<del>old</del>", "1 &lt; 2", "language-rust", "&lt;b&gt;", "markdown-alert-note"] {
            assert!(p.html.contains(part), "{part} in {}", p.html);
        }
        assert!(!p.html.contains("title: hidden") && !p.web_pictures);
    }

    #[test]
    fn pictures_from_the_web_are_told_apart() {
        assert!(!page("![a](img/a.png) <img src=\"b.png\"> [link](https://example.com)").web_pictures);
        assert!(page("![a](https://example.com/a.png)").web_pictures);
        assert!(page("<p align=\"center\"><img src=\"https://example.com/a.svg\"></p>").web_pictures);
    }

    #[test]
    fn broken_markdown_is_no_trouble() {
        for text in ["", "#", "```", "| a |\n|", "[a](", "<div", "---\n", "\u{0}\u{feff}# x"] {
            page(text);
        }
        page(&"> ".repeat(20_000));
        page(&"[".repeat(20_000));
    }
}
