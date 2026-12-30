//! SVG drawings as pictures. macOS's own picture reader does not know SVG, and what AppKit draws
//! of one is often missing parts. No scripts are run and nothing outside the file is opened: a
//! drawing from the web cannot pull another file into the picture made of it.

use resvg::{tiny_skia, usvg};
use std::sync::{LazyLock, mpsc};
use std::time::Duration;

pub struct Drawing {
    /// The size the drawing says it has.
    pub natural_width: f32,
    pub natural_height: f32,
    pub width: u32,
    pub height: u32,
    /// Red, green, blue and alpha, a byte each, multiplied by alpha.
    pub rgba: Vec<u8>,
}

/// Bigger files are not drawings anyone looks at in a preview.
const MAX_BYTES: usize = 60_000_000;
const MAX_SIDE: u32 = 8192;

/// Read once, when the first drawing with text in it is shown.
static FONTS: LazyLock<usvg::FontdbResolver> = LazyLock::new(|| {
    usvg::FontdbResolver::new(|| {
        let mut db = usvg::fontdb::Database::new();
        db.load_system_fonts();
        // The names web pages use for the Mac's own font.
        let own = db.faces().find(|f| f.families.iter().any(|n| n.0 == "System Font" || n.0 == ".SF NS") && f.style == usvg::fontdb::Style::Normal).cloned();
        if let Some(mut face) = own {
            let language = face.families[0].1;
            face.families = ["-apple-system", "BlinkMacSystemFont", "system-ui", "ui-sans-serif"].map(|n| (n.to_string(), language)).to_vec();
            db.push_face_info(face);
        }
        db
    })
});

fn parse(data: &[u8]) -> Option<usvg::Tree> {
    let resolvers = usvg::Resolvers {
        font: &*FONTS,
        image_href: usvg::ImageHrefResolver { resolve_string: Box::new(|_, _, _| None), ..Default::default() },
    };
    let options = usvg::Options { max_depth: 512, ..Default::default() };
    usvg::Tree::from_data(data, &options, &resolvers).ok()
}

/// Runs `work` with room for deeply nested drawings, and stops waiting for one that never ends.
fn guarded<T: Send + 'static>(work: impl FnOnce() -> Option<T> + Send + 'static) -> Option<T> {
    let (send, receive) = mpsc::channel();
    std::thread::Builder::new()
        .name("svg".into())
        .stack_size(32 << 20)
        .spawn(move || {
            let _ = send.send(work());
        })
        .ok()?;
    receive.recv_timeout(Duration::from_secs(20)).ok()?
}

/// The size a drawing says it has, or None when it cannot be read.
pub fn size(data: Vec<u8>) -> Option<(f32, f32)> {
    if data.len() > MAX_BYTES {
        return None;
    }
    guarded(move || parse(&data).map(|t| (t.size().width(), t.size().height())))
}

/// Draws it so that its longer side has `side` pixels.
pub fn draw(data: Vec<u8>, side: u32) -> Option<Drawing> {
    if data.len() > MAX_BYTES {
        return None;
    }
    guarded(move || {
        let tree = parse(&data)?;
        let (w, h) = (tree.size().width(), tree.size().height());
        let k = side.clamp(1, MAX_SIDE) as f32 / w.max(h);
        let (width, height) = (((w * k).round() as u32).max(1), ((h * k).round() as u32).max(1));
        let mut map = tiny_skia::Pixmap::new(width, height)?;
        let fit = tiny_skia::Transform::from_scale(width as f32 / w, height as f32 / h);
        resvg::render(&tree, fit, &mut map.as_mut());
        Some(Drawing { natural_width: w, natural_height: h, width, height, rgba: map.take() })
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(d: &Drawing, x: u32, y: u32) -> [u8; 4] {
        let i = ((y * d.width + x) * 4) as usize;
        d.rgba[i..i + 4].try_into().unwrap()
    }

    fn svg(inside: &str) -> Vec<u8> {
        format!("<svg xmlns='http://www.w3.org/2000/svg' width='40' height='20'>{inside}</svg>").into_bytes()
    }

    #[test]
    fn drawn_at_the_size_asked_for() {
        let d = draw(svg("<rect width='20' height='20' fill='#f00'/>"), 400).unwrap();
        assert_eq!((d.natural_width, d.natural_height, d.width, d.height), (40.0, 20.0, 400, 200));
        assert_eq!(at(&d, 100, 100), [255, 0, 0, 255]);
        assert_eq!(at(&d, 300, 100), [0, 0, 0, 0], "what is not drawn on stays clear");
    }

    #[test]
    fn size_from_the_view_box() {
        assert_eq!(size(b"<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 12'/>".to_vec()), Some((24.0, 12.0)));
    }

    #[test]
    fn text_in_the_macs_font() {
        let ink = |family: &str| {
            let d = draw(svg(&format!("<text x='2' y='15' font-size='12' font-family='{family}'>Hello</text>")), 400).unwrap();
            assert!(d.rgba.iter().any(|b| *b > 0), "{family} draws nothing");
            d.rgba
        };
        assert_eq!(ink("-apple-system"), ink("system-ui"));
        assert_ne!(ink("-apple-system"), ink("Times New Roman"));
    }

    #[test]
    fn other_files_are_not_opened() {
        let dir = std::env::temp_dir().join(format!("filo-svg-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let other = dir.join("other.svg");
        std::fs::write(&other, svg("<rect width='40' height='20' fill='#0f0'/>")).unwrap();
        let d = draw(svg(&format!("<image width='40' height='20' href='{}'/>", other.display())), 40).unwrap();
        std::fs::remove_dir_all(&dir).unwrap();
        assert!(d.rgba.iter().all(|b| *b == 0));
    }

    #[test]
    fn broken_ones_are_refused() {
        assert!(draw(b"<svg xmlns='http://www.w3.org/2000/svg' width='200'".to_vec(), 100).is_none());
        assert!(draw(b"hello".to_vec(), 100).is_none());
        let deep = "<g>".repeat(5000) + &"</g>".repeat(5000);
        let _ = draw(svg(&deep), 100); // refused or drawn, but it does not take the app down
        // Each group uses the one before ten times over: small as a file, endless when drawn.
        let mut uses = String::from("<g id='a0'><rect width='1' height='1'/></g>");
        for i in 1..12 {
            uses += &format!("<g id='a{i}'>{}</g>", format!("<use href='#a{}'/>", i - 1).repeat(10));
        }
        assert!(draw(svg(&format!("<defs>{uses}</defs><use href='#a11'/>")), 100).is_none());
    }
}
