# Glossary — the original's terms and their Rust names

| Dart | Meaning | Rust |
| --- | --- | --- |
| `CropQuad` | Quad in normalized 0..1 image coordinates, clockwise from top-left, plus `quarterTurns` | `models::crop_quad::CropQuad` |
| `quarterTurns` | Clockwise quarter turns applied before the crop | `CropQuad::quarter_turns` |
| `isFull` | The quad covers the whole frame, so no resampling | `CropQuad::is_full` |
| `ScanPreset` | Per-page filter: none, auto, colour, lighten, grayscale, blackWhite | `models::scan_preset::ScanPreset` |
| `SaveQuality` | Output cap: original, high, balanced, small | `models::save_quality::SaveQuality` |
| `maxEdge` | Cap on the long side, in pixels | `SaveQuality::max_edge` |
| `jpegQuality` | Encoder quality for the saved page | `SaveQuality::jpeg_quality` |
| `LibraryPaths.unfiled` | The `Unsorted` bucket for scans with no folder | `library_paths::UNFILED` |
| `safeName` | A name legal on Android, Windows and macOS | `library_paths::safe_name` |
| `folderDirName` | Directory name for a folder, or `Unsorted` | `library_paths::folder_dir_name` |
| `uniquePath` | A path in a directory that does not collide | `library_paths::unique_path` |
| `nameMatches` | Every word of the query appears in the title | `library_search::name_matches` |
| `searchByName` | Filter, keeping the library's own order | `library_search::search_by_name` |
| `flattenIllumination` | Estimate the scene light and divide it out | `image_pipeline::flatten_illumination` |
| `toneMap` | Anchor paper at white, pull ink to black, expand chroma | `image_pipeline::tone_map` |
| `sharpen` | Unsharp mask taken from luminance alone | `image_pipeline::sharpen` |
| `vibrance` | Amplify colour measured on a quarter-size copy | `image_pipeline::vibrance` |
| `cropPerspective` | Rectify the quad into a rectangle | `image_pipeline::crop_perspective` |
| `.library` | The app's hidden working directory | `library_paths::META` |
| `orig/` | Untouched captures, the source for every re-render | `library_paths::ORIGINALS` |
| `pages/` | Processed pages, what the PDF is built from | `library_paths::PAGES` |
