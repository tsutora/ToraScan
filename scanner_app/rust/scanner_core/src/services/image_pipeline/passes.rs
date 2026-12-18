//! The tonal passes. Each one is a faithful translation of the Dart function
//! of the same name, arithmetic for arithmetic; the comments explain *why* the
//! original does what it does, because that is what keeps a later change from
//! breaking the look.

use super::primitives::{
    apply_gains, balance, box_blur_int, dilate_int, is_pigment, luma, percentile,
    pigment_confidence, weighted_blur,
};
use super::{RgbImage, MAX_DIMENSION};

/// Saturation, in the same 0-100 scale as the pixel loop, from which a colour
/// is pigment rather than sensor noise. Grey paper measures 2-6; a printed
/// logo measures 30 and up, so 22 separates them with room to spare.
const PIGMENT_FLOOR: i32 = 22;
use crate::models::crop_quad::CropQuad;

/// Options of [`flatten_illumination`]; the defaults are the original's.
#[derive(Clone, Copy, Debug)]
pub struct FlattenOptions {
    pub scale: usize,
    pub spread: usize,
    pub smooth: usize,
    pub keep_chroma: bool,
}

impl Default for FlattenOptions {
    fn default() -> Self {
        Self {
            scale: 16,
            spread: 2,
            smooth: 2,
            keep_chroma: false,
        }
    }
}

/// Options of [`tone_map`]; the defaults are the original's.
#[derive(Clone, Copy, Debug)]
pub struct ToneMapOptions {
    pub white_point: f64,
    pub ink_percentile: f64,
    pub strength: f64,
    pub brightness: f64,
    pub saturation: f64,
}

impl Default for ToneMapOptions {
    fn default() -> Self {
        Self {
            white_point: 236.0,
            ink_percentile: 1.0,
            strength: 0.4,
            brightness: 1.0,
            saturation: 1.0,
        }
    }
}

