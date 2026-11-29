//! Port of `lib/models/scan_preset.dart`.

/// Enhancement presets offered in the page editor.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ScanPreset {
    /// "As scanned": ML Kit already applied the filter picked during capture.
    None,
    /// Stored as `auto` so existing library JSON keeps loading.
    Auto,
    Colour,
    Lighten,
    Grayscale,
    BlackWhite,
}

impl ScanPreset {
    pub const ALL: [ScanPreset; 6] = [
        ScanPreset::None,
        ScanPreset::Auto,
        ScanPreset::Colour,
        ScanPreset::Lighten,
        ScanPreset::Grayscale,
        ScanPreset::BlackWhite,
    ];

    /// The id written to the library index.
    pub fn name(self) -> &'static str {
        match self {
            ScanPreset::None => "none",
            ScanPreset::Auto => "auto",
            ScanPreset::Colour => "colour",
            ScanPreset::Lighten => "lighten",
            ScanPreset::Grayscale => "grayscale",
            ScanPreset::BlackWhite => "blackWhite",
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            ScanPreset::None => "As scanned",
            ScanPreset::Auto => "Enhanced",
            ScanPreset::Colour => "Colour",
            ScanPreset::Lighten => "Lighten",
            ScanPreset::Grayscale => "Gray",
            ScanPreset::BlackWhite => "B&W",
        }
    }

    /// Unknown or missing names fall back to `None`, as the original does.
    pub fn from_name(name: Option<&str>) -> ScanPreset {
        match name {
            Some(n) => ScanPreset::ALL
                .into_iter()
                .find(|p| p.name() == n)
                .unwrap_or(ScanPreset::None),
            None => ScanPreset::None,
        }
    }
}
