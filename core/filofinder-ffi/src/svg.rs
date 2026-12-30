//! Swift-facing API of SVG drawings.

#[derive(uniffi::Record)]
pub struct SvgDrawing {
    /// The size the drawing says it has.
    pub natural_width: f32,
    pub natural_height: f32,
    pub width: u32,
    pub height: u32,
    /// Red, green, blue and alpha, a byte each, multiplied by alpha.
    pub rgba: Vec<u8>,
}

#[derive(uniffi::Record)]
pub struct SvgSize {
    pub width: f32,
    pub height: f32,
}

/// The drawing as a picture whose longer side has `side` pixels; None when it cannot be read.
#[uniffi::export]
pub fn svg_draw(data: Vec<u8>, side: u32) -> Option<SvgDrawing> {
    filofinder_core::svg::draw(data, side).map(|d| SvgDrawing {
        natural_width: d.natural_width,
        natural_height: d.natural_height,
        width: d.width,
        height: d.height,
        rgba: d.rgba,
    })
}

#[uniffi::export]
pub fn svg_size(data: Vec<u8>) -> Option<SvgSize> {
    filofinder_core::svg::size(data).map(|(width, height)| SvgSize { width, height })
}