/// Removes the low-frequency brightness *and colour* of the scene (a shadow, a
/// lamp on one side of the page) while keeping edges: each pixel is divided by
/// a heavily downsampled estimate of its local paper colour.
pub fn flatten_illumination(src: &RgbImage, opts: FlattenOptions) -> RgbImage {
    let scale = opts.scale.max(1);
    let w = src.width as usize;
    let h = src.height as usize;
    if w < scale * 2 || h < scale * 2 {
        return src.clone();
    }
    let bytes = &src.data;

    let sw = w.div_ceil(scale);
    let sh = h.div_ceil(scale);
    let cells = sw * sh;

    // Pass 1: the *value* in each cell that represents its paper, taken from
    // the cell's brightest channel. Alongside that, the cell keeps a coarse
    // histogram of the same value.
    //
    // The brightest channel, not the darkest: on pigment the two differ, and
    // reading a printed red by its darkest channel says "very dark paper" and
    // then multiplies the whole triple by four, washing the block out pink.
    const CELL_BINS: usize = 32;
    let mut cell_level = vec![0i32; cells];
    let mut cell_tally = vec![0i32; cells * CELL_BINS];
    let mut luma_sum: i64 = 0;
    let mut luma_count: i64 = 0;
    for y in 0..h {
        let row = y * w * 3;
        let cell_row = (y / scale) * sw;
        for x in 0..w {
            let i = row + x * 3;
            let (r, g, b) = (bytes[i] as i32, bytes[i + 1] as i32, bytes[i + 2] as i32);
            luma_sum += luma(r, g, b) as i64;
            luma_count += 1;
            let level = r.max(g).max(b);
            let index = cell_row + x / scale;
            if level > cell_level[index] {
                cell_level[index] = level;
            }
            cell_tally[index * CELL_BINS + (level >> 3) as usize] += 1;
        }
    }
    let grey = if luma_count == 0 {
        200
    } else {
        (luma_sum as f64 / luma_count as f64).round() as i32
    };

    // The brightest *substantial* cluster of the cell, not its brightest pixel:
    // paper sparkles, and a handful of specular fibre highlights per cell is
    // enough to pin a maximum-based estimate at white.
    let mut paper_peak = vec![0i32; cells];
    let mut paper_bin = vec![0i32; cells];
    for index in 0..cells {
        let peak = cell_level[index];
        if peak == 0 {
            continue;
        }
        let base = index * CELL_BINS;
        let mut total: i64 = 0;
        for bin in 0..CELL_BINS {
            total += cell_tally[base + bin] as i64;
        }
        let min_share = (total * 10 / 100).max(1);
        let mut paper_bin_index: i64 = -1;
        for bin in (0..CELL_BINS).rev() {
            if cell_tally[base + bin] as i64 >= min_share {
                paper_bin_index = bin as i64;
                break;
            }
        }
        if paper_bin_index < 0 {
            // No cluster at all: a smooth gradient, or flat paper whose noise
            // has spread over every bin. A low percentile from the top sees the
            // paper there, and the speculars cannot pin it.
            let cut = total * 65 / 100;
            let mut above: i64 = 0;
            paper_bin_index = 0;
            for bin in (0..CELL_BINS).rev() {
                above += cell_tally[base + bin] as i64;
                if above > cut {
                    paper_bin_index = bin as i64;
                    break;
                }
            }
        }
        paper_bin[index] = paper_bin_index as i32;
    }

    // Pass 2: mean RGB of the pixels within `PAPER_SLICE` levels of the cell's
    // brightest one. Averaging whole triples keeps the estimate a colour the
    // paper really has, and drops the noise by sqrt(n).
    const PAPER_SLICE: i32 = 10;
    let mut sum_r = vec![0i64; cells];
    let mut sum_g = vec![0i64; cells];
    let mut sum_b = vec![0i64; cells];
    let mut votes = vec![0i64; cells];
    let mut peak_sum = vec![0i64; cells];
    let mut peak_votes = vec![0i64; cells];
    for y in 0..h {
        let row = y * w * 3;
        let cell_row = (y / scale) * sw;
        for x in 0..w {
            let i = row + x * 3;
            let index = cell_row + x / scale;
            let (r, g, b) = (bytes[i] as i32, bytes[i + 1] as i32, bytes[i + 2] as i32);
            let level = r.max(g).max(b);
            let offset = (level >> 3) - paper_bin[index];
            if (-1..=1).contains(&offset) {
                peak_sum[index] += level as i64;
                peak_votes[index] += 1;
            }
            if level < cell_level[index] - PAPER_SLICE {
                continue;
            }
            sum_r[index] += r as i64;
            sum_g[index] += g as i64;
            sum_b[index] += b as i64;
            votes[index] += 1;
        }
    }

    for i in 0..cells {
        // Every cell has pixels in its modal bin by construction, but a cell
        // that fell entirely into one bin and lost it to the neighbours must
        // still get a level.
        paper_peak[i] = if peak_votes[i] == 0 {
            cell_level[i].min((paper_bin[i] << 3) + 3)
        } else {
            (peak_sum[i] / peak_votes[i]) as i32
        };
    }

    let mut paper_r = vec![0i32; cells];
    let mut paper_g = vec![0i32; cells];
    let mut paper_b = vec![0i32; cells];
    let mut paper_luma = vec![0i32; cells];
    for i in 0..cells {
        let n = votes[i];
        paper_r[i] = if n == 0 { grey } else { (sum_r[i] / n) as i32 };
        paper_g[i] = if n == 0 { grey } else { (sum_g[i] / n) as i32 };
        paper_b[i] = if n == 0 { grey } else { (sum_b[i] / n) as i32 };
        paper_luma[i] = luma(paper_r[i], paper_g[i], paper_b[i]);
    }

    // Brightness. A dilated estimate is monotone across ink, which keeps a
    // solid black block from being lifted into a grey halo, but taken
    // everywhere it also drags a brighter neighbour into a shadow. So the
    // dilation is only trusted where the cell is genuinely darker than its
    // surroundings -- ink and pigment.
    let wide = dilate_int(&paper_peak, sw, sh, 4);
    let filled = dilate_int(&paper_peak, sw, sh, opts.spread);
    let mut local = vec![0i32; cells];
    for i in 0..cells {
        let dark = wide[i] > 0 && paper_peak[i] * 100 < wide[i] * 55;
        local[i] = if dark { filled[i] } else { paper_peak[i] };
    }
    let background = box_blur_int(&local, sw, sh, opts.smooth);

    // Colour: no dilation (that would pull one channel from a neighbour's
    // pigment and invent a colour), a wider blur, and a vote weighted by how
    // much each cell looks like paper.
    let mut cast_weight = vec![0i32; cells];
    for i in 0..cells {
        let (r, g, b) = (paper_r[i], paper_g[i], paper_b[i]);
        let hi = r.max(g).max(b);
        let lo = r.min(g).min(b);
        let saturation = if hi <= 1 { 0 } else { (hi - lo) * 100 / hi };
        let mut weight = ((60 - saturation) as f64 / 22.0).clamp(0.0, 1.0);
        // Magenta / pink / green backgrounds are content, not a cast.
        weight *= pigment_confidence(r, g, b);
        weight *= ((paper_luma[i] - 30) as f64 / 40.0).clamp(0.0, 1.0);
        cast_weight[i] = (weight * 256.0).round() as i32;
    }

    let cast_r = weighted_blur(&paper_r, &paper_luma, &cast_weight, sw, sh, 3);
    let cast_g = weighted_blur(&paper_g, &paper_luma, &cast_weight, sw, sh, 3);
    let cast_b = weighted_blur(&paper_b, &paper_luma, &cast_weight, sw, sh, 3);

    // One cast for the whole page, used by `keep_chroma`. The per-cell estimate
    // above is right for a document: it takes the light out of each shadow. It
    // is wrong for a colour page, because it cannot tell a pale tint that
    // belongs to the paper from a cast laid over it.
    let mut page_cast_r = 1.0f64;
    let mut page_cast_g = 1.0f64;
    let mut page_cast_b = 1.0f64;
    if opts.keep_chroma {
        let mut saturation_histogram = vec![0i64; 101];
        let mut saturation_count: i64 = 0;
        for i in 0..cells {
            let weight = cast_weight[i];
            if weight <= 0 {
                continue;
            }
            let (r, g, b) = (paper_r[i], paper_g[i], paper_b[i]);
            let hi = r.max(g).max(b);
            if hi <= 0 {
                continue;
            }
            let saturation = (hi - r.min(g).min(b)) * 100 / hi;
            saturation_histogram[saturation as usize] += weight as i64;
            saturation_count += weight as i64;
        }
        if saturation_count > 0 {
            let pale = percentile(&saturation_histogram, saturation_count, 10.0) as i32;
            // Among those pale cells, the brightest are the paper itself: a
            // label reflects more light than the printed grid around it, and it
            // is the label that has to come out white.
            let mut pale_luma_histogram = vec![0i64; 256];
            let mut pale_count: i64 = 0;
            for i in 0..cells {
                let weight = cast_weight[i];
                if weight <= 0 {
                    continue;
                }
                let (r, g, b) = (paper_r[i], paper_g[i], paper_b[i]);
                let hi = r.max(g).max(b);
                if hi <= 0 {
                    continue;
                }
                let saturation = (hi - r.min(g).min(b)) * 100 / hi;
                if saturation > pale + 2 {
                    continue;
                }
                pale_luma_histogram[paper_luma[i].clamp(0, 255) as usize] += 1;
                pale_count += 1;
            }
            let bright = if pale_count == 0 {
                255
            } else {
                percentile(&pale_luma_histogram, pale_count, 70.0) as i32
            };

            let mut sum_r = 0.0f64;
            let mut sum_g = 0.0f64;
            let mut sum_b = 0.0f64;
            let mut sum_w = 0.0f64;
            for i in 0..cells {
                let weight = cast_weight[i];
                if weight <= 0 {
                    continue;
                }
                let (r, g, b) = (paper_r[i], paper_g[i], paper_b[i]);
                let hi = r.max(g).max(b);
                if hi <= 0 {
                    continue;
                }
                let saturation = (hi - r.min(g).min(b)) * 100 / hi;
                if saturation > pale + 2 || paper_luma[i] < bright - 10 {
                    continue;
                }
                sum_r += r as f64 * weight as f64;
                sum_g += g as f64 * weight as f64;
                sum_b += b as f64 * weight as f64;
                sum_w += weight as f64;
            }
            if sum_w > 0.0 {
                let r = sum_r / sum_w;
                let g = sum_g / sum_w;
                let b = sum_b / sum_w;
                let page_luma = (r * 299.0 + g * 587.0 + b * 114.0) / 1000.0;
                if page_luma > 20.0 {
                    // Partial, like the per-cell correction: a page that really
                    // is printed on cream stock should come out warm, not blue.
                    page_cast_r = (1.0 + (page_luma / r - 1.0) * 0.8).clamp(0.88, 1.14);
                    page_cast_g = (1.0 + (page_luma / g - 1.0) * 0.8).clamp(0.88, 1.14);
                    page_cast_b = (1.0 + (page_luma / b - 1.0) * 0.8).clamp(0.88, 1.14);
                }
            }
        }
    }

    let mut total: i64 = 0;
    let mut counted: i64 = 0;
    let mut background_histogram = vec![0i64; 256];
    for &level in background.iter().take(cells) {
        if level > 1 {
            total += level as i64;
            counted += 1;
            background_histogram[level.clamp(0, 255) as usize] += 1;
        }
    }
    let mean_background = if counted == 0 {
        200
    } else {
        (total / counted) as i32
    };

    // The level paper sits at is the bright end of the distribution, not its
    // mean: a page with a shadow across a third of it has a mean far below
    // white, and lifting only up to that mean leaves a third of the page grey.
    let paper_level = percentile(&background_histogram, counted, 97.0) as i32;

    // Unless the bright cells are themselves coloured: then the page is a
    // coloured subject, and there is no white to lift to.
    let mut top_r: i64 = 0;
    let mut top_g: i64 = 0;
    let mut top_b: i64 = 0;
    let mut top_count: i64 = 0;
    for i in 0..cells {
        if background[i] >= paper_level && paper_peak[i] > 0 {
            top_r += paper_r[i] as i64;
            top_g += paper_g[i] as i64;
            top_b += paper_b[i] as i64;
            top_count += 1;
        }
    }
    let mut top_saturation = 0.0f64;
    if top_count > 0 {
        top_r /= top_count;
        top_g /= top_count;
        top_b /= top_count;
        let hi = top_r.max(top_g).max(top_b);
        top_saturation = if hi <= 0 {
            0.0
        } else {
            (hi - top_r.min(top_g).min(top_b)) as f64 / hi as f64
        };
    }
    let coloured_subject = top_saturation > 0.25;

    // Paper should land near the page's own white, and a page that is simply
    // underexposed should still be brought up rather than left dark.
    let target = if coloured_subject {
        paper_level
    } else {
        paper_level.max(if mean_background < 215 {
            226
        } else {
            mean_background
        })
    };

    // Per-cell gains, interpolated per pixel below. Applying a whole cell's gain
    // to every pixel inside it keeps three divisions and a square root out of
    // the 4 M pixel loop.
    let mut lift = vec![0i32; cells];
    let mut chroma_lift = vec![0i32; cells];
    let mut gain_r = vec![0i32; cells];
    let mut gain_g = vec![0i32; cells];
    let mut gain_b = vec![0i32; cells];
    for i in 0..cells {
        let background_luma = background[i].clamp(1, 255);
        let factor = (target as f64 / background_luma as f64).clamp(0.55, 4.0);
        lift[i] = (factor * 256.0).round() as i32;

        let red = (background[i] + cast_r[i]).clamp(24, 255);
        let green = (background[i] + cast_g[i]).clamp(24, 255);
        let blue = (background[i] + cast_b[i]).clamp(24, 255);
        let bg_luma = luma(red, green, blue);

        // How much of the local colour is light rather than pigment.
        let hi = red.max(green).max(blue);
        let lo = red.min(green).min(blue);
        let saturation = if hi <= 1 { 0 } else { (hi - lo) * 100 / hi };

        // Chroma is lifted *less* than luminance, and only when lifting: in a
        // shadow the exposure can be raised 4x, and sensor colour noise would
        // be raised with it. A pixel that is actually coloured is not noise,
        // though: past PIGMENT_FLOOR the chroma is lifted as far as the paper
        // around it, or a printed logo in a shadow comes out mud.
        let pigmented = saturation >= PIGMENT_FLOOR;
        let chroma_factor = if factor <= 1.0 || opts.keep_chroma || pigmented {
            factor
        } else {
            factor.powf(0.6).min(1.9)
        };
        chroma_lift[i] = (chroma_factor * 256.0).round() as i32;

        let mut confidence = ((60 - saturation) as f64 / 22.0).clamp(0.0, 1.0);
        confidence *= pigment_confidence(red, green, blue);
        // A dark background cannot be measured reliably enough to correct its
        // colour, so the correction fades out downwards.
        confidence *= ((bg_luma - 30) as f64 / 45.0).clamp(0.0, 1.0);
        if opts.keep_chroma {
            // A colour page's own tint *is* the subject: only a cast strong
            // enough to be a lamp is pulled back to neutral.
            confidence *= ((saturation - 10) as f64 / 12.0).clamp(0.0, 1.0);
        }

        let g_r = (1.0 + (bg_luma as f64 / red as f64 - 1.0) * confidence).clamp(0.84, 1.24);
        let g_g = (1.0 + (bg_luma as f64 / green as f64 - 1.0) * confidence).clamp(0.84, 1.24);
        let g_b = (1.0 + (bg_luma as f64 / blue as f64 - 1.0) * confidence).clamp(0.84, 1.24);
        // The page-wide cast replaces the per-cell one for a colour page, so the
        // tints that make up the page survive it.
        gain_r[i] = ((if opts.keep_chroma { page_cast_r } else { g_r }) * 256.0).round() as i32;
        gain_g[i] = ((if opts.keep_chroma { page_cast_g } else { g_g }) * 256.0).round() as i32;
        gain_b[i] = ((if opts.keep_chroma { page_cast_b } else { g_b }) * 256.0).round() as i32;
    }

    let mut out = vec![0u8; w * h * 3];

    // The gain grid is `scale` times coarser than the page, so a whole block of
    // pixels shares the same four cells. Resolving the column indices once keeps
    // the per-pixel loop down to the interpolation itself.
    let mut col_left = vec![0usize; w];
    let mut col_right = vec![0usize; w];
    let mut col_weight = vec![0i64; w];
    for x in 0..w {
        let cx = (x as f64 / scale as f64 - 0.5).clamp(0.0, sw as f64 - 1.0);
        let x0 = cx.floor() as usize;
        col_left[x] = x0;
        col_right[x] = (x0 + 1).min(sw - 1);
        col_weight[x] = ((cx - x0 as f64) * 256.0).round() as i64;
    }

    for y in 0..h {
        let cy = (y as f64 / scale as f64 - 0.5).clamp(0.0, sh as f64 - 1.0);
        let y0 = cy.floor() as usize;
        let y1 = (y0 + 1).min(sh - 1);
        let wy = ((cy - y0 as f64) * 256.0).round() as i64;
        let row_top = y0 * sw;
        let row_bottom = y1 * sw;
        let row = y * w * 3;
        let out_row = y * w * 3;
        let inv_y = 256 - wy;

        for x in 0..w {
            let x0 = col_left[x];
            let x1 = col_right[x];
            let wx = col_weight[x];
            let inv_x = 256 - wx;

            let mix = |grid: &[i32]| -> i64 {
                ((grid[row_top + x0] as i64 * inv_x + grid[row_top + x1] as i64 * wx) * inv_y
                    + (grid[row_bottom + x0] as i64 * inv_x + grid[row_bottom + x1] as i64 * wx)
                        * wy)
                    >> 16
            };

            let lf = mix(&lift);
            let cf = mix(&chroma_lift);

            let i = row + x * 3;
            let dest = out_row + x * 3;

            // White balance first: it is luma-preserving on the *background*, so
            // the shadow lift below cannot turn a small cast correction into a
            // saturation change.
            let red = ((bytes[i] as i64 * mix(&gain_r)) >> 8) as i32;
            let green = ((bytes[i + 1] as i64 * mix(&gain_g)) >> 8) as i32;
            let blue = ((bytes[i + 2] as i64 * mix(&gain_b)) >> 8) as i32;
            let pixel_luma = luma(red, green, blue);

            let lift_channel = |value: i64| -> u8 { value.clamp(0, 255) as u8 };
            out[dest] =
                lift_channel((pixel_luma as i64 * lf + (red - pixel_luma) as i64 * cf + 128) >> 8);
            out[dest + 1] = lift_channel(
                (pixel_luma as i64 * lf + (green - pixel_luma) as i64 * cf + 128) >> 8,
            );
            out[dest + 2] =
                lift_channel((pixel_luma as i64 * lf + (blue - pixel_luma) as i64 * cf + 128) >> 8);
        }
    }

    RgbImage {
        width: src.width,
        height: src.height,
        data: out,
    }
}

