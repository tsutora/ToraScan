//! The small integer helpers `lib/services/image_pipeline.dart` is built from.
//!
//! Every function mirrors the Dart one arithmetic for arithmetic: Dart's `~/`
//! truncates towards zero like Rust's `/`, and its `>>` sign-extends like
//! Rust's `>>` on a signed integer. Accumulators are `i64` because a Dart `int`
//! is 64-bit, and an intermediate that overflows `i32` would wrap here.

/// BT.601 luma, as the original computes it: `(r*299 + g*587 + b*114) ~/ 1000`.
pub fn luma(r: i32, g: i32, b: i32) -> i32 {
    (r * 299 + g * 587 + b * 114) / 1000
}

/// The histogram value at `percent` of the sample population.
pub fn percentile(histogram: &[i64], total: i64, percent: f64) -> usize {
    if total <= 0 || histogram.is_empty() {
        return 0;
    }
    let wanted = ((total as f64 * percent / 100.0).round() as i64).clamp(1, total);
    let mut accumulated = 0i64;
    for (i, &count) in histogram.iter().enumerate() {
        accumulated += count;
        if accumulated >= wanted {
            return i;
        }
    }
    histogram.len() - 1
}

/// True when the middle channel sits clearly above or below both of the others:
/// a green or magenta cast of pigment rather than a plausible light source.
pub fn is_pigment(r: i32, g: i32, b: i32) -> bool {
    (r - g).min(b - g) > 2 || (g - r).min(g - b) > 2
}

/// How much a background colour may be trusted as light rather than pigment.
pub fn pigment_confidence(r: i32, g: i32, b: i32) -> f64 {
    let hi = r.max(g).max(b);
    let lo = r.min(g).min(b);
    if hi <= 1 {
        return 1.0;
    }
    let saturation = (hi - lo) as f64 / hi as f64;
    1.0 - ((saturation - 0.08) / 0.12).clamp(0.0, 1.0)
}

/// Grey-world balance: pull `mean` towards `target` by `strength`, partly.
pub fn balance(target: f64, mean: f64, strength: f64) -> f64 {
    if mean < 1.0 {
        return 1.0;
    }
    let blended = 1.0 + (target / mean - 1.0) * strength;
    blended.clamp(0.9, 1.12)
}

/// Separable box blur over a grid, window clipped at the edges.
pub fn box_blur_int(source: &[i32], width: usize, height: usize, radius: usize) -> Vec<i32> {
    let mut horizontal = vec![0i32; width * height];
    for y in 0..height {
        let row = y * width;
        for x in 0..width {
            let mut acc = 0i64;
            let mut n = 0i64;
            for dx in 0..=2 * radius {
                let px = x as i64 + dx as i64 - radius as i64;
                if px < 0 || px >= width as i64 {
                    continue;
                }
                acc += source[row + px as usize] as i64;
                n += 1;
            }
            horizontal[row + x] = (acc / n) as i32;
        }
    }

    let mut vertical = vec![0i32; width * height];
    for y in 0..height {
        for x in 0..width {
            let mut acc = 0i64;
            let mut n = 0i64;
            for dy in 0..=2 * radius {
                let py = y as i64 + dy as i64 - radius as i64;
                if py < 0 || py >= height as i64 {
                    continue;
                }
                acc += horizontal[py as usize * width + x] as i64;
                n += 1;
            }
            vertical[y * width + x] = (acc / n) as i32;
        }
    }
    vertical
}

/// Morphological max over a clipped window. Values are levels, never negative,
/// so zero is a safe floor.
pub fn dilate_int(source: &[i32], width: usize, height: usize, radius: usize) -> Vec<i32> {
    let mut out = vec![0i32; width * height];
    for y in 0..height {
        let y0 = y.saturating_sub(radius);
        let y1 = if y + radius >= height {
            height - 1
        } else {
            y + radius
        };
        for x in 0..width {
            let x0 = x.saturating_sub(radius);
            let x1 = if x + radius >= width {
                width - 1
            } else {
                x + radius
            };
            let mut best = 0i32;
            for py in y0..=y1 {
                let row = py * width;
                for px in x0..=x1 {
                    let value = source[row + px];
                    if value > best {
                        best = value;
                    }
                }
            }
            out[y * width + x] = best;
        }
    }
    out
}

/// Box blur of `value - reference`, averaged only over cells that carry a
/// weight. A window with no weighted cell comes out neutral.
pub fn weighted_blur(
    value: &[i32],
    reference: &[i32],
    weight: &[i32],
    width: usize,
    height: usize,
    radius: usize,
) -> Vec<i32> {
    let n = width * height;
    let difference: Vec<i32> = (0..n).map(|i| value[i] - reference[i]).collect();

    let mut horizontal = vec![0i32; n];
    let mut horizontal_weight = vec![0i32; n];
    for y in 0..height {
        let row = y * width;
        for x in 0..width {
            let mut sum = 0i64;
            let mut total = 0i64;
            for dx in 0..=2 * radius {
                let px = x as i64 + dx as i64 - radius as i64;
                if px < 0 || px >= width as i64 {
                    continue;
                }
                let px = px as usize;
                let w = weight[row + px];
                if w == 0 {
                    continue;
                }
                sum += difference[row + px] as i64 * w as i64;
                total += w as i64;
            }
            horizontal[row + x] = sum as i32;
            horizontal_weight[row + x] = total as i32;
        }
    }

    let mut out = vec![0i32; n];
    for y in 0..height {
        for x in 0..width {
            let mut sum = 0i64;
            let mut total = 0i64;
            for dy in 0..=2 * radius {
                let py = y as i64 + dy as i64 - radius as i64;
                if py < 0 || py >= height as i64 {
                    continue;
                }
                sum += horizontal[py as usize * width + x] as i64;
                total += horizontal_weight[py as usize * width + x] as i64;
            }
            out[y * width + x] = if total == 0 { 0 } else { (sum / total) as i32 };
        }
    }
    out
}

/// Luma replicated into all three channels.
pub fn to_gray(rgb: &[u8]) -> Vec<u8> {
    let mut out = vec![0u8; rgb.len()];
    for i in (0..rgb.len()).step_by(3) {
        let value = luma(rgb[i] as i32, rgb[i + 1] as i32, rgb[i + 2] as i32);
        out[i] = value as u8;
        out[i + 1] = value as u8;
        out[i + 2] = value as u8;
    }
    out
}

/// Per-channel gain through a 256-entry table, so rounding matches the original.
pub fn apply_gains(rgb: &[u8], gain_r: f64, gain_g: f64, gain_b: f64) -> Vec<u8> {
    let mut table_r = [0u8; 256];
    let mut table_g = [0u8; 256];
    let mut table_b = [0u8; 256];
    for i in 0..256 {
        let v = i as f64;
        table_r[i] = (v * gain_r).round().clamp(0.0, 255.0) as u8;
        table_g[i] = (v * gain_g).round().clamp(0.0, 255.0) as u8;
        table_b[i] = (v * gain_b).round().clamp(0.0, 255.0) as u8;
    }
    let mut out = vec![0u8; rgb.len()];
    for i in (0..rgb.len()).step_by(3) {
        out[i] = table_r[rgb[i] as usize];
        out[i + 1] = table_g[rgb[i + 1] as usize];
        out[i + 2] = table_b[rgb[i + 2] as usize];
    }
    out
}
