//! Just enough XML reading for S3 and WebDAV answers: find elements by
//! their name (whatever the namespace prefix) and read their text.

/// The inner text of every `<name>…</name>` (or `<p:name>…</p:name>`),
/// in document order. Elements of the same name are assumed not to nest.
pub fn blocks<'a>(xml: &'a str, name: &str) -> Vec<&'a str> {
    let mut out = Vec::new();
    let mut at = 0;
    while let Some((start, inner_start, self_closing)) = open_tag(xml, name, at) {
        if self_closing {
            out.push("");
            at = inner_start;
            continue;
        }
        match close_tag(xml, name, inner_start) {
            Some((close_start, close_end)) => {
                out.push(&xml[inner_start..close_start]);
                at = close_end;
            }
            None => break,
        }
        let _ = start;
    }
    out
}

/// The text of the first `<name>`, with entities resolved.
pub fn text(xml: &str, name: &str) -> Option<String> {
    blocks(xml, name).first().map(|s| unescape(s.trim()))
}

pub fn has(xml: &str, name: &str) -> bool {
    open_tag(xml, name, 0).is_some()
}

/// Finds `<name` or `<prefix:name` from `from`: (tag start, index after
/// the tag's `>`, whether it is `<name/>`).
fn open_tag(xml: &str, name: &str, from: usize) -> Option<(usize, usize, bool)> {
    let b = xml.as_bytes();
    let mut i = from;
    while let Some(off) = xml[i..].find('<') {
        let start = i + off;
        let rest = &xml[start + 1..];
        if rest.starts_with('/') || rest.starts_with('?') || rest.starts_with('!') {
            i = start + 1;
            continue;
        }
        let end = rest.find(|c: char| c == '>' || c == '/' || c.is_whitespace()).unwrap_or(rest.len());
        let tag = &rest[..end];
        let local = tag.rsplit(':').next().unwrap_or(tag);
        if local == name {
            let close = xml[start..].find('>')? + start;
            return Some((start, close + 1, b[close - 1] == b'/'));
        }
        i = start + 1;
    }
    None
}

fn close_tag(xml: &str, name: &str, from: usize) -> Option<(usize, usize)> {
    let mut i = from;
    while let Some(off) = xml[i..].find("</") {
        let start = i + off;
        let rest = &xml[start + 2..];
        let end = rest.find('>')?;
        let tag = rest[..end].trim();
        if tag.rsplit(':').next().unwrap_or(tag) == name {
            return Some((start, start + 2 + end + 1));
        }
        i = start + 2;
    }
    None
}

pub fn unescape(s: &str) -> String {
    if !s.contains('&') {
        return s.to_string();
    }
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(i) = rest.find('&') {
        out.push_str(&rest[..i]);
        rest = &rest[i..];
        let Some(end) = rest.find(';') else { break };
        let entity = &rest[1..end];
        let ch = match entity {
            "amp" => Some('&'),
            "lt" => Some('<'),
            "gt" => Some('>'),
            "quot" => Some('"'),
            "apos" => Some('\''),
            _ if entity.starts_with("#x") => u32::from_str_radix(&entity[2..], 16).ok().and_then(char::from_u32),
            _ if entity.starts_with('#') => entity[1..].parse::<u32>().ok().and_then(char::from_u32),
            _ => None,
        };
        match ch {
            Some(c) => out.push(c),
            None => out.push_str(&rest[..=end]),
        }
        rest = &rest[end + 1..];
    }
    out.push_str(rest);
    out
}

pub fn escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn finds_elements_whatever_the_prefix() {
        let xml = r#"<?xml version="1.0"?><d:multistatus xmlns:d="DAV:"><d:response><d:href>/a%20b/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response><D:response><D:href>/a%20b/x&amp;y.txt</D:href><getcontentlength>12</getcontentlength></D:response></d:multistatus>"#;
        let r = blocks(xml, "response");
        assert_eq!(r.len(), 2);
        assert_eq!(text(r[0], "href").unwrap(), "/a%20b/");
        assert!(has(r[0], "collection") && !has(r[1], "collection"));
        assert_eq!(text(r[1], "href").unwrap(), "/a%20b/x&y.txt");
        assert_eq!(text(r[1], "getcontentlength").unwrap(), "12");
        assert_eq!(unescape("a &#x41; &#66; &lt;&unknown;"), "a A B <&unknown;");
        assert_eq!(escape("a<b&c"), "a&lt;b&amp;c");
    }
}
