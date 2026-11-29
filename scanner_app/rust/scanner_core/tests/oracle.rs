//! Holds the Rust port to the Dart original.
//!
//! `tool/port_oracle.dart` runs the real Dart functions and writes one case per
//! line to `rust/app-cases/<unit>.jsonl`. Each case is
//! `{"unit", "fn", "args", "out"}`, where `out` is the value the original
//! returned or `{"error": true}` when it threw. This file replays them against
//! the port.
//!
//! Regenerate the cases after any change to the Dart original:
//!     dart run tool/port_oracle.dart
//! A mismatch means the port is wrong, never the case.

use serde_json::{json, Value};
use std::collections::HashSet;
use std::path::PathBuf;

use scanner_core::models::crop_quad::CropQuad;
use scanner_core::models::save_quality::SaveQuality;
use scanner_core::models::scan_preset::ScanPreset;
use scanner_core::services::{library_paths, library_search};

/// Floats are compared as a share of the larger value, 1e-9 as agreed in
/// `rust/DECISIONS.md` ADR-002. Integers and strings must match exactly.
const TOL: f64 = 1e-9;

fn cases_file(unit: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .expect("the crate lives inside rust/")
        .join("app-cases")
        .join(format!("{unit}.jsonl"))
}

fn load(unit: &str) -> Vec<Value> {
    let path = cases_file(unit);
    let text = match std::fs::read_to_string(&path) {
        Ok(t) => t,
        Err(e) => panic!(
            "{}: {e} — run `dart run tool/port_oracle.dart`",
            path.display()
        ),
    };
    text.lines()
        .filter(|line| !line.trim().is_empty())
        .map(|line| serde_json::from_str(line).expect("every case is valid JSON"))
        .collect()
}

fn close(a: f64, b: f64) -> bool {
    if a == b {
        return true;
    }
    if a.is_nan() && b.is_nan() {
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

fn is_error(out: &Value) -> bool {
    out.get("error").and_then(Value::as_bool) == Some(true)
}

fn arg_str<'a>(args: &'a Value, key: &str) -> Result<&'a str, String> {
    args.get(key)
        .and_then(Value::as_str)
        .ok_or_else(|| format!("args.{key} is not a string"))
}

fn arg_f64(args: &Value, key: &str) -> Result<f64, String> {
    args.get(key)
        .and_then(Value::as_f64)
        .ok_or_else(|| format!("args.{key} is not a number"))
}

fn arg_sep(args: &Value) -> Result<char, String> {
    arg_str(args, "sep")?
        .chars()
        .next()
        .ok_or_else(|| "args.sep is empty".to_string())
}

fn quad_from_args(args: &Value) -> Result<CropQuad, String> {
    let raw = args
        .get("v")
        .and_then(Value::as_array)
        .ok_or_else(|| "args.v is not an array".to_string())?;
    let values: Vec<f64> = raw
        .iter()
        .map(|x| {
            x.as_f64()
                .ok_or_else(|| "args.v holds a non-number".to_string())
        })
        .collect::<Result<_, _>>()?;
    let turns = args.get("r").and_then(Value::as_i64).unwrap_or(0);
    CropQuad::from_values(&values, turns).map_err(|e| e.to_string())
}

fn strings(v: &Value, key: &str) -> Result<Vec<String>, String> {
    v.get(key)
        .and_then(Value::as_array)
        .ok_or_else(|| format!("args.{key} is not an array"))?
        .iter()
        .map(|x| {
            x.as_str()
                .map(str::to_string)
                .ok_or_else(|| format!("args.{key} holds a non-string"))
        })
        .collect()
}

