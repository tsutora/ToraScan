//! Port of `lib/models/scan_document.dart`.
//!
//! A single scanned document: its pages (JPEG files), the per-page enhancement
//! preset, the per-page crop, and the generated PDF. This is the shape stored in
//! `.library/index.json`, so `to_json` has to reproduce the original byte for
//! byte, key order included.

use serde_json::{Map, Value};

use super::crop_quad::CropQuad;
use super::save_quality::SaveQuality;
use super::scan_folder::{string_field, string_list_field};
use super::scan_preset::ScanPreset;

#[derive(Debug, Clone, PartialEq)]
pub struct ScanDocument {
    pub id: String,
    pub title: String,
    /// Working pages, in display order. These are what the PDF is built from.
    pub page_paths: Vec<String>,
    /// Untouched copies straight from the scanner, used as the enhancement
    /// source so presets can be switched without compounding artefacts.
    pub original_paths: Vec<String>,
    /// Preset applied to each working page, parallel to `page_paths`.
    pub page_presets: Vec<ScanPreset>,
    /// Crop applied to each working page, parallel to `page_paths`.
    pub page_crops: Vec<CropQuad>,
    /// Folder this document belongs to, or None when unfiled.
    pub folder_id: Option<String>,
    /// The compression the pages were rendered at.
    pub quality: SaveQuality,
    /// Path of the generated PDF. It follows the scan's name and its folder.
    pub pdf_path: String,
    /// ISO-8601 exactly as Dart wrote it. Dart owns the clock, so the port
    /// never invents a timestamp.
    pub created_at: String,
    pub updated_at: String,
}