/// Grey-world white balance and the ink anchor, composed into one pass.
pub fn tone_map(src: &RgbImage, opts: ToneMapOptions) -> RgbImage {
    let w = src.width as usize;
    let h = src.height as usize;
    let pixels = src.pixels();
    if pixels == 0 {
        return src.clone();
    }
    let bytes = &src.data;

    // Sampling every fourth pixel is plenty for a grey-world average, and it
    // keeps this statistics pass at a quarter of the cost.
    let mut sum_r = 0.0f64;
    let mut sum_g = 0.0f64;
    let mut sum_b = 0.0f64;
    let mut neutral_count: i64 = 0;
    const SAMPLE_STEP: usize = 4;
    for y in (0..h).step_by(SAMPLE_STEP) {
        let row = y * w * 3;
        for x in (0..w).step_by(SAMPLE_STEP) {
            let i = row + x * 3;
            let (r, g, b) = (bytes[i] as i32, bytes[i + 1] as i32, bytes[i + 2] as i32);
            let hi = r.max(g).max(b);
            let lo = r.min(g).min(b);
            let saturation = if hi <= 0 { 0 } else { (hi - lo) * 100 / hi };
            if saturation > 24 || is_pigment(r, g, b) {
                continue;
            }
            sum_r += r as f64;
            sum_g += g as f64;
            sum_b += b as f64;
            neutral_count += 1;
        }
    }

    let mut gain_r = 1.0f64;
    let mut gain_g = 1.0f64;
    let mut gain_b = 1.0f64;
    let sampled = w.div_ceil(SAMPLE_STEP) * h.div_ceil(SAMPLE_STEP);
    if neutral_count * 8 >= sampled as i64 && neutral_count > 0 {
        let mean_r = sum_r / neutral_count as f64;
        let mean_g = sum_g / neutral_count as f64;
        let mean_b = sum_b / neutral_count as f64;
        let target = (mean_r + mean_g + mean_b) / 3.0;
        gain_r = balance(target, mean_r, opts.strength);
        gain_g = balance(target, mean_g, opts.strength);
        gain_b = balance(target, mean_b, opts.strength);
    }

    let mut table_r = [0i32; 256];
    let mut table_g = [0i32; 256];
    let mut table_b = [0i32; 256];
    for i in 0..256 {
        let v = i as f64;
        table_r[i] = (v * gain_r).round().clamp(0.0, 255.0) as i32;
        table_g[i] = (v * gain_g).round().clamp(0.0, 255.0) as i32;
        table_b[i] = (v * gain_b).round().clamp(0.0, 255.0) as i32;
    }

    // Histogram of the white-balanced page, and a second one restricted to
    // paper-like pixels: a pink page must take its white point from its white
    // margins, not from the pink.
    let mut histogram = vec![0i64; 256];
    let mut paper_histogram = vec![0i64; 256];
    let mut paper_count: i64 = 0;
    for y in 0..h {
        let row = y * w * 3;
        for x in 0..w {
            let i = row + x * 3;
            let (r, g, b) = (bytes[i] as i32, bytes[i + 1] as i32, bytes[i + 2] as i32);
            let (br, bg, bb) = (
                table_r[r as usize],
                table_g[g as usize],
                table_b[b as usize],
            );
            let pixel_luma = luma(br, bg, bb);
            histogram[pixel_luma as usize] += 1;

            let hi = r.max(g).max(b);
            let lo = r.min(g).min(b);
            let saturation = if hi <= 0 { 0 } else { (hi - lo) * 100 / hi };
            if saturation <= 28 && !is_pigment(r, g, b) {
                paper_histogram[pixel_luma as usize] += 1;
                paper_count += 1;
            }
        }
    }

    let black = percentile(&histogram, pixels as i64, opts.ink_percentile) as i32;
    let paper_like = paper_count * 6 >= pixels as i64;
    let paper = percentile(
        if paper_like {
            &paper_histogram
        } else {
            &histogram
        },
        if paper_like {
            paper_count
        } else {
            pixels as i64
        },
        55.0,
    ) as i32;

    // A blank page has no ink to anchor to; brightening it would only blow out
    // the paper, so it keeps the white balance alone.
    let white = if (120..=252).contains(&paper) {
        paper as f64
    } else {
        opts.white_point
    };
    let anchor = black as f64 <= white * 0.62;
    let scale = if anchor {
        (255.0 / (white - black as f64) * opts.brightness).clamp(0.85, 2.6)
    } else {
        1.0
    };

    let mut out = vec![0u8; w * h * 3];
    for y in 0..h {
        let row = y * w * 3;
        let out_row = y * w * 3;
        for x in 0..w {
            let i = row + x * 3;
            let dest = out_row + x * 3;
            let r = table_r[bytes[i] as usize];
            let g = table_g[bytes[i + 1] as usize];
            let b = table_b[bytes[i + 2] as usize];

            let pixel_luma = luma(r, g, b);
            let mapped = ((pixel_luma - black) as f64 * scale)
                .round()
                .clamp(0.0, 255.0);
            // Without ink there is no interval to stretch: `mapped` would be
            // zero for the whole page and turn blank paper black.
            let mut multiplier = if !anchor || pixel_luma <= 0 {
                1.0
            } else {
                mapped / pixel_luma as f64
            };

            // Keep the hue: never scale past the point where the brightest
            // channel clips. Bright pigment then simply keeps its colour.
            let max_channel = r.max(g).max(b);
            if max_channel > 0 {
                let cap = 255.0 / max_channel as f64;
                if multiplier > cap {
                    multiplier = cap;
                }
            }

            let mut red = (r as f64 * multiplier).round().clamp(0.0, 255.0) as i32;
            let mut green = (g as f64 * multiplier).round().clamp(0.0, 255.0) as i32;
            let mut blue = (b as f64 * multiplier).round().clamp(0.0, 255.0) as i32;

            if opts.saturation != 1.0 {
                // Expand chroma around the pixel's own luminance. The factor is
                // the requested one unless a channel would leave [0, 255]; then
                // it is reduced for this pixel so the hue cannot shift.
                let pixel_luma = (red * 299 + green * 587 + blue * 114) as f64 / 1000.0;
                let luma_round = pixel_luma.round() as i32;
                let dr = red - luma_round;
                let dg = green - luma_round;
                let db = blue - luma_round;
                let peak = dr.max(dg).max(db);
                let trough = dr.min(dg).min(db);
                let up = peak.max(0);
                let down = (-trough).max(0);

                // Grey pixels have no chroma to expand, only noise. Ramping the
                // expansion in with existing chroma keeps a slightly shadowed
                // area from turning into coloured blotches.
                let peak_chroma = up.max(down);
                let presence = ((peak_chroma - 16) as f64 / 24.0).clamp(0.0, 1.0);
                let mut factor = 1.0 + (opts.saturation - 1.0) * presence;
                if up > 0 {
                    let room = (255 - luma_round) as f64 / up as f64;
                    if room < factor {
                        factor = room;
                    }
                }
                if down > 0 {
                    let room = luma_round as f64 / down as f64;
                    if room < factor {
                        factor = room;
                    }
                }
                if factor < 1.0 {
                    factor = 1.0;
                }
                if factor > 1.0 {
                    red = (luma_round as f64 + (red - luma_round) as f64 * factor)
                        .round()
                        .clamp(0.0, 255.0) as i32;
                    green = (luma_round as f64 + (green - luma_round) as f64 * factor)
                        .round()
                        .clamp(0.0, 255.0) as i32;
                    blue = (luma_round as f64 + (blue - luma_round) as f64 * factor)
                        .round()
                        .clamp(0.0, 255.0) as i32;
                }
            }

            out[dest] = red as u8;
            out[dest + 1] = green as u8;
            out[dest + 2] = blue as u8;
        }
    }

    RgbImage {
        width: src.width,
        height: src.height,
        data: out,
    }
}

