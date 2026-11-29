//! Port of `lib/models/crop_quad.dart`.
//!
//! A quadrilateral in normalized image coordinates (0..1), measured after the
//! capture has been rotated upright. Corners run clockwise from the top-left:
//! 0 = tl, 1 = tr, 2 = br, 3 = bl.

/// Why a quad could not be built or moved.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum QuadError {
    /// The original throws `ArgumentError` unless it is given exactly 8 values.
    WrongLength(usize),
    /// The original's `num.clamp` asserts `lower <= upper`. Corners outside
    /// 0..1 make that impossible, so the original would throw too.
    InvertedClamp,
    /// The original indexes its 8-value list with `corner * 2`, so a corner
    /// past 3 is a `RangeError`.
    CornerOutOfRange(usize),
}

impl std::fmt::Display for QuadError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            QuadError::WrongLength(n) => {
                write!(
                    f,
                    "Invalid value (v): A quad needs exactly 8 values, got {n}"
                )
            }
            QuadError::InvertedClamp => write!(f, "clamp: lower limit exceeds upper limit"),
            QuadError::CornerOutOfRange(i) => write!(f, "RangeError: corner {i} is out of range"),
        }
    }
}

impl std::error::Error for QuadError {}

/// Corner order: top-left, top-right, bottom-right, bottom-left.
pub const CORNER_COUNT: usize = 4;

#[derive(Debug, Clone, PartialEq)]
pub struct CropQuad {
    /// tlX, tlY, trX, trY, brX, brY, blX, blY.
    pub v: [f64; 8],
    /// Clockwise quarter turns applied to the page before the crop is taken.
    pub quarter_turns: i64,
}

impl CropQuad {
    /// The whole frame: the page is used exactly as the scanner returned it.
    pub fn full() -> Self {
        Self {
            v: [0.0, 0.0, 1.0, 0.0, 1.0, 1.0, 0.0, 1.0],
            quarter_turns: 0,
        }
    }

    pub fn from_values(v: &[f64], quarter_turns: i64) -> Result<Self, QuadError> {
        if v.len() != 8 {
            return Err(QuadError::WrongLength(v.len()));
        }
        let mut values = [0.0f64; 8];
        values.copy_from_slice(v);
        Ok(Self {
            v: values,
            // Dart's `%` is Euclidean: -1 % 4 == 3, where Rust's `%` gives -1.
            quarter_turns: quarter_turns.rem_euclid(4),
        })
    }

    pub fn values(&self) -> &[f64; 8] {
        &self.v
    }

    /// Dart's switch falls through to the bottom-left for any corner >= 2's
    /// successor, so 3 and every larger index read the bottom-left corner.
    pub fn x(&self, corner: usize) -> f64 {
        match corner {
            0 => self.v[0],
            1 => self.v[2],
            2 => self.v[4],
            _ => self.v[6],
        }
    }

    pub fn y(&self, corner: usize) -> f64 {
        match corner {
            0 => self.v[1],
            1 => self.v[3],
            2 => self.v[5],
            _ => self.v[7],
        }
    }

    /// True when the quad covers the whole frame, so no resampling is needed.
    pub fn is_full(&self) -> bool {
        self.v[0] <= 0.0005
            && self.v[1] <= 0.0005
            && self.v[2] >= 0.9995
            && self.v[3] <= 0.0005
            && self.v[4] >= 0.9995
            && self.v[5] >= 0.9995
            && self.v[6] <= 0.0005
            && self.v[7] >= 0.9995
    }

    /// The same page, turned a quarter turn to the right.
    pub fn rotated_cw(&self) -> Self {
        let (tlx, tly, trx, try_, brx, bry, blx, bly) = (
            self.v[0], self.v[1], self.v[2], self.v[3], self.v[4], self.v[5], self.v[6], self.v[7],
        );
        Self {
            v: [
                1.0 - bly,
                blx,
                1.0 - tly,
                tlx,
                1.0 - try_,
                trx,
                1.0 - bry,
                brx,
            ],
            quarter_turns: (self.quarter_turns + 1).rem_euclid(4),
        }
    }