impl ScanDocument {
    /// The original's constructor: the lists are copied, crops default to the
    /// whole frame, and a missing `updated_at` is `created_at`.
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        id: String,
        title: String,
        page_paths: Vec<String>,
        original_paths: Vec<String>,
        page_presets: Vec<ScanPreset>,
        page_crops: Option<Vec<CropQuad>>,
        folder_id: Option<String>,
        quality: SaveQuality,
        pdf_path: String,
        created_at: String,
        updated_at: Option<String>,
    ) -> Self {
        let page_count = page_paths.len();
        Self {
            id,
            title,
            page_paths,
            original_paths,
            page_presets,
            page_crops: page_crops.unwrap_or_else(|| vec![CropQuad::full(); page_count]),
            folder_id,
            quality,
            pdf_path,
            updated_at: updated_at.unwrap_or_else(|| created_at.clone()),
            created_at,
        }
    }

    pub fn page_count(&self) -> usize {
        self.page_paths.len()
    }

    /// The clock lives in Dart, so the caller hands over the new timestamp.
    pub fn touch(&mut self, now: &str) {
        self.updated_at = now.to_string();
    }

    /// Moves one page, and everything parallel to it, from `old` to `new`.
    /// Dart's `_move` removes first, then inserts into the shortened list.
    pub fn reorder_pages(&mut self, old_index: usize, new_index: usize) -> Result<(), String> {
        if old_index >= self.page_count() {
            return Err(format!("RangeError: {old_index} is out of range"));
        }
        move_in(&mut self.page_paths, old_index, new_index)?;
        move_in(&mut self.original_paths, old_index, new_index)?;
        move_in(&mut self.page_presets, old_index, new_index)?;
        move_in(&mut self.page_crops, old_index, new_index)?;
        Ok(())
    }

    pub fn remove_page(&mut self, index: usize) -> Result<(), String> {
        if index >= self.page_count() {
            return Err(format!("RangeError: {index} is out of range"));
        }
        self.page_paths.remove(index);
        self.original_paths.remove(index);
        self.page_presets.remove(index);
        self.page_crops.remove(index);
        Ok(())
    }

    /// Rearranges every parallel list according to `order`, where `order[i]` is
    /// the current index that should become position `i`.
    pub fn apply_page_order(&mut self, order: &[usize]) -> Result<(), String> {
        let take = |items: &[String]| -> Result<Vec<String>, String> {
            order
                .iter()
                .map(|&i| {
                    items
                        .get(i)
                        .cloned()
                        .ok_or_else(|| format!("RangeError: {i} is out of range"))
                })
                .collect()
        };
        let pages = take(&self.page_paths)?;
        let originals = take(&self.original_paths)?;
        let presets: Vec<ScanPreset> = order
            .iter()
            .map(|&i| {
                self.page_presets
                    .get(i)
                    .copied()
                    .ok_or_else(|| format!("RangeError: {i} is out of range"))
            })
            .collect::<Result<_, _>>()?;
        let crops: Vec<CropQuad> = order
            .iter()
            .map(|&i| {
                self.page_crops
                    .get(i)
                    .cloned()
                    .ok_or_else(|| format!("RangeError: {i} is out of range"))
            })
            .collect::<Result<_, _>>()?;

        self.page_paths = pages;
        self.original_paths = originals;
        self.page_presets = presets;
        self.page_crops = crops;
        Ok(())
    }

    /// The stored form. Key order is the original's map literal, and it matters:
    /// this is the file the app reads back.
    pub fn to_json(&self) -> Value {
        let mut map = Map::new();
        map.insert("id".into(), Value::String(self.id.clone()));
        map.insert("title".into(), Value::String(self.title.clone()));
        map.insert(
            "pagePaths".into(),
            Value::Array(self.page_paths.iter().cloned().map(Value::String).collect()),
        );
        map.insert(
            "originalPaths".into(),
            Value::Array(
                self.original_paths
                    .iter()
                    .cloned()
                    .map(Value::String)
                    .collect(),
            ),
        );
        map.insert(
            "pagePresets".into(),
            Value::Array(
                self.page_presets
                    .iter()
                    .map(|p| Value::String(p.name().to_string()))
                    .collect(),
            ),
        );
        map.insert(
            "pageCrops".into(),
            Value::Array(self.page_crops.iter().map(CropQuad::to_json).collect()),
        );
        map.insert(
            "folderId".into(),
            match &self.folder_id {
                Some(id) => Value::String(id.clone()),
                None => Value::Null,
            },
        );
        map.insert(
            "quality".into(),
            Value::String(self.quality.name().to_string()),
        );
        map.insert("pdfPath".into(), Value::String(self.pdf_path.clone()));
        map.insert("createdAt".into(), Value::String(self.created_at.clone()));
        map.insert("updatedAt".into(), Value::String(self.updated_at.clone()));
        Value::Object(map)
    }

    /// Reads the stored form, applying the original's fallbacks for a document
    /// written by an older build.
    pub fn from_json(json: &Value) -> Result<Self, String> {
        let object = json.as_object().ok_or("a document is a JSON object")?;

        let page_paths = string_list_field(object, "pagePaths")?.ok_or("'pagePaths' is missing")?;
        let page_count = page_paths.len();

        // A document written by an older build may have fewer originals.
        let original_paths = match string_list_field(object, "originalPaths")? {
            Some(list) if list.len() == page_count => list,
            _ => page_paths.clone(),
        };

        let page_presets = match object.get("pagePresets") {
            Some(value) if !value.is_null() => {
                let list = value.as_array().ok_or("'pagePresets' is not a list")?;
                if list.len() == page_count {
                    list.iter()
                        .map(|e| ScanPreset::from_name(if e.is_null() { None } else { e.as_str() }))
                        .collect()
                } else {
                    vec![ScanPreset::None; page_count]
                }
            }
            _ => vec![ScanPreset::None; page_count],
        };

        let page_crops = match object.get("pageCrops") {
            Some(value) if !value.is_null() => {
                let list = value.as_array().ok_or("'pageCrops' is not a list")?;
                if list.len() == page_count {
                    list.iter()
                        .map(|e| CropQuad::from_json(if e.is_null() { None } else { Some(e) }))
                        .collect::<Result<Vec<_>, _>>()
                        .map_err(|e| e.to_string())?
                } else {
                    vec![CropQuad::full(); page_count]
                }
            }
            _ => vec![CropQuad::full(); page_count],
        };

        let created_at = string_field(object, "createdAt")?;
        if !looks_like_iso8601(&created_at) {
            return Err(format!("Invalid date format: {created_at}"));
        }
        let updated_at = match object.get("updatedAt").and_then(Value::as_str) {
            Some(value) => {
                if !looks_like_iso8601(value) {
                    return Err(format!("Invalid date format: {value}"));
                }
                value.to_string()
            }
            None => created_at.clone(),
        };

        Ok(Self {
            id: string_field(object, "id")?,
            title: string_field(object, "title")?,
            page_paths,
            original_paths,
            page_presets,
            page_crops,
            folder_id: object
                .get("folderId")
                .and_then(Value::as_str)
                .map(str::to_string),
            quality: SaveQuality::from_name(object.get("quality").and_then(Value::as_str)),
            pdf_path: string_field(object, "pdfPath")?,
            created_at,
            updated_at,
        })
    }
}

/// `DateTime.parse` needs at least `YYYY-MM-DDTHH:MM:SS`; anything shorter is a
/// `FormatException` in the original too.
fn looks_like_iso8601(value: &str) -> bool {
    let bytes = value.as_bytes();
    bytes.len() >= 19
        && bytes[4] == b'-'
        && bytes[7] == b'-'
        && bytes[10] == b'T'
        && bytes[13] == b':'
        && bytes[16] == b':'
        && value[..4].bytes().all(|b| b.is_ascii_digit())
        && value[5..7].bytes().all(|b| b.is_ascii_digit())
        && value[8..10].bytes().all(|b| b.is_ascii_digit())
}

fn move_in<T>(items: &mut Vec<T>, old_index: usize, new_index: usize) -> Result<(), String> {
    let item = items.remove(old_index);
    if new_index > items.len() {
        // Put it back where it came from before reporting, so a failed reorder
        // leaves the document untouched.
        items.insert(old_index, item);
        return Err(format!("RangeError: {new_index} is out of range"));
    }
    items.insert(new_index, item);
    Ok(())
}