/// Unsharp mask: adds back a fraction of the local detail removed by a small
/// blur. The detail is measured on luminance and added, unchanged, to all three
/// channels, so sharpening cannot create a colour edge.
pub fn sharpen(src: &RgbImage, amount: f64, asymmetric: bool) -> RgbImage {
    if amount <= 0.0 {
        return src.clone();
    }

    let w = src.width as usize;
    let h = src.height as usize;
    let bytes = &src.data;
    let amount256 = (amount * 256.0).round() as i32;

    let mut luma_plane = vec![0u8; w * h];
    for y in 0..h {
        let row = y * w * 3;
        let luma_row = y * w;
        for x in 0..w {
            let i = row + x * 3;
            luma_plane[luma_row + x] =
                luma(bytes[i] as i32, bytes[i + 1] as i32, bytes[i + 2] as i32) as u8;
        }
    }

    let mut out = vec![0u8; w * h * 3];
    for y in 0..h {
        let row = y * w * 3;
        let out_row = y * w * 3;
        let luma_row = y * w;
        let luma_up = (if y > 0 { y - 1 } else { y }) * w;
        let luma_down = (if y < h - 1 { y + 1 } else { y }) * w;

        for x in 0..w {
            let centre = luma_plane[luma_row + x] as i32;
            let soft = (luma_plane[luma_row + (if x > 0 { x - 1 } else { x })] as i32
                + luma_plane[luma_row + (if x < w - 1 { x + 1 } else { x })] as i32
                + luma_plane[luma_up + x] as i32
                + luma_plane[luma_down + x] as i32
                + centre * 2)
                / 6;
            let mut detail = centre - soft;
            if asymmetric {
                if detail < -20 {
                    detail *= 2;
                } else if detail >= -10 {
                    detail /= 2;
                }
            }
            let mut delta = detail * amount256 / 256;
            if delta > 0 && centre > 200 {
                // Never brighten paper towards white: the light side of an ink
                // stroke always has positive detail, and adding even half of it
                // leaves a one-pixel white rim around every letter.
                delta = delta * (255 - centre) / 55;
            }
            let i = row + x * 3;
            let dest = out_row + x * 3;
            out[dest] = (bytes[i] as i32 + delta).clamp(0, 255) as u8;
            out[dest + 1] = (bytes[i + 1] as i32 + delta).clamp(0, 255) as u8;
            out[dest + 2] = (bytes[i + 2] as i32 + delta).clamp(0, 255) as u8;
        }
    }

    RgbImage {
        width: src.width,
        height: src.height,
        data: out,
    }
}

