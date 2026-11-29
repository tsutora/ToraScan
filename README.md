# ToraScan

An Android document scanner that turns photos of paper into clean, readable pages and PDFs — and then lets you actually keep them tidy. Everything runs on the phone.

**No ads. No cloud. No gimmicks.** No account, no watermark, no subscription, no tracking, and no `INTERNET` permission at all: the app physically cannot upload your documents.

Version 1.0.0 (`com.ownscan.scanner_app`) · Android 7.0+ (API 24)

| Library | Select & merge | Compress PDF | File details |
| --- | --- | --- | --- |
| ![Library](scanner_app/docs/screenshots/library.png) | ![Select and merge](scanner_app/docs/screenshots/select-and-merge.png) | ![Compress PDF](scanner_app/docs/screenshots/compress-pdf.png) | ![File details](scanner_app/docs/screenshots/file-details.png) |

## Built on a Rust core

The parts that decide how a page looks are written in Rust (`scanner_app/rust/scanner_core`), not Dart:

- illumination flattening, white balance and tone mapping
- sharpening, ink stretch and vibrance
- perspective crop and all six scan presets
- automatic page detection
- the document, folder and draft models, including the on-disk JSON
- library file naming, collision suffixes and search

Flutter keeps the interface and the codec (decode, resize, JPEG encode), so no pixel crosses the bridge twice and no JPEG encoder difference can change what a page looks like. The bridge is `flutter_rust_bridge`; the native library ships in every APK (`lib/<abi>/libscanner_core.so`).

That split is why the app is quick on a mid-range phone: a 1200×1600 page goes through the whole enhancement in roughly a quarter of the time the Dart pipeline took, and a PDF page is imported in one build instead of a throwaway encode plus a re-decode. If the native library ever fails to load, the app falls back to the Dart reference pipeline — same pixels, less speed — and the header tag stops claiming "Rust".

## What it does

**Scan and enhance**
- Filters: **As scanned, Enhanced, Lighten, Gray, B&W** — chosen per page.
- Enhanced flattens uneven lighting and shadows.
- Automatic page detection, with a manual eight-point crop.
- Output quality: Original, High, Balanced, Small.

**Organise, without a filing headache**
- The library is a real folder, `/storage/emulated/0/ToraScan`, readable by any file manager and over USB.
- Folders with drag-to-reorder, and an **All** sheet that lists every folder — tap one to open it straight from the list.
- **Search finds folders as well as scans**: type a folder name and it appears above the matching scans.
- Rename, Copy (duplicates the pages *and* the PDF), Delete, Share.
- One PDF per document, rebuilt whenever its pages change.
- **Details** on any scan: folder, page count, PDF size, page-file size, original-capture size, total on disk, the quality it was saved at, created/updated stamps, and the exact paths.

**PDF tools**
- **Compress PDF** with four levels, and an estimate per level measured from the document's own first page — not a table of guesses. The chosen size is remembered, so a later edit rebuilds at that size instead of quietly growing the file back.
- **Merge** several scans into one: long-press to start picking, the picked rows are numbered in the order their pages will land, then Merge. Pages are copied, never re-encoded, so merging costs no quality; the sources stay put unless you delete them.
- Reorder pages, merge a PDF into an existing document, change the filter per page.

## Build

Requirements: Flutter 3.x stable, Android SDK 36, JDK 17, Rust with the Android targets, `cargo-ndk`, and `flutter_rust_bridge_codegen` 2.13.

```bash
# 1. the native core, for every ABI the APK ships
cd scanner_app/rust
cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 \
  -o ../android/app/src/main/jniLibs build --release

# 2. the bridge bindings (only after changing rust/scanner_core/src/api)
flutter_rust_bridge_codegen generate

# 3. the app — the script names the outputs after the app and the version
cd ..
flutter pub get
tool/build_apk.sh --obfuscate --split-debug-info=build/symbols
```

Outputs land in `build/app/outputs/flutter-apk/`:

| APK | Size | Target |
| --- | --- | --- |
| `ToraScan-1.1.0-arm64-v8a.apk` | ~9.6 MB | most phones from 2016 onward |
| `ToraScan-1.1.0-armeabi-v7a.apk` | ~9.3 MB | older 32-bit devices |
| `ToraScan-1.1.0-x86_64.apk` | ~9.8 MB | emulators |

The number in the name is the `version` in `pubspec.yaml` at build time, so a
file on its way to a phone says what it is and which build it came from.
`tool/build_apk.sh` runs the build and then removes Flutter's own
`app-<abi>-release.apk` copies, which the tool needs mid-build but nobody should
end up sharing.

`jniLibs/` and `rust/target/` are build output and are not committed. Release builds are currently signed with the debug keystore: they install over earlier builds of the same app, but are not ready for Play Store upload.

Tests: `flutter test` for the app, `cargo test` inside `scanner_app/rust` for the core. The recorded cases live in `rust/app-cases`, which is not committed — regenerate them with the scripts in `scanner_app/tool/` before running the Rust suites.

## Permissions

What the release APK actually requests (`aapt dump permissions`):

| Permission | Purpose |
| --- | --- |
| `CAMERA` | taking the page photos |
| `MANAGE_EXTERNAL_STORAGE` (API 30+) / `READ_EXTERNAL_STORAGE` + `WRITE_EXTERNAL_STORAGE` (API ≤ 28) | writing the library into `/storage/emulated/0/ToraScan` |
| `ACCESS_NETWORK_STATE` | pulled in by `androidx.core`; it only reads whether a network exists, it grants no access to one |

The camera plugin declares `RECORD_AUDIO` so it can record video. ToraScan only
takes stills, so the build strips it (`tools:node="remove"` in the app manifest)
— the APK does not ask for the microphone.

The release manifest has **no `INTERNET` permission**.

## Where files go

```
/storage/emulated/0/ToraScan/<Folder>/<Document>.pdf    shareable PDF
/storage/emulated/0/ToraScan/.library/<id>/orig/        untouched captures
/storage/emulated/0/ToraScan/.library/<id>/pages/       processed pages
/storage/emulated/0/ToraScan/.library/index.json        library index
```

`.library/` is the app's database. Copy it when backing up the folder, and leave it in place while the app is installed.

## Limits

- No OCR and no text search inside a document; search matches names only.
- Portrait only.
- Android only.
- No cloud sync or accounts, by design.
