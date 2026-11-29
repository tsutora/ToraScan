//! Times the same stages on the same pixels as `tool/bench_port.dart`.
//!
//!     cargo run --release --example bench
//!
//! Reads `rust/app-cases/img/bench1200.rgb`, written by the Dart script.

use std::time::Instant;

use scanner_core::services::image_pipeline::{
    self as ip, FlattenOptions, RgbImage, ToneMapOptions,
};

fn main() {
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .parent()
        .expect("the crate lives inside rust/")
        .join("app-cases")
        .join("img");
    let path = dir.join("bench1200.rgb");
    let data = match std::fs::read(&path) {
        Ok(d) => d,
        Err(e) => {
            eprintln!(
                "{}: {e} — run `dart run tool/bench_port.dart`",
                path.display()
            );
            std::process::exit(1);
        }
    };
    let image = match RgbImage::new(1200, 1600, data) {
        Ok(i) => i,
        Err(e) => {
            eprintln!("{e}");
            std::process::exit(1);
        }
    };

    let repeats = std::env::args()
        .nth(1)
        .and_then(|a| a.parse::<usize>().ok())
        .unwrap_or(3);

    println!("{}x{}  repeats {repeats}", image.width, image.height);

    fn time(label: &str, repeats: usize, mut body: impl FnMut()) {
        let mut runs = Vec::new();
        for _ in 0..repeats {
            let start = Instant::now();
            body();
            runs.push(start.elapsed().as_millis());
        }
        let shown: Vec<String> = runs.iter().map(|ms| ms.to_string()).collect();
        println!("  {:<10} {} ms", label, shown.join(" / "));
    }

    // Warm-up, so page faults are not counted.
    let _ = ip::auto(&image);

    let mut flat = image.clone();
    let mut tone = image.clone();
    time("flatten", repeats, || {
        flat = ip::flatten_illumination(&image, FlattenOptions::default());
    });
    time("tone", repeats, || {
        tone = ip::tone_map(&flat, ToneMapOptions::default());
    });
    time("tone+sat", repeats, || {
        tone = ip::tone_map(
            &flat,
            ToneMapOptions {
                saturation: 1.5,
                ..ToneMapOptions::default()
            },
        );
    });
    time("sharpen", repeats, || {
        let _ = ip::sharpen(&tone, 0.45, true);
    });
    time("auto", repeats, || {
        let _ = ip::auto(&image);
    });
    time("blackWhite", repeats, || {
        let _ = ip::black_white(&image);
    });
}