/// Amplifies colour without turning noise into colour: the whole page is
/// measured at a quarter of its size first, so a tint that is really on the
/// paper survives the averaging while per-pixel sensor chroma averages away.
pub fn vibrance(src: &RgbImage, strength: f64) -> RgbImage {
    let w = src.width as usize;
    let h = src.height as usize;
    let bytes = &src.data;

    // Quarter-resolution chroma, two channels: how far red and blue sit from the
    // pixel's luminance. Green is implied, so it does not need storing.
    let gw = (w + 3) >> 2;
    let gh = (h + 3) >> 2;
    let mut chroma_r = vec![0i32; gw * gh];
    let mut chroma_b = vec![0i32; gw * gh];
    let mut votes = vec![0i32; gw * gh];
    for y in 0..h {
        let row = y * w * 3;
        let grid_row = (y >> 2) * gw;
        for x in 0..w {
            let i = row + x * 3;
            let (r, g, b) = (bytes[i] as i32, bytes[i + 1] as i32, bytes[i + 2] as i32);
            let pixel_luma = luma(r, g, b);
            let cell = grid_row + (x >> 2);
            chroma_r[cell] += r - pixel_luma;
            chroma_b[cell] += b - pixel_luma;
            votes[cell] += 1;
        }
    }
    let cells = gw * gh;
    for i in 0..cells {
        let n = votes[i];
        if n > 0 {
            chroma_r[i] = (chroma_r[i] as f64 / n as f64).round() as i32;
            chroma_b[i] = (chroma_b[i] as f64 / n as f64).round() as i32;
        }
    }
    // Two passes: enough to bridge a stamp's dot screen and a cover's paper
    // grain, short enough that a real edge keeps its place.
    let field_r = box_blur_int(&box_blur_int(&chroma_r, gw, gh, 1), gw, gh, 1);
    let field_b = box_blur_int(&box_blur_int(&chroma_b, gw, gh, 1), gw, gh, 1);

    let mut out = vec![0u8; w * h * 3];
    let mut gain = 1.0f64;
    for y in 0..h {
        let row = y * w * 3;
        let out_row = y * w * 3;
        let grid_row = (y >> 2) * gw;
        for x in 0..w {
            // The grid is coarse and already smooth, so the nearest cell is the
            // whole field: interpolating it would only cost time.
            if (x & 3) == 0 {
                let cell = grid_row + (x >> 2);
                let cr = field_r[cell];
                let cb = field_b[cell];
                let magnitude = cr.abs().max(cb.abs());
                // One level is rounding, two is noise; by four the tint is what
                // the page is made of, and it gets the whole boost.
                let presence = ((magnitude - 1) as f64 / 3.0).clamp(0.0, 1.0);
                // Headroom keeps the boost from turning a strong colour into a
                // clipped neon one.
                let headroom = (1.0 - magnitude as f64 / 90.0).clamp(0.35, 1.0);
                gain = 1.0 + (strength - 1.0) * presence * headroom;
            }

            let i = row + x * 3;
            let dest = out_row + x * 3;
            let (r, g, b) = (bytes[i] as i32, bytes[i + 1] as i32, bytes[i + 2] as i32);

            let mut factor = gain;
            if factor > 1.0 {
                let pixel_luma = luma(r, g, b);
                let peak = (r - pixel_luma).max((g - pixel_luma).max(b - pixel_luma));
                let trough = (r - pixel_luma).min((g - pixel_luma).min(b - pixel_luma));
                // Never scale past the point where a channel clips, or a strong
                // colour would shift its hue as it saturates.
                if peak > 0 {
                    let room = (255 - pixel_luma) as f64 / peak as f64;
                    if room < factor {
                        factor = room;
                    }
                }
                if trough < 0 {
                    let room = pixel_luma as f64 / -trough as f64;
                    if room < factor {
                        factor = room;
                    }
                }
                if factor > 1.0 {
                    out[dest] = (pixel_luma as f64 + (r - pixel_luma) as f64 * factor)
                        .round()
                        .clamp(0.0, 255.0) as u8;
                    out[dest + 1] = (pixel_luma as f64 + (g - pixel_luma) as f64 * factor)
                        .round()
                        .clamp(0.0, 255.0) as u8;
                    out[dest + 2] = (pixel_luma as f64 + (b - pixel_luma) as f64 * factor)
                        .round()
                        .clamp(0.0, 255.0) as u8;
                    continue;
                }
            }
            out[dest] = r as u8;
            out[dest + 1] = g as u8;
            out[dest + 2] = b as u8;
        }
    }

    RgbImage {
        width: src.width,
        height: src.height,
        data: out,
    }
}

