//! Port of `lib/models/save_quality.dart`.

/// How much detail a saved scan keeps.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SaveQuality {
    Original,
    High,
    Balanced,
    Small,
}

impl SaveQuality {
    pub const ALL: [SaveQuality; 4] = [
        SaveQuality::Original,
        SaveQuality::High,
        SaveQuality::Balanced,
        SaveQuality::Small,
    ];

    pub fn name(self) -> &'static str {
        match self {
            SaveQuality::Original => "original",
            SaveQuality::High => "high",
            SaveQuality::Balanced => "balanced",
            SaveQuality::Small => "small",
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            SaveQuality::Original => "Original",
            SaveQuality::High => "High",
            SaveQuality::Balanced => "Balanced",
            SaveQuality::Small => "Small",
        }
    }

    pub fn description(self) -> &'static str {
        match self {
            SaveQuality::Original => "Full detail \u{00B7} largest file",
            SaveQuality::High => "Crisp text \u{00B7} much smaller",
            SaveQuality::Balanced => "Everyday scans \u{00B7} small file",
            SaveQuality::Small => "Sharing \u{00B7} still readable",
        }
    }

    /// The cap on the long side, in pixels.
    pub fn max_edge(self) -> u32 {
        match self {
            SaveQuality::Original => 2400,
            SaveQuality::High => 1800,
            SaveQuality::Balanced => 1440,
            SaveQuality::Small => 1080,
        }
    }

    pub fn jpeg_quality(self) -> u8 {
        match self {
            SaveQuality::Original => 88,
            SaveQuality::High => 86,
            SaveQuality::Balanced => 82,
            SaveQuality::Small => 76,
        }
    }

    pub fn from_name(name: Option<&str>) -> SaveQuality {
        match name {
            Some(n) => SaveQuality::ALL
                .into_iter()
                .find(|q| q.name() == n)
                .unwrap_or(SaveQuality::Original),
            None => SaveQuality::Original,
        }
    }
}
