//! Holds auto-crop to the Dart original.
//!
//! `tool/port_auto_crop_oracle.dart` writes the already-reduced RGB image the
//! Dart detector analyses (the resize stays in Dart, ADR-004) and the quad it
//! returned. The port is given exactly that buffer.

use serde_json::Value;
use std::path::PathBuf;

use scanner_core::services::auto_crop;
use scanner_core::services::image_pipeline::RgbImage;

fn cases_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .expect("the crate lives inside rust/")
        .join("app-cases")
}

fn close(a: f64, b: f64) -> bool {
    if a == b {
        return true;
    }
    (a - b).abs() <= 1e-9 * a.abs().max(b.abs()).max(1.0)
}

#[test]
fn auto_crop_matches_the_original() {
    let path = cases_dir().join("auto_crop.jsonl");
    let text = match std::fs::read_to_string(&path) {
        Ok(t) => t,
        Err(e) => panic!(
            "{}: {e} — run `dart run tool/port_auto_crop_oracle.dart`",
            path.display()
        ),
    };
    let cases: Vec<Value> = text
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| serde_json::from_str(l).expect("every case is valid JSON"))
        .collect();
    assert!(!cases.is_empty(), "no auto-crop cases recorded");

    let mut failures: Vec<String> = Vec::new();
    let mut passed = 0;

    for (index, case) in cases.iter().enumerate() {
        let name = case["in"].as_str().expect("a case names its buffer");
        let data = std::fs::read(cases_dir().join(name)).unwrap_or_else(|e| panic!("{name}: {e}"));
        let w = case["in_w"].as_u64().expect("width") as u32;
        let h = case["in_h"].as_u64().expect("height") as u32;
        let image = RgbImage::new(w, h, data).expect("the fixture matches its dimensions");

        let got = auto_crop::detect(&image);
        let want = &case["out"];
        let want_v: Vec<f64> = want["v"]
            .as_array()
            .expect("a quad is 8 values")
            .iter()
            .map(|x| x.as_f64().expect("a number"))
            .collect();
        let want_r = want["r"].as_i64().unwrap_or(0);

        if got.quarter_turns != want_r
            || got.v.len() != want_v.len()
            || got.v.iter().zip(want_v.iter()).any(|(a, b)| !close(*a, *b))
        {
            failures.push(format!(
                "#{index} {name}: got {:?} r{}, want {:?} r{want_r}",
                got.v, got.quarter_turns, want_v
            ));
            continue;
        }
        passed += 1;
    }

    let total = passed + failures.len();
    if !failures.is_empty() {
        panic!(
            "auto_crop: {passed}/{total} cases match\n{}",
            failures.join("\n")
        );
    }
    println!("auto_crop: {passed}/{total} cases match");
}