/// Runs one recorded case against the port.
fn evaluate(case: &Value) -> Result<Value, String> {
    let unit = case["unit"].as_str().unwrap_or("");
    let func = case["fn"].as_str().unwrap_or("");
    let args = &case["args"];

    match (unit, func) {
        ("crop_quad", "from_values") => Ok(quad_from_args(args)?.to_json()),
        ("crop_quad", "rotated_cw") => Ok(quad_from_args(args)?.rotated_cw().to_json()),
        ("crop_quad", "rotated_ccw") => Ok(quad_from_args(args)?.rotated_ccw().to_json()),
        ("crop_quad", "is_full") => Ok(json!(quad_from_args(args)?.is_full())),
        ("crop_quad", "to_json") => Ok(quad_from_args(args)?.to_json()),
        ("crop_quad", "x_y") => {
            let quad = quad_from_args(args)?;
            let corner = args["corner"].as_u64().unwrap_or(0) as usize;
            Ok(json!({ "x": quad.x(corner), "y": quad.y(corner) }))
        }
        ("crop_quad", "move_corners") => {
            let quad = quad_from_args(args)?;
            let corners: Vec<usize> = args["corners"]
                .as_array()
                .ok_or("args.corners is not an array")?
                .iter()
                .map(|c| c.as_u64().unwrap_or(0) as usize)
                .collect();
            let dx = arg_f64(args, "dx")?;
            let dy = arg_f64(args, "dy")?;
            quad.move_corners(&corners, dx, dy)
                .map(|q| q.to_json())
                .map_err(|e| e.to_string())
        }
        ("crop_quad", "from_json") => {
            let raw = args.get("json").filter(|v| !v.is_null());
            CropQuad::from_json(raw)
                .map(|q| q.to_json())
                .map_err(|e| e.to_string())
        }

        ("library_paths", "safe_name") => Ok(json!(library_paths::safe_name(
            arg_str(args, "raw")?,
            "Untitled"
        ))),
        ("library_paths", "safe_name_fallback") => Ok(json!(library_paths::safe_name(
            arg_str(args, "raw")?,
            arg_str(args, "fallback")?
        ))),
        ("library_paths", "folder_dir_name") => {
            let name = args.get("name").and_then(Value::as_str);
            Ok(json!(library_paths::folder_dir_name(name)))
        }
        ("library_paths", "join") => Ok(json!(library_paths::join(
            arg_str(args, "a")?,
            arg_str(args, "b")?,
            arg_sep(args)?
        ))),
        ("library_paths", "unique_path") => {
            let dir = arg_str(args, "dir")?;
            let sep = arg_sep(args)?;
            // The fixture records bare file names; the candidate is absolute.
            let existing: HashSet<String> = strings(args, "existing")?
                .into_iter()
                .map(|name| format!("{dir}{sep}{name}"))
                .collect();
            let ignore = args.get("ignore_path").and_then(Value::as_str);
            Ok(json!(library_paths::unique_path(
                dir,
                arg_str(args, "file_name")?,
                ignore,
                sep,
                |candidate| existing.contains(candidate)
            )))
        }

        ("library_search", "name_matches") => Ok(json!(library_search::name_matches(
            arg_str(args, "title")?,
            arg_str(args, "query")?
        ))),
        ("library_search", "search_by_name") => {
            let titles = strings(args, "titles")?;
            let refs: Vec<&str> = titles.iter().map(String::as_str).collect();
            Ok(json!(library_search::search_by_name(
                &refs,
                arg_str(args, "query")?
            )))
        }

        ("scan_preset", "from_name") => {
            let name = args.get("name").and_then(Value::as_str);
            Ok(json!(ScanPreset::from_name(name).name()))
        }
        ("scan_preset", "label") => Ok(json!(ScanPreset::from_name(
            args.get("name").and_then(Value::as_str)
        )
        .label())),
        ("save_quality", "from_name") => {
            let name = args.get("name").and_then(Value::as_str);
            Ok(json!(SaveQuality::from_name(name).name()))
        }
        ("save_quality", "fields") => {
            let q = SaveQuality::from_name(args.get("name").and_then(Value::as_str));
            Ok(json!({
                "label": q.label(),
                "description": q.description(),
                "maxEdge": q.max_edge(),
                "jpegQuality": q.jpeg_quality(),
            }))
        }

        _ => Err(format!("no port for {unit}.{func}")),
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
            (Ok(got), false) if json_eq(&got, out) => passed += 1,
            (Err(e), false) => failures.push(format!(
                "#{index} {func} {}: original returned {out}, port errored: {e}",
                case["args"]
            )),
            (Ok(got), true) => failures.push(format!(
                "#{index} {func} {}: original threw, port returned {got}",
                case["args"]
            )),
            (Ok(got), false) => failures.push(format!(
                "#{index} {func} {}: want {out}, got {got}",
                case["args"]
            )),
        }
    }
    (passed, failures)
}

fn assert_unit(unit: &str) {
    let (passed, failures) = run(unit);
    let total = passed + failures.len();
    assert!(total > 0, "{unit}: no cases recorded");
    if !failures.is_empty() {
        let shown: Vec<&String> = failures.iter().take(8).collect();
        panic!(
            "{unit}: {passed}/{total} cases match\n{}",
            shown
                .iter()
                .map(|f| f.as_str())
                .collect::<Vec<_>>()
                .join("\n")
        );
    }
    println!("{unit}: {passed}/{total} cases match");
}

#[test]
fn crop_quad_matches_the_original() {
    assert_unit("crop_quad");
}

#[test]
fn library_paths_matches_the_original() {
    assert_unit("library_paths");
}

#[test]
fn library_search_matches_the_original() {
    assert_unit("library_search");
}

#[test]
fn scan_preset_matches_the_original() {
    assert_unit("scan_preset");
}

#[test]
fn save_quality_matches_the_original() {
    assert_unit("save_quality");
}