/// Rectifies `quad` out of `src` into an upright rectangle.
///
/// This is a real perspective transform (a homography, Heckbert's method), not
/// a bounding-box crop, so a page whose corners were dragged out of square
/// still comes back with parallel edges and right angles. The output size
/// follows the quad's average edge lengths, which preserves the aspect ratio.
pub fn crop_perspective(src: &RgbImage, quad: &CropQuad) -> RgbImage {
    if quad.is_full() {
        return src.clone();
    }

    let sw = src.width as f64;
    let sh = src.height as f64;

    // Quad corners in source pixel coordinates.
    let x0 = quad.v[0] * sw;
    let y0 = quad.v[1] * sh;
    let x1 = quad.v[2] * sw;
    let y1 = quad.v[3] * sh;
    let x2 = quad.v[4] * sw;
    let y2 = quad.v[5] * sh;
    let x3 = quad.v[6] * sw;
    let y3 = quad.v[7] * sh;

    let top = length(x0, y0, x1, y1);
    let bottom = length(x3, y3, x2, y2);
    let left = length(x0, y0, x3, y3);
    let right = length(x1, y1, x2, y2);

    let out_w = (((top + bottom) / 2.0).round() as i64).clamp(1, MAX_DIMENSION as i64) as usize;
    let out_h = (((left + right) / 2.0).round() as i64).clamp(1, MAX_DIMENSION as i64) as usize;

    // Homography mapping the unit square onto the quad.
    let dx1 = x1 - x2;
    let dx2 = x3 - x2;
    let dx3 = x0 - x1 + x2 - x3;
    let dy1 = y1 - y2;
    let dy2 = y3 - y2;
    let dy3 = y0 - y1 + y2 - y3;

    let den = dx1 * dy2 - dx2 * dy1;
    let affine = dx3.abs() < 1e-9 && dy3.abs() < 1e-9;

    let mut a = x1 - x0;
    let mut b = x3 - x0;
    let c = x0;
    let mut d = y1 - y0;
    let mut e = y3 - y0;
    let f = y0;
    let mut g = 0.0f64;
    let mut h = 0.0f64;

    if !affine && den.abs() > 1e-12 {
        g = (dx3 * dy2 - dx2 * dy3) / den;
        h = (dx1 * dy3 - dx3 * dy1) / den;
        a = x1 - x0 + g * x1;
        b = x3 - x0 + h * x3;
        d = y1 - y0 + g * y1;
        e = y3 - y0 + h * y3;
    }

    let source_w = src.width as usize;
    let source_h = src.height as usize;
    let source = &src.data;
    let mut out = vec![0u8; out_w * out_h * 3];

    for py in 0..out_h {
        let v = (py as f64 + 0.5) / out_h as f64;
        for px in 0..out_w {
            let u = (px as f64 + 0.5) / out_w as f64;

            let w = g * u + h * v + 1.0;
            let fx = (a * u + b * v + c) / w - 0.5;
            let fy = (d * u + e * v + f) / w - 0.5;

            let cx = fx.clamp(0.0, (source_w - 1) as f64);
            let cy = fy.clamp(0.0, (source_h - 1) as f64);

            let x0i = cx.floor() as usize;
            let y0i = cy.floor() as usize;
            let x1i = if x0i + 1 >= source_w {
                source_w - 1
            } else {
                x0i + 1
            };
            let y1i = if y0i + 1 >= source_h {
                source_h - 1
            } else {
                y0i + 1
            };
            let tx = cx - x0i as f64;
            let ty = cy - y0i as f64;

            let row_top = y0i * source_w * 3;
            let row_bottom = y1i * source_w * 3;
            let col_left = x0i * 3;
            let col_right = x1i * 3;

            let i00 = row_top + col_left;
            let i10 = row_top + col_right;
            let i01 = row_bottom + col_left;
            let i11 = row_bottom + col_right;

            let dest = (py * out_w + px) * 3;
            for ch in 0..3 {
                let top_value = source[i00 + ch] as f64
                    + (source[i10 + ch] as f64 - source[i00 + ch] as f64) * tx;
                let bottom_value = source[i01 + ch] as f64
                    + (source[i11 + ch] as f64 - source[i01 + ch] as f64) * tx;
                let value = top_value + (bottom_value - top_value) * ty;
                out[dest + ch] = value.round().clamp(0.0, 255.0) as u8;
            }
        }
    }

    RgbImage {
        width: out_w as u32,
        height: out_h as u32,
        data: out,
    }
}

