# Decisions — ToraScan, Dart → Rust

One ADR per decision, numbered in order and never renumbered. A changed decision
gets a new ADR that supersedes the old one.

## ADR-001: Shape — a Rust core behind the existing Flutter UI

Status: accepted (2026-11-27)

Context: `scanner_app` is a Flutter/Dart Android app: 11,770 lines in `lib/`,
of which about 4,100 are logic and models and 5,800 are screens, widgets and
theme. The UI is the product: the Tora theme, the crop editor, the library
sheets. A pure-Rust UI (egui/slint) would mean rewriting all of it and would
lose the Material behaviour and the existing look.

Decision: the **logic** moves to Rust in `rust/scanner_core`, called from the
Flutter app through `flutter_rust_bridge`. The Dart UI, the theme and the
widget tree stay exactly as they are. The Android platform channel
(`torascan/storage`) stays Kotlin.

Consequences: the APK keeps its look and its permissions; the port can be
proved function by function; the UI is not a port target and is out of scope.
A pure-Rust UI remains possible later as a separate project.

## ADR-002: Equivalence bar — exact, with 1e-9 on floats

Status: accepted (2026-11-27)

Context: the user asked for byte-exact results where possible, and a float
tolerance of 1e-9 beyond which a difference is a bug.

Decision: strings, integers, booleans, JSON shapes and pixel buffers must match
exactly. Floating-point values match within `1e-9` of the larger magnitude
(absolute below 1). Every recorded case is compared at that bar by
`cargo test` in `rust/scanner_core`.

Consequences: a mismatch is fixed in the port, never in the cases. A widened
tolerance is a bug report, not a fix.

## ADR-003: rust-anything cannot see Dart, so the oracle is ours

Status: accepted (2026-11-27)

Context: rust-anything 5.0.1 ports TypeScript/JavaScript, Python, C, Go, Ruby,
Java, Kotlin, PHP, C# and PowerShell. Dart is not supported:
`rust-anything analyze --whole-app` on this repo sees only the 49-line
`MainActivity.kt` and marks it `blocked` (`io.flutter` = unknown,
`android.content` = none). `bridge`, `record`, `diff`, `gate` therefore have no
path to the 11,770 lines that matter.

Decision: build the same machinery by hand, with the same shape.
`tool/port_oracle.dart` runs the **real Dart functions** and writes
`rust/app-cases/<unit>.jsonl` — `{"unit","fn","args","out"}`, one case per line,
`out` being the returned value or `{"error": true}` when the original throws.
`rust/scanner_core/tests/oracle.rs` replays every case against the Rust port and
compares at the ADR-002 bar. Determinism comes from a seeded xorshift PRNG plus
hand-written edge cases, so a rerun produces the same 3,000+ cases.

Consequences: the cases are ground truth exactly as rust-anything's `record`
output is, and carry the same rule: never edit a case to make the port pass.
The steps the CLI would automate (`analyze`, `bridge`, `gate`) are done by hand
and documented in `MAP.md`.

## ADR-004: The codec stays in Dart; Rust takes raw pixels

Status: accepted (2026-11-27)

Context: `ImagePipeline.processPreset` decodes JPEG, bakes orientation,
downscales, rectifies, applies a preset, and re-encodes JPEG. The decode and the
encode come from Dart's `image` package. No two JPEG implementations produce
identical bytes: IDCT rounding, chroma subsampling and the quantisation tables
differ between `image`, libjpeg, zune-jpeg and jpeg-encoder. Porting the pixel
passes would otherwise be "byte-exact" only up to a codec that is not ours.

Decision: the boundary is **raw RGB8**. Dart keeps `decodeImage`,
`bakeOrientation`, `copyResize`, `copyRotate` and `encodeJpg`; Rust owns every
tonal pass (`flattenIllumination`, `toneMap`, `sharpen`, `vibrance`, `gray`,
`blackWhite`, `lighten`, `cropPerspective`). The oracle records the decoded
buffer going in and the processed buffer coming out, so the comparison is exact
and codec-independent.

Consequences: the final JPEG is byte-identical to today's app, because the same
Dart encoder writes it from the same pixels. The bridge carries one RGB buffer
per page (7 MB at 2400×1800) instead of a JPEG; `flutter_rust_bridge` passes
that as a zero-copy `Uint8List`. Porting the codec to Rust is a separate,
optional step (ADR-004 can be superseded if the user wants it).

## ADR-005: The path separator is a parameter

Status: accepted (2026-11-27)

