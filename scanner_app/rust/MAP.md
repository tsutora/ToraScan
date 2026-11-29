# Map — ToraScan, Dart → Rust

The plan and the claims. The measured state is `rust/PORT_MAP.md`; the decisions
are `DECISIONS.md`; the names are `GLOSSARY.md`.

## Goal

Move ToraScan's logic from Dart to Rust in `rust/scanner_core`, called from the
unchanged Flutter UI through `flutter_rust_bridge` (ADR-001), proved against
cases recorded from the real Dart functions (ADR-003), byte-exact with a 1e-9
float tolerance (ADR-002).

## How a unit is proved

```sh
dart run tool/port_oracle.dart     # record every unit from the Dart original
cd rust && cargo test              # replay them against the Rust port
cargo fmt --all && cargo clippy --all-targets -- -D warnings
```

`cargo test` prints `<unit>: N/N cases match` per unit. A mismatch is a bug in
the port (ADR-002).

## Units

| State | Unit | Wave | Dart source | Rust | Cases |
| --- | --- | ---: | --- | --- | ---: |
| done | `crop_quad` | 0 | `lib/models/crop_quad.dart` | `src/models/crop_quad.rs` | 2036 |
| done | `scan_preset` | 0 | `lib/models/scan_preset.dart` | `src/models/scan_preset.rs` | 24 |
| done | `save_quality` | 0 | `lib/models/save_quality.dart` | `src/models/save_quality.rs` | 22 |
| done | `library_paths` | 0 | `lib/services/library_paths.dart` | `src/services/library_paths.rs` | 726 |
| done | `library_search` | 0 | `lib/services/library_search.dart` | `src/services/library_search.rs` | 210 |
| keep | `crop_geometry` | — | `lib/screens/crop_geometry.dart` | stays Dart | — |
| done | `auto_crop` | 1 | `lib/services/auto_crop.dart` | `src/services/auto_crop.rs` | 9 |
| done | `image_pipeline` | 1 | `lib/services/image_pipeline.dart` | `src/services/image_pipeline/` | 161 |
| done | `scan_document` | 2 | `lib/models/scan_document.dart` | `src/models/scan_document.rs` | 182 |
| done | `scan_folder` | 2 | `lib/models/scan_folder.dart` | `src/models/scan_folder.rs` | 11 |
| done | `document_draft` | 2 | `lib/models/document_draft.dart` | `src/models/document_draft.rs` | 148 |
| keep | `scan_store` | — | `lib/services/scan_store.dart` | stays Dart (I/O glue) | — |
| keep | `scan_processor` | — | `lib/services/scan_processor.dart` | stays Dart (codec + `compute`) | — |
| keep | `document_import` | — | `lib/services/document_import.dart` | stays Dart (plugins) | — |
| keep | `scan_flow` | — | `lib/services/scan_flow.dart` | stays Dart (UI flow) | — |
| keep | `pdf_builder` | — | `lib/services/pdf_builder.dart` | stays Dart (`pdf` package) | — |
| keep | UI: `screens/`, `widgets/`, `theme/`, `main.dart` | — | stays Dart | — | — |
| keep | `MainActivity.kt` (storage channel) | — | stays Kotlin | — | — |
| open | bridge: `flutter_rust_bridge` wiring | 4 | — | `rust/api` | — |

`crop_geometry` is `keep`: it is the crop screen's handle layout and hit
testing, and that screen stays Flutter (ADR-001), so moving the geometry to
Rust would add a bridge hop for no gain.

`scan_store` is `keep` for the same reason at a different level: it is
`Directory`/`File`/`PdfBuilder`/`StorageService` glue around the models. Its data
contract moved (ADR-011); its I/O did not.

Wave 3 is entirely `keep`, and that is the end of the logic port: what is left
in Dart is the Flutter UI (ADR-001), the codec and resamplers (ADR-004), and the
platform plugins. There is no logic left to move — only the bridge that lets the
app call what is already in Rust.

## Measured

`cargo test` on 2026-11-27, host x86_64-pc-windows-msvc:

| Unit | Cases | Result |
| --- | ---: | --- |
| `crop_quad` | 2036 | 2036/2036 exact |
| `library_paths` | 726 | 726/726 exact |
| `library_search` | 210 | 210/210 exact |
| `scan_preset` | 24 | 24/24 exact |
| `save_quality` | 22 | 22/22 exact |
| `image_pipeline` | 161 | 161/161 byte-exact RGB |
| `auto_crop` | 9 | 9/9 exact quads |
| `scan_document` | 182 | 182/182 exact JSON text |
| `scan_folder` | 11 | 11/11 exact JSON text |
| `document_draft` | 148 | 148/148 exact |

Speed on a 1200x1600 page (`dart run tool/bench_port.dart` vs
`cargo run --release --example bench`), ms, three runs each:

| Stage | Dart (JIT) | Rust (release) |
| --- | ---: | ---: |
| flatten | 162 / 150 / 146 | 41 / 42 / 39 |
| tone | 184 / 156 / 157 | 41 / 42 / 38 |
| tone+saturation | 249 / 249 / 248 | 72 / 70 / 70 |
| sharpen | 86 / 69 / 68 | 13 / 11 / 13 |
| **auto (whole preset)** | 479 / 461 / 458 | 122 / 124 / 130 |
| blackWhite | 239 / 195 / 190 | 57 / 59 / 58 |

The Dart side is JIT, not AOT, so this is an upper bound: a release APK narrows
the gap. The Rust numbers include nothing but the pass itself.

## Out of scope

- The Flutter UI (ADR-001).
- The JPEG/PNG codec (ADR-004).
- `share_plus`, `printing`, `camera`, `image_picker`, `file_picker`: platform
  plugins, not logic.
- `tool/*.dart`: development tools, not shipped.

## Open questions

- Resolved: `scan_store` stays Dart and only its models moved (ADR-011).
- Resolved: the bridge is generated and wired (ADR-013). `EnhanceService` calls
  `rust.processPage`; the Dart pipeline is the fallback and the reference.
- Open: nobody has run the app on a device. The APK carries
  `lib/<abi>/libscanner_core.so` and the host tests exercise the isolate-side
  load, but the Android loader has not been seen working.
