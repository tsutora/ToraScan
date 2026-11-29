//! Port of `lib/services/auto_crop.dart`.
//!
//! Finds the page inside a camera capture, so a batch shot can be cropped the
//! moment it is taken instead of waiting for the user to drag eight handles.
//!
//! The page is almost always the largest bright *and colourless* region of the
//! frame, so the image is scored by brightness weighted by neutrality (which
//! separates white paper from a bright gold envelope or a wooden desk), blurred
//! (which closes the holes text punches in the paper), split with a short ladder
//! of thresholds around Otsu's, and the largest connected regions are reduced to
//! their convex hulls. The four extreme points of the best hull are the corners.
//!
//! It is a heuristic, not a guarantee: when the page cannot be separated from
//! its background the full frame is returned, which is always safe because the
//! crop screen lets the user pull the edges in afterwards.
//!
//! The analysis runs on a small copy. That resize stays in Dart with the rest
//! of the codec and resampler work (ADR-004); this module takes the already
//! reduced RGB image, which is what makes the result comparable byte for byte.

use super::image_pipeline::RgbImage;
use crate::models::crop_quad::CropQuad;

/// The analysis runs on a small copy; the quad is normalized, so the result
/// applies to the full-resolution capture.
pub const ANALYSIS_EDGE: u32 = 220;

/// Below this share of the frame the "page" is too small to be believable.
pub const MIN_COVERAGE: f64 = 0.18;

/// Above this share of the frame the detection is probably the background.
pub const MAX_COVERAGE: f64 = 0.99;

/// How sharp a step the quad's border must sit on, as a fraction of full scale.
pub const MIN_EDGE_SCORE: f64 = 0.05;

/// How many of the largest bright regions are considered as page candidates.
pub const CANDIDATES: usize = 3;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Point {
    x: i32,
    y: i32,
}

