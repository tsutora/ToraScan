//! Holds the image passes to the Dart original, byte for byte.
//!
//! `tool/port_image_oracle.dart` runs the real Dart passes and writes the exact
//! RGB8 buffers they read and returned, plus one case per line in
//! `rust/app-cases/image_pipeline.jsonl`. No codec is involved, so a difference
//! is a difference in the pass itself (ADR-004).

use serde_json::Value;
use std::path::PathBuf;

use scanner_core::models::crop_quad::CropQuad;
use scanner_core::services::image_pipeline::{
    self as ip, FlattenOptions, RgbImage, ToneMapOptions,
};

fn cases_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .expect("the crate lives inside rust/")
        .join("app-cases")
}

fn load() -> Vec<Value> {
    let path = cases_dir().join("image_pipeline.jsonl");
    let text = match std::fs::read_to_string(&path) {
        Ok(t) => t,
        Err(e) => panic!(
            "{}: {e} — run `dart run tool/port_image_oracle.dart`",
            path.display()
        ),
    };
    text.lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| serde_json::from_str(l).expect("every case is valid JSON"))
        .collect()
}

fn read_image(case: &Value, file: &str, wk: &str, hk: &str) -> RgbImage {
    let path = cases_dir().join(case[file].as_str().expect("a case names its buffer"));
    let data = std::fs::read(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
    let w = case[wk].as_u64().expect("width") as u32;
    let h = case[hk].as_u64().expect("height") as u32;
    RgbImage::new(w, h, data).expect("the fixture matches its dimensions")
}

fn arg(args: &Value, key: &str) -> f64 {
    args[key].as_f64().unwrap_or_else(|| panic!("args.{key}"))
}

fn run_case(case: &Value) -> RgbImage {
    let src = read_image(case, "in", "in_w", "in_h");
    let args = &case["args"];
    let func = case["fn"].as_str().unwrap_or("?");
    match func {
        "sharpen_default" => ip::sharpen(&src, 0.45, false),
        "sharpen_asymmetric" => ip::sharpen(&src, 0.45, true),
        "sharpen_light" => ip::sharpen(&src, 0.3, false),
        "sharpen_zero" => ip::sharpen(&src, 0.0, false),
        "vibrance_21" => ip::vibrance(&src, 2.1),
        "vibrance_20" => ip::vibrance(&src, 2.0),
        "tone_map_default" | "tone_map_lighten" | "tone_map_auto" => ip::tone_map(
            &src,
            ToneMapOptions {
                white_point: arg(args, "whitePoint"),
                ink_percentile: arg(args, "inkPercentile"),
                strength: arg(args, "strength"),
                brightness: arg(args, "brightness"),
                saturation: arg(args, "saturation"),
            },
        ),
        "flatten" | "flatten_keep_chroma" | "flatten_wide" => ip::flatten_illumination(
            &src,
            FlattenOptions {
                scale: arg(args, "scale") as usize,
                spread: arg(args, "spread") as usize,
                smooth: arg(args, "smooth") as usize,
                keep_chroma: args["keepChroma"].as_bool().unwrap_or(false),
            },
        ),
        "black_white" => ip::black_white(&src),
        "gray" => ip::gray(&src),
        "lighten" => ip::lighten(&src),
        "auto" => ip::auto(&src),
        "colour" => ip::colour(&src),
        "white_balance" => ip::white_balance(&src, arg(args, "strength")),
        "stretch_ink" => ip::stretch_ink(&src, arg(args, "whitePoint"), arg(args, "inkPercentile")),
        name if name.starts_with("crop_") => {
            let values: Vec<f64> = args["v"]
                .as_array()
                .expect("a quad is 8 values")
                .iter()
                .map(|x| x.as_f64().expect("a quad value is a number"))
                .collect();
            let turns = args["r"].as_i64().unwrap_or(0);
            let quad = CropQuad::from_values(&values, turns).expect("8 values");
            ip::crop_perspective(&src, &quad)
        }
        other => panic!("no port for {other}"),
    }
}

#[test]
fn image_passes_match_the_original() {
    let cases = load();
    assert!(!cases.is_empty(), "no image cases recorded");

    let mut failures: Vec<String> = Vec::new();
    let mut passed = 0;

    for (index, case) in cases.iter().enumerate() {
        let got = run_case(case);
        let want = read_image(case, "out", "out_w", "out_h");
        let func = case["fn"].as_str().unwrap_or("?");

        if got.width != want.width || got.height != want.height {
            failures.push(format!(
                "#{index} {func}: size {}x{}, want {}x{}",
                got.width, got.height, want.width, want.height
            ));
            continue;
        }
        if got.data == want.data {
            passed += 1;
            continue;
        }

        let differing: Vec<usize> = got
            .data
            .iter()
            .zip(want.data.iter())
            .enumerate()
            .filter(|(_, (a, b))| a != b)
            .map(|(i, _)| i)
            .collect();
        let worst = differing
            .iter()
            .map(|&i| (got.data[i] as i32 - want.data[i] as i32).abs())
            .max()
            .unwrap_or(0);
        let sample: Vec<String> = differing
            .iter()
            .take(4)
            .map(|&i| format!("byte {i}: got {} want {}", got.data[i], want.data[i]))
            .collect();
        failures.push(format!(
            "#{index} {func}: {} of {} bytes differ (max delta {worst}): {}",
            differing.len(),
            want.data.len(),
            sample.join(", ")
        ));
    }

    let total = passed + failures.len();
    if !failures.is_empty() {
        panic!(
            "image_pipeline: {passed}/{total} cases match\n{}",
            failures
                .iter()
                .take(12)
                .map(String::as_str)
                .collect::<Vec<_>>()
                .join("\n")
        );
    }
    println!("image_pipeline: {passed}/{total} cases match");
}
