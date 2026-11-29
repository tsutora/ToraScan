//! Holds the document, folder and draft models to the Dart originals.
//!
//! `tool/port_models_oracle.dart` records them, including the exact text
//! `jsonEncode` produces: `.library/index.json` and `folders.json` are written
//! from these models, so the port has to reproduce that text byte for byte, key
//! order included (ADR-011).

use serde_json::{json, Map, Value};
use std::path::PathBuf;

use scanner_core::models::crop_quad::CropQuad;
use scanner_core::models::document_draft::{DocumentDraft, DraftPage};
use scanner_core::models::save_quality::SaveQuality;
use scanner_core::models::scan_document::ScanDocument;
use scanner_core::models::scan_folder::ScanFolder;
use scanner_core::models::scan_preset::ScanPreset;

const TOL: f64 = 1e-9;

fn cases_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .expect("the crate lives inside rust/")
        .join("app-cases")
}

fn load(unit: &str) -> Vec<Value> {
    let path = cases_dir().join(format!("{unit}.jsonl"));
    let text = match std::fs::read_to_string(&path) {
        Ok(t) => t,
        Err(e) => panic!(
            "{}: {e} — run `dart run tool/port_models_oracle.dart`",
            path.display()
        ),
    };
    text.lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| serde_json::from_str(l).expect("every case is valid JSON"))
        .collect()
}

fn is_error(out: &Value) -> bool {
    out.get("error").and_then(Value::as_bool) == Some(true)
}

fn close(a: f64, b: f64) -> bool {
    if a == b {
        return true;
    }
    (a - b).abs() <= TOL * a.abs().max(b.abs()).max(1.0)
}

fn json_eq(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Number(x), Value::Number(y)) => match (x.as_f64(), y.as_f64()) {
            (Some(p), Some(q)) => close(p, q),
            _ => false,
        },
        (Value::Array(x), Value::Array(y)) => {
            x.len() == y.len() && x.iter().zip(y.iter()).all(|(p, q)| json_eq(p, q))
        }
        (Value::Object(x), Value::Object(y)) => {
            x.len() == y.len()
                && x.iter()
                    .all(|(k, v)| y.get(k).is_some_and(|w| json_eq(v, w)))
        }
        _ => a == b,
    }
}

fn text(value: &Value) -> String {
    serde_json::to_string(value).expect("a JSON value serialises")
}

fn strings(value: &Value, key: &str) -> Result<Vec<String>, String> {
    value
        .get(key)
        .and_then(Value::as_array)
        .ok_or_else(|| format!("args.{key} is not a list"))?
        .iter()
        .map(|item| {
            item.as_str()
                .map(str::to_string)
                .ok_or_else(|| format!("args.{key} holds a non-string"))
        })
        .collect()
}

/// Builds a document from the constructor arguments the oracle recorded.
fn document_from_args(args: &Value) -> Result<ScanDocument, String> {
    let presets: Vec<ScanPreset> = args["pagePresets"]
        .as_array()
        .ok_or("args.pagePresets is not a list")?
        .iter()
        .map(|e| ScanPreset::from_name(e.as_str()))
        .collect();
    let crops: Vec<CropQuad> = args["pageCrops"]
        .as_array()
        .ok_or("args.pageCrops is not a list")?
        .iter()
        .map(|e| CropQuad::from_json(Some(e)).map_err(|err| err.to_string()))
        .collect::<Result<_, _>>()?;
    Ok(ScanDocument::new(
        args["id"].as_str().ok_or("args.id")?.to_string(),
        args["title"].as_str().ok_or("args.title")?.to_string(),
        strings(args, "pagePaths")?,
        strings(args, "originalPaths")?,
        presets,
        Some(crops),
        args.get("folderId")
            .and_then(Value::as_str)
            .map(str::to_string),
        SaveQuality::from_name(args["quality"].as_str()),
        args["pdfPath"].as_str().ok_or("args.pdfPath")?.to_string(),
        args["createdAt"]
            .as_str()
            .ok_or("args.createdAt")?
            .to_string(),
        args.get("updatedAt")
            .and_then(Value::as_str)
            .map(str::to_string),
    ))
}

/// The page lists a reorder or a removal changes, without the timestamps.
fn summary(doc: &ScanDocument) -> Value {
    json!({
        "pagePaths": doc.page_paths,
        "originalPaths": doc.original_paths,
        "pagePresets": doc.page_presets.iter().map(|p| p.name()).collect::<Vec<_>>(),
        "pageCrops": doc.page_crops.iter().map(CropQuad::to_json).collect::<Vec<_>>(),
        "pageCount": doc.page_count(),
    })
}

