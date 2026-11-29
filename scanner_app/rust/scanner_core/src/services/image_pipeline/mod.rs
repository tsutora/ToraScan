//! Port of `lib/services/image_pipeline.dart`.
//!
//! Pure image processing for scanned pages: no Flutter, no codec. The pipeline
//! mirrors a flatbed scanner, in this order:
//!
//!  1. estimate the scene lighting and divide it out (shadow removal)
//!  2. neutralise the colour of the light source (white balance)
//!  3. anchor paper at white and pull ink down to black (contrast)
//!  4. restore a little acutance (unsharp mask)
//!
//! Every tonal operation is a single scalar gain on a pixel, or a curve driven
//! by its luminance, so scaling R, G and B by the same number keeps the hue.
//!
//! The codec is not part of the port (ADR-004): callers hand in RGB8 pixels and
//! get RGB8 pixels back. That is what makes the comparison byte-exact.

mod passes;
mod primitives;

pub use passes::{
    crop_perspective, flatten_illumination, sharpen, stretch_ink, tone_map, vibrance,
    white_balance, FlattenOptions, ToneMapOptions,
};

use crate::models::crop_quad::CropQuad;

/// Documents do not need 12 MP. Capping keeps processing around a second per
/// page while still printing cleanly at A4.
pub const MAX_DIMENSION: u32 = 2400;
pub const JPEG_QUALITY: u8 = 88;

/// A tightly packed RGB8 image: `data.len() == width * height * 3`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RgbImage {
    pub width: u32,
    pub height: u32,
    pub data: Vec<u8>,
}

impl RgbImage {
    /// Builds an image, rejecting a buffer that does not match its dimensions.
    pub fn new(width: u32, height: u32, data: Vec<u8>) -> Result<Self, String> {
        let expected = width as usize * height as usize * 3;
        if data.len() != expected {
            return Err(format!(
                "RGB buffer is {} bytes, {width}x{height} needs {expected}",
                data.len()
            ));
        }
        Ok(Self {
            width,
            height,
            data,
        })
    }

    fn pixels(&self) -> usize {
        self.width as usize * self.height as usize
    }
}

/// The "magic" preset: even lighting, neutral paper, deep ink, colours kept.
pub fn auto(src: &RgbImage) -> RgbImage {
    let flat = flatten_illumination(src, FlattenOptions::default());
    let mapped = tone_map(
        &flat,
        ToneMapOptions {
            saturation: 1.5,
            ..ToneMapOptions::default()
        },
    );
    sharpen(&mapped, 0.45, true)
}

/// Shadow removal that then makes the page's colour the point of the scan.
pub fn colour(src: &RgbImage) -> RgbImage {
    let flat = flatten_illumination(
        src,
        FlattenOptions {
            keep_chroma: true,
            ..FlattenOptions::default()
        },
    );
    let vivid = vibrance(&flat, 2.0);
    sharpen(&vivid, 0.35, true)
}

/// For dark captures and grey paper: like [`auto`], biased brighter.
pub fn lighten(src: &RgbImage) -> RgbImage {
    let flat = flatten_illumination(src, FlattenOptions::default());
    let mapped = tone_map(
        &flat,
        ToneMapOptions {
            white_point: 246.0,
            ink_percentile: 3.0,
            brightness: 1.04,
            ..ToneMapOptions::default()
        },
    );
    sharpen(&mapped, 0.3, false)
}

pub fn gray(src: &RgbImage) -> RgbImage {
    let flat = flatten_illumination(src, FlattenOptions::default());
    let mapped = tone_map(&flat, ToneMapOptions::default());
    RgbImage {
        width: mapped.width,
        height: mapped.height,
        data: primitives::to_gray(&mapped.data),
    }
}

/// Local adaptive threshold (Sauvola-style), which keeps text legible on
/// unevenly lit pages where a global threshold turns whole regions black.
pub fn black_white(src: &RgbImage) -> RgbImage {
    let flat = flatten_illumination(src, FlattenOptions::default());
    let w = flat.width as usize;
    let h = flat.height as usize;
    let bytes = &flat.data;

    // Luma plane, used for both the integral image and the decision.
    let mut luma_plane = vec![0u8; w * h];
    for y in 0..h {
        let row = y * w * 3;
        let out_row = y * w;
        for x in 0..w {
            let i = row + x * 3;
            luma_plane[out_row + x] =
                primitives::luma(bytes[i] as i32, bytes[i + 1] as i32, bytes[i + 2] as i32) as u8;
        }
    }

    const WINDOW: usize = 31;
    const K: f64 = 0.18;
    let integral_stride = w + 1;

    // Summed-area table for O(1) window means. Dart's is a Uint32List, but the
    // four-corner sum below can go negative as an expression, so accumulate in
    // i64 and stay out of wrapping arithmetic.
    let mut integral = vec![0i64; integral_stride * (h + 1)];
    for y in 0..h {
        let mut row_sum = 0i64;
        let row = y * w;
        for x in 0..w {
            row_sum += luma_plane[row + x] as i64;
            integral[(y + 1) * integral_stride + (x + 1)] =
                integral[y * integral_stride + (x + 1)] + row_sum;
        }
    }

    let mut out = vec![0u8; w * h * 3];
    let radius = WINDOW / 2;

    for y in 0..h {
        let y1 = y.saturating_sub(radius);
        let y2 = if y + radius >= h { h - 1 } else { y + radius };
        let out_row = y * w;
        for x in 0..w {
            let x1 = x.saturating_sub(radius);
            let x2 = if x + radius >= w { w - 1 } else { x + radius };

            let area = ((x2 - x1 + 1) * (y2 - y1 + 1)) as f64;
            let sum = integral[(y2 + 1) * integral_stride + (x2 + 1)]
                - integral[y1 * integral_stride + (x2 + 1)]
                - integral[(y2 + 1) * integral_stride + x1]
                + integral[y1 * integral_stride + x1];
            let mean = sum as f64 / area;

            let value = if (luma_plane[out_row + x] as f64) > mean * (1.0 - K) {
                255u8
            } else {
                0u8
            };
            let dest = (out_row + x) * 3;
            out[dest] = value;
            out[dest + 1] = value;
            out[dest + 2] = value;
        }
    }

    RgbImage {
        width: flat.width,
        height: flat.height,
        data: out,
    }
}

/// Composes a preset the way `ImagePipeline.processPreset` does, minus the
/// codec: the caller decodes, resizes, rotates and encodes.
pub fn apply_preset(src: &RgbImage, preset: crate::models::scan_preset::ScanPreset) -> RgbImage {
    use crate::models::scan_preset::ScanPreset;
    match preset {
        ScanPreset::None => src.clone(),
        ScanPreset::Auto => auto(src),
        ScanPreset::Colour => colour(src),
        ScanPreset::Lighten => lighten(src),
        ScanPreset::Grayscale => gray(src),
        ScanPreset::BlackWhite => black_white(src),
    }
}

/// The crop is applied before the preset, on the same pixels the Dart pipeline
/// rectifies, so this helper keeps that order in one place.
pub fn process_page(
    src: &RgbImage,
    preset: crate::models::scan_preset::ScanPreset,
    crop: Option<&CropQuad>,
) -> RgbImage {
    let rectified = match crop {
        Some(quad) => crop_perspective(src, quad),
        None => src.clone(),
    };
    apply_preset(&rectified, preset)
}