/// Detects the page in an already decoded, upright and reduced image.
pub fn detect(src: &RgbImage) -> CropQuad {
    let w = src.width as usize;
    let h = src.height as usize;
    if w < 24 || h < 24 {
        return CropQuad::full();
    }
    let bytes = &src.data;

    // "Paperness": bright *and* neutral. Brightness alone cannot separate a
    // white sheet from a gold envelope or a wooden desk, which are as bright as
    // the paper; paper is the one bright thing in the frame that is also nearly
    // colourless.
    let mut paperness = vec![0u8; w * h];
    let mut luma = vec![0u8; w * h];
    for y in 0..h {
        for x in 0..w {
            let i = (y * w + x) * 3;
            let (r, g, b) = (bytes[i] as f64, bytes[i + 1] as f64, bytes[i + 2] as f64);
            let hi = r.max(g).max(b);
            let lo = r.min(g).min(b);
            let saturation = if hi <= 0.0 { 0.0 } else { (hi - lo) / hi };
            let neutral = ((0.34 - saturation) / 0.18).clamp(0.0, 1.0);
            let value = r * 0.299 + g * 0.587 + b * 0.114;
            paperness[y * w + x] = (value * neutral).round().clamp(0.0, 255.0) as u8;
            luma[y * w + x] = value.round().clamp(0.0, 255.0) as u8;
        }
    }

    // Blurring closes the letter-sized holes so the paper reads as one blob.
    let paper_blur = box_blur(&paperness, w, h, 2);
    // A page is not always white. A pink form or a coloured cover scores near
    // zero on paperness, so pure brightness is analysed too and the edge score
    // decides which candidate really sits on a paper edge.
    let luma_blur = box_blur(&luma, w, h, 2);

    let mut best: Option<CropQuad> = None;
    let mut best_score = 0.0f64;

    for blurred in [&paper_blur, &luma_blur] {
        // A single global threshold is not enough: the histogram of a real
        // capture has three humps, and Otsu splits between the darkest two, so a
        // bright desk joins the page. Rather than guess which hump is the page,
        // try a short ladder of thresholds and let the edge score decide.
        let mut histogram = vec![0i64; 256];
        for &value in blurred.iter() {
            histogram[value as usize] += 1;
        }
        let base = otsu(blurred);
        let bright = percentile(&histogram, blurred.len() as i64, 95.0) as i32;
        let mut ladder: Vec<i32> = [
            base,
            base + ((bright - base) as f64 * 0.25).round() as i32,
            base + ((bright - base) as f64 * 0.45).round() as i32,
            base + ((bright - base) as f64 * 0.65).round() as i32,
            base + ((bright - base) as f64 * 0.82).round() as i32,
        ]
        .into_iter()
        .filter(|t| *t > 0)
        .collect();
        ladder.sort_unstable();
        ladder.dedup();

        for threshold in ladder {
            let mask: Vec<u8> = blurred
                .iter()
                .map(|&v| if v as i32 >= threshold { 1 } else { 0 })
                .collect();

            for boundary in largest_boundaries(&mask, w, h) {
                if boundary.len() < 8 {
                    continue;
                }
                let hull = convex_hull(&boundary);
                if hull.len() < 4 {
                    continue;
                }

                let tl = extreme(&hull, |p| (p.x + p.y) as f64, false);
                let br = extreme(&hull, |p| (p.x + p.y) as f64, true);
                let tr = extreme(&hull, |p| (p.x - p.y) as f64, true);
                let bl = extreme(&hull, |p| (p.x - p.y) as f64, false);

                let quad = [tl, tr, br, bl];
                let area = polygon_area(&quad).abs();
                let coverage = area / (w * h) as f64;
                if coverage < MIN_COVERAGE || coverage > MAX_COVERAGE {
                    continue;
                }
                if !is_convex(&quad) {
                    continue;
                }

                let score = edge_score(&luma, w, h, &quad);
                if interior_luma(&luma, w, h, &quad) < 120.0 {
                    continue;
                }
                if score > best_score {
                    best_score = score;
                    let normalise = |value: i32, edge: usize| value as f64 / (edge - 1) as f64;
                    best = CropQuad::from_values(
                        &[
                            normalise(tl.x, w),
                            normalise(tl.y, h),
                            normalise(tr.x, w),
                            normalise(tr.y, h),
                            normalise(br.x, w),
                            normalise(br.y, h),
                            normalise(bl.x, w),
                            normalise(bl.y, h),
                        ],
                        0,
                    )
                    .ok();
                }
            }
        }
    }

    // Below this the "edge" is a smooth ramp rather than the step a page border
    // makes, so there is no page to find and the frame is left whole.
    match best {
        Some(quad) if best_score >= MIN_EDGE_SCORE => expand(&quad, 0.008),
        _ => CropQuad::full(),
    }
}

fn extreme(hull: &[Point], score: impl Fn(&Point) -> f64, largest: bool) -> Point {
    let mut best = hull[0];
    let mut best_score = score(&best);
    for point in &hull[1..] {
        let value = score(point);
        if (largest && value > best_score) || (!largest && value < best_score) {
            best = *point;
            best_score = value;
        }
    }
    best
}