fn draft_state(draft: &DocumentDraft) -> Value {
    let pages: Vec<Value> = draft
        .pages
        .iter()
        .map(|page| {
            let mut map = Map::new();
            map.insert("pagePath".into(), json!(page.page_path));
            map.insert("originalPath".into(), json!(page.original_path));
            map.insert("preset".into(), json!(page.preset.name()));
            map.insert("sourcePreset".into(), json!(page.source_preset.name()));
            map.insert("crop".into(), page.crop.to_json());
            map.insert("renderPath".into(), json!(page.render_path));
            map.insert("isNew".into(), json!(page.is_new));
            map.insert("tempOriginalPath".into(), json!(page.temp_original_path));
            map.insert("displayPath".into(), json!(page.display_path()));
            map.insert("changed".into(), json!(page.changed()));
            Value::Object(map)
        })
        .collect();
    let mut map = Map::new();
    map.insert("dirty".into(), json!(draft.dirty()));
    map.insert("length".into(), json!(draft.length()));
    map.insert("pages".into(), Value::Array(pages));
    Value::Object(map)
}

fn draft_page_from_args(value: &Value) -> Result<DraftPage, String> {
    let preset = ScanPreset::from_name(value["preset"].as_str());
    Ok(DraftPage {
        page_path: value["pagePath"].as_str().ok_or("pagePath")?.to_string(),
        original_path: value["originalPath"]
            .as_str()
            .ok_or("originalPath")?
            .to_string(),
        preset,
        source_preset: preset,
        crop: CropQuad::from_json(value.get("crop")).map_err(|e| e.to_string())?,
        render_path: None,
        is_new: value["isNew"].as_bool().unwrap_or(false),
        temp_original_path: value
            .get("tempOriginalPath")
            .and_then(Value::as_str)
            .map(str::to_string),
    })
}

fn index_arg(args: &Value, key: &str) -> Result<usize, String> {
    args.get(key)
        .and_then(Value::as_i64)
        .map(|n| n as usize)
        .ok_or_else(|| format!("args.{key} is not an index"))
}

fn document_arg(args: &Value) -> Result<ScanDocument, String> {
    ScanDocument::from_json(args.get("doc").ok_or("args.doc is missing")?)
}