    /// The same page, turned a quarter turn to the left.
    pub fn rotated_ccw(&self) -> Self {
        let (tlx, tly, trx, try_, brx, bry, blx, bly) = (
            self.v[0], self.v[1], self.v[2], self.v[3], self.v[4], self.v[5], self.v[6], self.v[7],
        );
        Self {
            v: [
                try_,
                1.0 - trx,
                bry,
                1.0 - brx,
                bly,
                1.0 - blx,
                tly,
                1.0 - tlx,
            ],
            quarter_turns: (self.quarter_turns + 3).rem_euclid(4),
        }
    }

    /// Moves [corners] together by the same delta, clamped so none of them
    /// leaves the frame. Mid-edge handles use this: both corners of an edge
    /// must move identically or the edge deforms instead of sliding.
    pub fn move_corners(&self, corners: &[usize], dx: f64, dy: f64) -> Result<Self, QuadError> {
        if corners.is_empty() {
            return Ok(self.clone());
        }

        let mut min_x = f64::INFINITY;
        let mut max_x = f64::NEG_INFINITY;
        let mut min_y = f64::INFINITY;
        let mut max_y = f64::NEG_INFINITY;
        for &corner in corners {
            let px = self.x(corner);
            let py = self.y(corner);
            if px < min_x {
                min_x = px;
            }
            if px > max_x {
                max_x = px;
            }
            if py < min_y {
                min_y = py;
            }
            if py > max_y {
                max_y = py;
            }
        }

        let cdx = dart_clamp(dx, -min_x, 1.0 - max_x)?;
        let cdy = dart_clamp(dy, -min_y, 1.0 - max_y)?;

        let mut v = self.v;
        for &corner in corners {
            // The original indexes `values` directly, so only 0..3 are legal.
            if corner >= CORNER_COUNT {
                return Err(QuadError::CornerOutOfRange(corner));
            }
            v[corner * 2] += cdx;
            v[corner * 2 + 1] += cdy;
        }
        Self::from_values(&v, self.quarter_turns)
    }

    /// `{'v': [...], 'r': turns}` — the shape stored in the library index.
    pub fn to_json(&self) -> serde_json::Value {
        serde_json::json!({ "v": self.v, "r": self.quarter_turns })
    }

    /// Reads the stored form. Missing, null or malformed data means the whole
    /// frame: documents written before rotation existed simply have no `r`.
    pub fn from_json(json: Option<&serde_json::Value>) -> Result<Self, QuadError> {
        let raw = json.and_then(|j| j.get("v")).and_then(|v| v.as_array());
        let Some(raw) = raw else {
            return Ok(Self::full());
        };
        if raw.len() != 8 {
            return Ok(Self::full());
        }
        let mut v = [0.0f64; 8];
        for (slot, item) in v.iter_mut().zip(raw.iter()) {
            match item.as_f64() {
                Some(n) => *slot = n,
                None => return Ok(Self::full()),
            }
        }
        let turns = json
            .and_then(|j| j.get("r"))
            .and_then(|r| r.as_f64())
            .map(|n| n as i64)
            .unwrap_or(0);
        Self::from_values(&v, turns)
    }
}

/// Dart's `num.clamp`: asserts the bounds are ordered, then pins the value.
fn dart_clamp(value: f64, lower: f64, upper: f64) -> Result<f64, QuadError> {
    match lower.partial_cmp(&upper) {
        Some(std::cmp::Ordering::Less | std::cmp::Ordering::Equal) => {}
        // NaN bounds are unordered, which the original's assertion rejects too.
        _ => return Err(QuadError::InvertedClamp),
    }
    if value < lower {
        Ok(lower)
    } else if value > upper {
        Ok(upper)
    } else {
        Ok(value)
    }
}