/// Boundary pixels of the largest bright regions, biggest first.
fn largest_boundaries(mask: &[u8], w: usize, h: usize) -> Vec<Vec<Point>> {
    let mut labels = vec![-1i32; w * h];
    let mut queue = vec![0usize; w * h];
    let mut sizes: Vec<i64> = Vec::new();
    let mut next_label = 0i32;

    for start in 0..mask.len() {
        if mask[start] == 0 || labels[start] != -1 {
            continue;
        }

        let label = next_label;
        next_label += 1;
        let mut head = 0usize;
        let mut tail = 0usize;
        let mut size = 0i64;
        queue[tail] = start;
        tail += 1;
        labels[start] = label;

        while head < tail {
            let index = queue[head];
            head += 1;
            size += 1;
            let x = index % w;
            let y = index / w;

            if x > 0 {
                let n = index - 1;
                if mask[n] == 1 && labels[n] == -1 {
                    labels[n] = label;
                    queue[tail] = n;
                    tail += 1;
                }
            }
            if x + 1 < w {
                let n = index + 1;
                if mask[n] == 1 && labels[n] == -1 {
                    labels[n] = label;
                    queue[tail] = n;
                    tail += 1;
                }
            }
            if y > 0 {
                let n = index - w;
                if mask[n] == 1 && labels[n] == -1 {
                    labels[n] = label;
                    queue[tail] = n;
                    tail += 1;
                }
            }
            if y + 1 < h {
                let n = index + w;
                if mask[n] == 1 && labels[n] == -1 {
                    labels[n] = label;
                    queue[tail] = n;
                    tail += 1;
                }
            }
        }

        sizes.push(size);
    }

    if sizes.is_empty() {
        return Vec::new();
    }

    // Biggest first. Equal sizes keep the order they were discovered in, which
    // is what a stable sort gives; Dart's `sort` is not stable, so a tie is the
    // one place the two could disagree, and a tie means two regions of exactly
    // the same size, which the edge score then has to separate anyway.
    let mut order: Vec<usize> = (0..sizes.len()).collect();
    order.sort_by(|a, b| sizes[*b].cmp(&sizes[*a]).then(a.cmp(b)));

    let mut boundaries: Vec<Vec<Point>> = Vec::new();
    for &label in order.iter().take(CANDIDATES) {
        let label = label as i32;
        let mut boundary: Vec<Point> = Vec::new();
        for y in 0..h {
            for x in 0..w {
                let index = y * w + x;
                if labels[index] != label {
                    continue;
                }
                let edge = x == 0
                    || y == 0
                    || x == w - 1
                    || y == h - 1
                    || labels[index - 1] != label
                    || labels[index + 1] != label
                    || labels[index - w] != label
                    || labels[index + w] != label;
                if edge {
                    boundary.push(Point {
                        x: x as i32,
                        y: y as i32,
                    });
                }
            }
        }
        boundaries.push(boundary);
    }
    boundaries
}

/// How sharply the scene changes across the quad's four edges.
///
/// On a real page border one sample lands on paper and the other on the desk, so
/// the difference is large; a border invented by a threshold has almost none.
fn edge_score(luma: &[u8], w: usize, h: usize, quad: &[Point; 4]) -> f64 {
    const SAMPLES: usize = 40;
    const REACH: f64 = 2.0;
    let mut total = 0.0f64;
    let mut counted = 0i64;

    for e in 0..4 {
        let a = quad[e];
        let b = quad[(e + 1) % 4];
        let dx = (b.x - a.x) as f64;
        let dy = (b.y - a.y) as f64;
        let length = (dx * dx + dy * dy).sqrt();
        if length < 1.0 {
            continue;
        }
        // Unit normal to this edge.
        let nx = -dy / length;
        let ny = dx / length;

        for i in 1..SAMPLES {
            let t = i as f64 / SAMPLES as f64;
            let px = a.x as f64 + dx * t;
            let py = a.y as f64 + dy * t;
            let one = luma_at(luma, w, h, px + nx * REACH, py + ny * REACH);
            let other = luma_at(luma, w, h, px - nx * REACH, py - ny * REACH);
            // A sample outside the frame is no evidence either way: a page
            // photographed right up to the edge has two borders with nothing
            // beyond them.
            if one < 0 || other < 0 {
                continue;
            }
            total += (one - other).abs() as f64;
            counted += 1;
        }
    }
    if counted < 8 {
        return 0.0;
    }
    total / counted as f64 / 255.0
}

