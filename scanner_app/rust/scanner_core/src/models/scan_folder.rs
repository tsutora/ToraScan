//! Port of `lib/models/scan_folder.dart`.
//!
//! A user-created collection of scans. Folders are pure organisation: deleting
//! one never deletes the scans inside, they simply become unfiled again.

use serde_json::{Map, Value};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScanFolder {
    pub id: String,
    pub name: String,
    /// ISO-8601 exactly as Dart wrote it. Dart owns the clock.
    pub created_at: String,
    /// Index into the folder gradient palette, so a folder keeps its colour.
    pub color_index: i64,
}

impl ScanFolder {
    pub fn to_json(&self) -> Value {
        let mut map = Map::new();
        map.insert("id".into(), Value::String(self.id.clone()));
        map.insert("name".into(), Value::String(self.name.clone()));
        map.insert("createdAt".into(), Value::String(self.created_at.clone()));
        map.insert("colorIndex".into(), Value::from(self.color_index));
        Value::Object(map)
    }

    /// `colorIndex` is optional and may be fractional in the stored form; a
    /// missing or null one is 0.
    pub fn from_json(json: &Value) -> Result<Self, String> {
        let object = json.as_object().ok_or("a folder is a JSON object")?;
        Ok(Self {
            id: string_field(object, "id")?,
            name: string_field(object, "name")?,
            created_at: string_field(object, "createdAt")?,
            color_index: object
                .get("colorIndex")
                .and_then(Value::as_f64)
                .map(|n| n as i64)
                .unwrap_or(0),
        })
    }
}

/// `json[key] as String` — missing or non-string is an error, as in Dart.
pub(crate) fn string_field(object: &Map<String, Value>, key: &str) -> Result<String, String> {
    object
        .get(key)
        .and_then(Value::as_str)
        .map(str::to_string)
        .ok_or_else(|| format!("'{key}' is missing or not a string"))
}

/// `(json[key] as List<dynamic>?)?.cast<String>()`, which throws on a
/// non-string entry.
pub(crate) fn string_list_field(
    object: &Map<String, Value>,
    key: &str,
) -> Result<Option<Vec<String>>, String> {
    let Some(value) = object.get(key) else {
        return Ok(None);
    };
    if value.is_null() {
        return Ok(None);
    }
    let array = value
        .as_array()
        .ok_or_else(|| format!("'{key}' is not a list"))?;
    array
        .iter()
        .map(|item| {
            item.as_str()
                .map(str::to_string)
                .ok_or_else(|| format!("'{key}' holds a non-string"))
        })
        .collect::<Result<Vec<_>, _>>()
        .map(Some)
}