fn length(x0: f64, y0: f64, x1: f64, y1: f64) -> f64 {
    let dx = x1 - x0;
    let dy = y1 - y0;
    (dx * dx + dy * dy).sqrt()
}

/// Grey-world assumption: pull the average colour towards neutral. Strength is
/// deliberately partial so a deliberately coloured document survives.
pub fn white_balance(src: &RgbImage, strength: f64) -> RgbImage {
    let w = src.width as usize;
    let h = src.height as usize;
    let bytes = &src.data;

    let mut sum_r = 0.0f64;
    let mut sum_g = 0.0f64;
    let mut sum_b = 0.0f64;
    let mut samples: i64 = 0;

    for y in (0..h).step_by(2) {
        let row = y * w * 3;
        for x in (0..w).step_by(2) {
            let i = row + x * 3;
            let (r, g, b) = (bytes[i] as i32, bytes[i + 1] as i32, bytes[i + 2] as i32);
            let hi = r.max(g).max(b);
            let lo = r.min(g).min(b);
            let saturation = if hi <= 0 { 0 } else { (hi - lo) * 100 / hi };
            if saturation > 24 || is_pigment(r, g, b) {
                continue;
            }
            sum_r += r as f64;
            sum_g += g as f64;
            sum_b += b as f64;
            samples += 1;
        }
    }
    if samples == 0 {
        return src.clone();
    }

    let mean_r = sum_r / samples as f64;
    let mean_g = sum_g / samples as f64;
    let mean_b = sum_b / samples as f64;
    let target = (mean_r + mean_g + mean_b) / 3.0;

    let gain_r = balance(target, mean_r, strength);
    let gain_g = balance(target, mean_g, strength);
    let gain_b = balance(target, mean_b, strength);

    if gain_r == 1.0 && gain_g == 1.0 && gain_b == 1.0 {
        return src.clone();
    }

    RgbImage {
        width: src.width,
        height: src.height,
        data: apply_gains(bytes, gain_r, gain_g, gain_b),
    }
}

/// Anchors paper at white and maps real ink to black. Unlike a percentile
/// stretch of the whole histogram, a blank page has no ink to find, and is left
/// untouched instead of being crushed.
pub fn stretch_ink(src: &RgbImage, white_point: f64, ink_percentile: f64) -> RgbImage {
    tone_map(
        src,
        ToneMapOptions {
            white_point,
            ink_percentile,
            strength: 0.0,
            ..ToneMapOptions::default()
        },
    )
}