/// Mean luminance sampled on a grid inside the quad: a page is a bright surface,
/// where a laptop screen in a dark room is a sharp but dark page-shaped region.
fn interior_luma(luma: &[u8], w: usize, h: usize, quad: &[Point; 4]) -> f64 {
    const STEPS: usize = 12;
    let mut total = 0.0f64;
    let mut counted = 0i64;
    for gy in 1..STEPS {
        for gx in 1..STEPS {
            let u = gx as f64 / STEPS as f64;
            let v = gy as f64 / STEPS as f64;
            // Bilinear interpolation of the four corners.
            let top_x = quad[0].x as f64 + (quad[1].x - quad[0].x) as f64 * u;
            let top_y = quad[0].y as f64 + (quad[1].y - quad[0].y) as f64 * u;
            let bottom_x = quad[3].x as f64 + (quad[2].x - quad[3].x) as f64 * u;
            let bottom_y = quad[3].y as f64 + (quad[2].y - quad[3].y) as f64 * u;
            let value = luma_at(
                luma,
                w,
                h,
                top_x + (bottom_x - top_x) * v,
                top_y + (bottom_y - top_y) * v,
            );
            if value < 0 {
                continue;
            }
            total += value as f64;
            counted += 1;
        }
    }
    if counted == 0 {
        0.0
    } else {
        total / counted as f64
    }
}

/// Grows a quad by `amount` around its centre, then clamps it to the frame. The
/// blur moves the thresholded border a pixel or two inside the true edge, and
/// growing by a hair keeps the page's own margin.
fn expand(quad: &CropQuad, amount: f64) -> CropQuad {
    let scale = 1.0 + amount;
    let cx = (quad.v[0] + quad.v[2] + quad.v[4] + quad.v[6]) / 4.0;
    let cy = (quad.v[1] + quad.v[3] + quad.v[5] + quad.v[7]) / 4.0;
    let grow = |value: f64, centre: f64| (centre + (value - centre) * scale).clamp(0.0, 1.0);
    let mut values = [0.0f64; 8];
    for corner in 0..4 {
        values[corner * 2] = grow(quad.v[corner * 2], cx);
        values[corner * 2 + 1] = grow(quad.v[corner * 2 + 1], cy);
    }
    // INFALLIBLE: `values` is exactly the 8 a quad takes.
    CropQuad::from_values(&values, quad.quarter_turns).unwrap_or_else(|_| CropQuad::full())
}

/// Nearest-pixel luminance, or -1 outside the image.
fn luma_at(luma: &[u8], w: usize, h: usize, x: f64, y: f64) -> i32 {
    let px = x.round() as i64;
    let py = y.round() as i64;
    if px < 0 || py < 0 || px >= w as i64 || py >= h as i64 {
        return -1;
    }
    luma[py as usize * w + px as usize] as i32
}

fn percentile(histogram: &[i64], total: i64, percent: f64) -> usize {
    let wanted = ((total as f64 * percent / 100.0).round() as i64).clamp(1, total);
    let mut acc = 0i64;
    for (i, &count) in histogram.iter().enumerate() {
        acc += count;
        if acc >= wanted {
            return i;
        }
    }
    histogram.len() - 1
}

/// Andrew's monotone chain.
fn convex_hull(points: &[Point]) -> Vec<Point> {
    let mut sorted = points.to_vec();
    sorted.sort_by(|a, b| {
        if a.x == b.x {
            a.y.cmp(&b.y)
        } else {
            a.x.cmp(&b.x)
        }
    });

    let mut lower: Vec<Point> = Vec::new();
    for point in &sorted {
        while lower.len() >= 2 && cross(lower[lower.len() - 2], lower[lower.len() - 1], *point) <= 0
        {
            lower.pop();
        }
        lower.push(*point);
    }

    let mut upper: Vec<Point> = Vec::new();
    for point in sorted.iter().rev() {
        while upper.len() >= 2 && cross(upper[upper.len() - 2], upper[upper.len() - 1], *point) <= 0
        {
            upper.pop();
        }
        upper.push(*point);
    }

    lower.pop();
    upper.pop();
    lower.extend(upper);
    lower
}