/// Runs one case, returning either the exact JSON text or a structured value.
fn evaluate(case: &Value) -> Result<Outcome, String> {
    let unit = case["unit"].as_str().unwrap_or("");
    let func = case["fn"].as_str().unwrap_or("");
    let args = &case["args"];

    match (unit, func) {
        ("scan_document", "to_json") => {
            Ok(Outcome::Text(text(&document_from_args(args)?.to_json())))
        }
        ("scan_document", "from_json") => {
            let doc = ScanDocument::from_json(args.get("json").ok_or("args.json")?)?;
            Ok(Outcome::Text(text(&doc.to_json())))
        }
        ("scan_document", "reorder_pages") => {
            let mut doc = document_arg(args)?;
            doc.reorder_pages(index_arg(args, "old")?, index_arg(args, "new")?)?;
            Ok(Outcome::Value(summary(&doc)))
        }
        ("scan_document", "remove_page") => {
            let mut doc = document_arg(args)?;
            doc.remove_page(index_arg(args, "index")?)?;
            Ok(Outcome::Value(summary(&doc)))
        }
        ("scan_document", "apply_page_order") => {
            let mut doc = document_arg(args)?;
            let order: Vec<usize> = args["order"]
                .as_array()
                .ok_or("args.order is not a list")?
                .iter()
                .map(|v| v.as_u64().unwrap_or(u64::MAX) as usize)
                .collect();
            doc.apply_page_order(&order)?;
            Ok(Outcome::Value(summary(&doc)))
        }

        ("scan_folder", "to_json") => {
            let folder = ScanFolder {
                id: args["id"].as_str().ok_or("args.id")?.to_string(),
                name: args["name"].as_str().ok_or("args.name")?.to_string(),
                created_at: args["createdAt"]
                    .as_str()
                    .ok_or("args.createdAt")?
                    .to_string(),
                color_index: args["colorIndex"].as_i64().unwrap_or(0),
            };
            Ok(Outcome::Text(text(&folder.to_json())))
        }
        ("scan_folder", "from_json") => {
            let folder = ScanFolder::from_json(args.get("json").ok_or("args.json")?)?;
            Ok(Outcome::Text(text(&folder.to_json())))
        }

        ("document_draft", "from_document") => {
            let draft = DocumentDraft::from_document(&document_arg(args)?)?;
            Ok(Outcome::Value(draft_state(&draft)))
        }
        ("document_draft", "apply_order") => {
            let mut draft = DocumentDraft::from_document(&document_arg(args)?)?;
            let order: Vec<usize> = args["order"]
                .as_array()
                .ok_or("args.order is not a list")?
                .iter()
                .map(|v| v.as_u64().unwrap_or(u64::MAX) as usize)
                .collect();
            draft.apply_order(&order)?;
            Ok(Outcome::Value(draft_state(&draft)))
        }
        ("document_draft", "set_render") | ("document_draft", "set_render_null") => {
            let mut draft = DocumentDraft::from_document(&document_arg(args)?)?;
            let render = args
                .get("renderPath")
                .and_then(Value::as_str)
                .map(str::to_string);
            draft.set_render(
                index_arg(args, "index")?,
                ScanPreset::from_name(args["preset"].as_str()),
                render,
            )?;
            Ok(Outcome::Value(draft_state(&draft)))
        }
        ("document_draft", "add_all") => {
            let mut draft = DocumentDraft::from_document(&document_arg(args)?)?;
            let pages: Vec<DraftPage> = args["pages"]
                .as_array()
                .ok_or("args.pages is not a list")?
                .iter()
                .map(draft_page_from_args)
                .collect::<Result<_, _>>()?;
            draft.add_all(pages);
            Ok(Outcome::Value(draft_state(&draft)))
        }
        ("document_draft", "mark_dirty") => {
            let mut draft = DocumentDraft::from_document(&document_arg(args)?)?;
            draft.mark_dirty();
            Ok(Outcome::Value(draft_state(&draft)))
        }

        _ => Err(format!("no port for {unit}.{func}")),
    }
}

enum Outcome {
    /// Compared as exact text: this is a file the app reads back.
    Text(String),
    /// Compared by value: a summary this test invented, not a stored shape.
    Value(Value),
}

fn matches(out: &Value, outcome: &Outcome) -> bool {
    match (out.as_str(), outcome) {
        (Some(want), Outcome::Text(got)) => want == got,
        (None, Outcome::Value(got)) => json_eq(out, got),
        _ => false,
    }
}

fn run(unit: &str) -> (usize, Vec<String>) {
    let cases = load(unit);
    let mut passed = 0;
    let mut failures: Vec<String> = Vec::new();

    for (index, case) in cases.iter().enumerate() {
        let out = &case["out"];
        let func = case["fn"].as_str().unwrap_or("?");
        match (evaluate(case), is_error(out)) {
            (Err(_), true) => passed += 1,
            (Ok(outcome), false) if matches(out, &outcome) => passed += 1,
            (Err(e), false) => failures.push(format!(
                "#{index} {func} {}: original returned {out}, port errored: {e}",
                case["args"]
            )),
            (Ok(_), true) => failures.push(format!(
                "#{index} {func} {}: original threw, port returned a value",
                case["args"]
            )),
            (Ok(outcome), false) => {
                let got = match outcome {
                    Outcome::Text(t) => t,
                    Outcome::Value(v) => text(&v),
                };
                failures.push(format!(
                    "#{index} {func} {}: want {out}, got {got}",
                    case["args"]
                ));
            }
        }
    }
    (passed, failures)
}

fn assert_unit(unit: &str) {
    let (passed, failures) = run(unit);
    let total = passed + failures.len();
    assert!(total > 0, "{unit}: no cases recorded");
    if !failures.is_empty() {
        panic!(
            "{unit}: {passed}/{total} cases match\n{}",
            failures
                .iter()
                .take(6)
                .map(String::as_str)
                .collect::<Vec<_>>()
                .join("\n")
        );
    }
    println!("{unit}: {passed}/{total} cases match");
}

#[test]
fn scan_document_matches_the_original() {
    assert_unit("scan_document");
}

#[test]
fn scan_folder_matches_the_original() {
    assert_unit("scan_folder");
}

#[test]
fn document_draft_matches_the_original() {
    assert_unit("document_draft");
}