Context: `LibraryPaths` reads `Platform.pathSeparator`. Cases are recorded on
Windows (`\`), the app runs on Android (`/`).

Decision: every path function takes the separator explicitly. Cases record the
separator they were produced with, and Rust unit tests cover `/` directly.

Consequences: no `cfg!(windows)` in the port; the same code is right on both.

## ADR-006: Targets

Status: accepted (2026-11-27)

Context: the app is Android 7.0+ (API 24), arm64-v8a, armeabi-v7a and x86_64.
`rust-anything doctor` reports NDK 28.2.13676358, the three Android Rust targets,
cargo-ndk and adb all present.

Decision: `scanner_core` builds for `aarch64-linux-android`,
`armv7-linux-androideabi`, `x86_64-linux-android` (JNI via cargo-ndk into
`android/app/src/main/jniLibs/`) and for the host `x86_64-pc-windows-msvc`,
where the tests run. Minimum Rust 1.85, edition 2021.

Consequences: no dependency that needs a C toolchain on the host (`cc` is not on
PATH here); `image`'s pure-Rust features only, if it is ever needed.

## ADR-007: Checkpoints

Status: accepted (2026-11-27)

Decision: stop for the user's go-ahead after each wave in `MAP.md`, reporting
cases matched, fmt/clippy/test status and what is left.

Consequences: no silent multi-wave progress.

## ADR-008: Recorded strings are UTF-8 round-tripped

Status: accepted (2026-11-27)

Context: `LibraryPaths.safeName` truncates to 80 **UTF-16 code units**, which
can cut a surrogate pair in half. Dart then holds a lone surrogate; writing it
to a file (or a JSON case) replaces it with U+FFFD, and a Rust `String` cannot
hold it at all.

Decision: the oracle round-trips every recorded string through UTF-8
(`utf8.decode(utf8.encode(s), allowMalformed: true)`), and the port truncates by
UTF-16 units and decodes lossily. Both sides therefore produce U+FFFD for a cut
pair. This is the only normalisation in the recording, and it is the encoding
every result is eventually written in anyway.

Consequences: names stay byte-identical to what the app writes to disk. The
in-memory difference (Dart keeps the lone surrogate for a moment) is not
observable outside the process.

## ADR-009: Port order — waves

Status: accepted (2026-11-27)

Context: units are ordered so a unit's dependencies are already in Rust.

Decision:

| Wave | Units |
| ---: | --- |
| 0 | `crop_quad`, `scan_preset`, `save_quality`, `library_paths`, `library_search` |
| 1 | `crop_geometry`, `auto_crop`, `image_pipeline` (pixel passes) |
| 2 | `scan_document`, `scan_folder`, `document_draft`, `scan_store` |
| 3 | `scan_processor`, `document_import`, `scan_flow`, `pdf_builder` |
| — | `screens/`, `widgets/`, `theme/`, `main.dart`, `MainActivity.kt`, `scan_store` (keep) |

Consequences: each wave is provable on its own.

## ADR-010: `auto_crop` takes the reduced image

Status: accepted (2026-11-27)

Context: `AutoCrop.detectImage` downscales the capture to 220 px on its long
side with the `image` package's `Interpolation.average`, then analyses it. That
resampler is the same kind of boundary as the codec in ADR-004: reproducing its
exact pixel averaging is a separate port of `image`'s resampling code.

Decision: Dart keeps the decode and the analysis resize; Rust takes the already
reduced RGB image and returns the quad. `AutoCrop.detectBytes`/`detect` (file
read, decode, `compute`) stay Dart.

Consequences: the detection is byte-exact against the original because both
sides analyse the same buffer. `test/port_auto_crop_oracle_test.dart` records
the reduced fixture, and it has to run under `flutter test` because
`auto_crop.dart` imports `package:flutter/foundation.dart` for `compute` — a
a plain `dart run` cannot compile it.

## ADR-011: The models move, the store's I/O stays Dart

Status: accepted (2026-11-27)

Context: `scan_store.dart` is 608 lines of `Directory`/`File`/`PdfBuilder`/
`StorageService` calls around three models. Moving it would mean porting file
I/O, PDF generation and the Android storage channel — glue, not logic — and it
would put the app's database behind a bridge for no behavioural gain. What does
matter is the data contract: `.library/index.json` and `folders.json` are
written from `ScanDocument.toJson` and `ScanFolder.toJson`, so those files must
be reproducible byte for byte, key order included.

Decision: `ScanDocument`, `ScanFolder` and `DocumentDraft` move to Rust.
`scan_store` stays Dart and keeps its filesystem work; it will call the ported
models through the bridge when wave 4 lands. `serde_json` is built with
`preserve_order`, because without it the keys come out sorted and the files stop
matching.

Timestamps are opaque ISO-8601 strings owned by Dart: `touch()` takes the new
value instead of reading a clock, so the port can never invent a timestamp and
the JSON text stays identical.

Consequences: the JSON text is compared exactly (not parsed) in
`tests/models_oracle.rs`. `_copyTitle`, `_freshId` and the migration code stay
Dart with the store; they are not ported and are not needed by anything else.

## ADR-012: Wave 3 stays Dart — the logic port ends here

Status: accepted (2026-11-27)

Context: the four units left in the plan turned out to hold no portable logic.

- `scan_processor` (162 lines) decodes, bakes orientation, resizes with
  `Interpolation.average`, calls `AutoCrop.detectImage`, crops, calls
  `ImagePipeline.auto` and re-encodes. Everything except the orchestration is
  already either in Rust or excluded by ADR-004/ADR-010; the orchestration
  itself is `compute()` and `File.writeAsBytes`.
- `document_import` (101 lines) is `FilePicker`, `Printing.raster` and an RGBA
  composite — platform plugins plus the codec.
- `scan_flow` (513 lines) is `BuildContext`, `Navigator`, three dialogs and two
  widgets. It is the UI (ADR-001).
- `pdf_builder` (34 lines) writes PDFs with the `pdf` package.

Decision: all four stay Dart. The Rust crate is now the whole logic layer; what
remains is wiring it in.

Consequences: no unit is left open except the bridge. A later session that wants
more in Rust has to move a boundary (ADR-004's codec, or ADR-001's UI), not port
a unit.

## ADR-013: The bridge carries the crop and the preset; Dart keeps the codec

Status: accepted (2026-11-27)

Context: wiring the crate in could have gone two ways. Hand the whole file to
Rust and re-implement decode/resize/JPEG-encode there, or keep the codec in Dart
and cross the boundary with pixels. ADR-004 already picked the second, but the
first version of `processPreset` mixed the two halves in one function, so there
was nowhere to cut.

Decision: `ImagePipeline.processPreset` is split into `prepareForPreset`
(decode, bake orientation, cap the long side, bake the quarter turn),
`applyToImage`/`cropPerspective` (the tonal work) and `encodePage`. The default
path is unchanged — the same three calls in the same order, so the 161 recorded
image cases still pass byte for byte. `EnhanceService` takes the prepared page,
sends the RGB8 buffer plus the crop corners to `rust.processPage`, and encodes
the buffer that comes back.

Consequences: the codec stays in one implementation, so no JPEG-encoder
difference can ever show up as a visual regression. The bridge carries one
`Uint8List` in and one out per page, which is the cheapest thing it can carry.
`test/enhance_rust_test.dart` runs the real path — compute isolate, library
load, Rust, encode — and compares the written JPEG to `processPreset` for all
six presets plus a crop with a quarter turn, and asserts the engine reported was
`rust`, so a silent fallback cannot pass as a working bridge.

`EnhanceService` falls back to the Dart pipeline if the crate cannot be reached,
and says so in debug builds. The fallback is the reference implementation, so it
cannot change a page; it exists because a missing `.so` should cost speed, not
the app.

## ADR-014: A PDF page is built once, in parallel

Status: accepted (2026-11-27)

Context: importing a PDF was the slowest thing in the app. Each page went
RGBA (platform renderer) -> white paper + `compositeImage` -> JPEG q92 -> file,
then `ScanProcessor.prepare` read that file back, decoded it, re-encoded at q95
and built the preview: two full JPEG encodes and one decode per page, one page
at a time, with the renderer idle while the encoder worked.

Decision: `DocumentImport.importPdf` builds the capture directly from the
renderer's RGBA in one isolate pass — alpha flattened onto white in integer
maths into an RGB buffer, resize only if the page exceeds `maxDimension`, one
q95 encode, plus the 420 px preview. Up to `parallelPages = 3` pages are in
flight while `Printing.raster` keeps producing them, and the page order is held
by index so a late page cannot shuffle the document. `withThumbnail: false`
skips the preview for the editor's merge, which never reads it.

Consequences: a page sees one lossy generation instead of two, so imports are
slightly cleaner, not just faster. Measured on the host at 200 dpi A4
(1654x2339), `test/import_bench_test.dart`: one page 1040 ms -> 259 ms (4.0x);
six pages 6240 ms (old, per-page median x6) -> 809 ms with three in flight
(7.7x). Host is JIT on a desktop CPU: the ratio should hold on a phone because
both sides are dominated by the same JPEG encode, but the absolute numbers will
be larger.

The trade is memory: three page buffers of ~15 MB RGBA plus an 11 MB RGB copy
each. That is the reason for the bound, and the reason it is three and not one
per core.