fn cross(o: Point, a: Point, b: Point) -> i64 {
    (a.x - o.x) as i64 * (b.y - o.y) as i64 - (a.y - o.y) as i64 * (b.x - o.x) as i64
}

fn polygon_area(points: &[Point; 4]) -> f64 {
    let mut sum = 0i64;
    for i in 0..points.len() {
        let a = points[i];
        let b = points[(i + 1) % points.len()];
        sum += a.x as i64 * b.y as i64 - b.x as i64 * a.y as i64;
    }
    sum as f64 / 2.0
}

/// True when the four corners run one way round without folding over.
fn is_convex(quad: &[Point; 4]) -> bool {
    let mut sign = 0i32;
    for i in 0..quad.len() {
        let value = cross(
            quad[i],
            quad[(i + 1) % quad.len()],
            quad[(i + 2) % quad.len()],
        );
        if value == 0 {
            return false;
        }
        let next = if value > 0 { 1 } else { -1 };
        if sign == 0 {
            sign = next;
        } else if sign != next {
            return false;
        }
    }
    true
}

fn otsu(values: &[u8]) -> i32 {
    let mut histogram = vec![0i64; 256];
    for &value in values {
        histogram[value as usize] += 1;
    }

    let total = values.len() as i64;
    let mut sum = 0.0f64;
    for (i, &count) in histogram.iter().enumerate() {
        sum += i as f64 * count as f64;
    }

    let mut sum_background = 0.0f64;
    let mut weight_background = 0i64;
    let mut best = -1.0f64;
    let mut threshold = 128i32;

    for (i, &count) in histogram.iter().enumerate() {
        weight_background += count;
        if weight_background == 0 {
            continue;
        }
        let weight_foreground = total - weight_background;
        if weight_foreground == 0 {
            break;
        }
        sum_background += i as f64 * count as f64;
        let mean_background = sum_background / weight_background as f64;
        let mean_foreground = (sum - sum_background) / weight_foreground as f64;
        let between = weight_background as f64
            * weight_foreground as f64
            * (mean_background - mean_foreground)
            * (mean_background - mean_foreground);
        if between > best {
            best = between;
            threshold = i as i32;
        }
    }
    threshold
}

/// Separable box blur with a sliding window, exactly as the original: the
/// window is `[x-radius, x+radius]` clipped at the edges, and the running count
/// is what keeps the edge pixels honest.
fn box_blur(source: &[u8], w: usize, h: usize, radius: usize) -> Vec<u8> {
    let mut horizontal = vec![0u8; w * h];
    for y in 0..h {
        let mut acc = 0i64;
        let mut count = 0i64;
        let mut x = -(radius as i64);
        while x < (w + radius) as i64 {
            let add = x + radius as i64;
            if add < w as i64 {
                acc += source[y * w + add as usize] as i64;
                count += 1;
            }
            let remove = x - radius as i64 - 1;
            if remove >= 0 {
                acc -= source[y * w + remove as usize] as i64;
                count -= 1;
            }
            if x >= 0 && x < w as i64 {
                horizontal[y * w + x as usize] = (acc / count.max(1)) as u8;
            }
            x += 1;
        }
    }

    let mut vertical = vec![0u8; w * h];
    for x in 0..w {
        let mut acc = 0i64;
        let mut count = 0i64;
        let mut y = -(radius as i64);
        while y < (h + radius) as i64 {
            let add = y + radius as i64;
            if add < h as i64 {
                acc += horizontal[add as usize * w + x] as i64;
                count += 1;
            }
            let remove = y - radius as i64 - 1;
            if remove >= 0 {
                acc -= horizontal[remove as usize * w + x] as i64;
                count -= 1;
            }
            if y >= 0 && y < h as i64 {
                vertical[y as usize * w + x] = (acc / count.max(1)) as u8;
            }
            y += 1;
        }
    }
    vertical
}
