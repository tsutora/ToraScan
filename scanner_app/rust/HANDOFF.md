# Handoff

Where the port stands, for a fresh session. Read `MAP.md` first (the plan and
the claims), then `DECISIONS.md` (why), then `RULES.md` (the traps).

## State at 2026-11-27

Waves 0 and 1 are done and proved. Everything below passes `cargo fmt`,
`cargo clippy --all-targets -- -D warnings` and `cargo test`:

| Unit | Cases | Bar |
| --- | ---: | --- |
| `crop_quad` | 2036 | exact |
| `library_paths` | 726 | exact |
| `library_search` | 210 | exact |
| `scan_preset` | 24 | exact |
| `save_quality` | 22 | exact |
| `image_pipeline` | 161 | byte-exact RGB |
| `auto_crop` | 9 | exact quads |
| `scan_document` | 182 | exact JSON text |
| `scan_folder` | 11 | exact JSON text |
| `document_draft` | 148 | exact |

3529 cases in total. `cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 build
--release` links `libscanner_core.so` for all three ABIs (NDK r28c, Android 21
minimum). The crate is `crate-type = ["rlib", "cdylib"]`; there are no JNI
entry points yet, so the linker drops most of the armv7 library — that is
expected until wave 4 adds the bridge.

## How to run everything

```sh
dart run tool/port_oracle.dart                    # logic cases
dart run tool/port_image_oracle.dart              # image cases
flutter test test/port_auto_crop_oracle_test.dart # auto-crop cases
cd rust && cargo test                             # replay them all
cd rust && cargo run --release --example bench    # speed
```

## Next unit

Wave 3 closed as `keep` (ADR-012): `scan_processor`, `document_import`,
`scan_flow` and `pdf_builder` hold no portable logic — they are the codec, the
platform plugins and the UI. **The logic port is done.** The only open item is
the bridge (wave 4), which is what makes the app call the Rust crate.

Bridge plan, in order:

1. `flutter_rust_bridge_codegen` (installing). Add `rust/scanner_core/src/api/`
   with thin wrappers over the ported functions, typed with `Vec<u8>`/`String`/
   plain structs so the bridge stays mechanical.
2. `flutter_rust_bridge.yaml` at the package root (`rust_input: crate::api`,
   `rust_root: rust/scanner_core/`, `dart_output: lib/src/rust`), then
   `flutter_rust_bridge_codegen generate`.
3. `RustLib.init()` in `main.dart`, then switch one call site at a time —
   `ImagePipeline.auto` and friends in `scan_processor`/`preview_screen` are the
   payoff — and check the golden images again through the app.
4. Android: `cargo ndk` into `android/app/src/main/jniLibs/`, then
   `flutter build apk --release --split-per-abi`.

If the codegen fights the workspace layout, the fallback is a hand-written
`extern "C"` surface with `dart:ffi`; that is a new ADR superseding the
mechanism in ADR-001, not the shape.

## Wave 4: the bridge is wired

Done, and proved end to end:

- `flutter_rust_bridge_codegen` 2.13.0, crate and Dart package pinned to the
  same version. `flutter_rust_bridge.yaml` points at `crate::api`.
- `RustLib.init()` in `main.dart`, best effort: a missing library costs speed,
  not the app.
- `EnhanceService` sends the prepared RGB8 page and the crop to
  `rust.processPage`, encodes the answer, and falls back to the Dart pipeline if
  the crate cannot be reached (ADR-013).
- `cargo ndk -o android/app/src/main/jniLibs` for arm64-v8a, armeabi-v7a and
  x86_64; `flutter build apk --release --split-per-abi` produces 9.2 / 9.6 /
  9.8 MB APKs, each carrying `lib/<abi>/libscanner_core.so`.
- `flutter test`: 154 tests pass, including `test/enhance_rust_test.dart`, which
  asserts the engine that produced the file was `rust`.

What changed under `lib/`: `main.dart` (the init), `services/enhance_service.dart`
(the Rust path and the fallback), and `services/image_pipeline.dart`, which is
split into `prepareForPreset` / `applyToImage` / `encodePage` with the default
path byte-identical. Screens, widgets and theme are untouched (ADR-001).

## Not verified

- No device or emulator was attached, so the on-device load of the `.so` and the
  Android timing are unmeasured. The isolate-side `RustLib.init()` is exercised
  on the host by `test/enhance_rust_test.dart`; the Android loader path is the
  one thing left to a real run.
- Nothing in `lib/screens/`, `lib/widgets/`, `lib/theme/` moves (ADR-001).

## Traps found so far

- `auto_crop.dart` imports `package:flutter/foundation.dart`, so its recorder
  must run under `flutter test`; `dart run` cannot compile it.
- Dart's `List.sort` is not stable. `largest_boundaries` sorts regions by size,
  and equal sizes are the one place the port could pick a different candidate;
  the Rust side sorts by size then discovery index and says so in a comment.
- `image_pipeline.dart` reads `rowStride`; the recorders assert the buffers are
  tightly packed, which they are for RGB8 built by `Image.fromBytes`.
- `serde_json` sorts object keys unless `preserve_order` is on, which would
  silently reorder `.library/index.json`. It is on (ADR-011), and the model cases
  compare the JSON *text*, so a regression fails the test rather than the app.
- `ScanDocument.reorderPages` and friends also call `touch()`, which reads the
  clock. The Rust port splits that out: the operation and `touch(now)` are
  separate calls, and the oracle records only the page lists.
