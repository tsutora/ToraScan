//! The bridge surface.
//!
//! Everything here is a thin, mechanical wrapper over the ported logic: plain
//! numbers, strings and byte buffers, so what `flutter_rust_bridge` generates is
//! a direct call and not a second design. The rules themselves live one layer
//! down, where the recorded cases hold them.

use crate::models::crop_quad::CropQuad;
use crate::models::scan_preset::ScanPreset;
use crate::services::image_pipeline::{self as pipeline, RgbImage};
use crate::services::{auto_crop, library_paths, library_search};

/// A tightly packed RGB8 image. `data.len()` must be `width * height * 3`.
#[derive(Clone, Debug)]
pub struct Rgb {
    pub width: u32,
    pub height: u32,
    pub data: Vec<u8>,
}

impl Rgb {
    fn into_image(self) -> Result<RgbImage, String> {
        RgbImage::new(self.width, self.height, self.data)
    }
}

impl From<RgbImage> for Rgb {
    fn from(image: RgbImage) -> Self {
        Self {
            width: image.width,
            height: image.height,
            data: image.data,
        }
    }
}

/// Applies one preset to an already decoded, resized and rotated page.
pub fn preset(image: Rgb, name: String) -> Result<Rgb, String> {
    let source = image.into_image()?;
    Ok(pipeline::apply_preset(&source, ScanPreset::from_name(Some(&name))).into())
}

/// Rectifies `corners` out of the image (skipped when they cover the whole
/// frame), then applies the preset. This is the one call `EnhanceService` makes.
pub fn process_page(image: Rgb, name: String, corners: Vec<f64>) -> Result<Rgb, String> {
    let source = image.into_image()?;
    let quad = CropQuad::from_values(&corners, 0).map_err(|e| e.to_string())?;
    Ok(pipeline::process_page(&source, ScanPreset::from_name(Some(&name)), Some(&quad)).into())
}

/// Finds the page in an already reduced capture and returns the eight corner
/// values (tl, tr, br, bl), normalized to 0..1.
pub fn detect_crop(image: Rgb) -> Result<Vec<f64>, String> {
    let source = image.into_image()?;
    Ok(auto_crop::detect(&source).values().to_vec())
}

/// A name that is safe to use as a file or directory on every platform.
pub fn safe_name(raw: String, fallback: String) -> String {
    library_paths::safe_name(&raw, &fallback)
}

/// The directory name for an in-app folder, or the unfiled bucket when there is
/// none.
pub fn folder_dir_name(name: Option<String>) -> String {
    library_paths::folder_dir_name(name.as_deref())
}

/// Whether a document title answers a search query.
pub fn name_matches(title: String, query: String) -> bool {
    library_search::name_matches(&title, &query)
}

/// The titles that answer `query`, in the order they were given.
pub fn search_by_name(titles: Vec<String>, query: String) -> Vec<String> {
    let refs: Vec<&str> = titles.iter().map(String::as_str).collect();
    library_search::search_by_name(&refs, &query)
        .into_iter()
        .map(str::to_string)
        .collect()
}

/// The library version, so the Dart side can prove it is talking to this crate.
pub fn version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}