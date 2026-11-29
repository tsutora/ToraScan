//! Port of `lib/services/library_paths.dart`.
//!
//! The on-disk layout of the library:
//!
//! ```text
//! ToraScan/
//!   Uji mutu/                     one directory per in-app folder
//!     Ajakak.pdf                  one PDF per scan, named after it
//!   Unsorted/                     scans that are not in a folder
//!   .library/                     internal working data, hidden from the browser
//!     index.json
//!     folders.json
//!     1793170674361116/
//!       pages/page_01.jpg
//!       orig/page_01.jpg
//! ```
//!
//! Every function takes the separator explicitly: the original reads
//! `Platform.pathSeparator`, which is `'/'` on Android and `'\\'` on the host
//! the cases were recorded on.

use crate::{collapse_spaces, dart_trim, utf16_truncate};

pub const UNFILED: &str = "Unsorted";
pub const META: &str = ".library";
pub const PAGES: &str = "pages";
pub const ORIGINALS: &str = "orig";
pub const INDEX: &str = "index.json";
pub const FOLDERS: &str = "folders.json";

/// Characters illegal in a file name on Android, Windows and macOS, plus the
/// control range.
fn is_illegal(c: char) -> bool {
    matches!(c, '\\' | '/' | ':' | '*' | '?' | '"' | '<' | '>' | '|') || (c as u32) <= 0x1F
}

/// A name that is safe to use as a file or directory on every platform.
pub fn safe_name(raw: &str, fallback: &str) -> String {
    let replaced: String = raw
        .chars()
        .map(|c| if is_illegal(c) { '_' } else { c })
        .collect();
    let spaced = collapse_spaces(&replaced);
    // Trailing dots and spaces are legal on Android but break when the folder
    // is copied to Windows over USB, so they are stripped here.
    let stripped = spaced.trim_end_matches(['.', ' ']);
    let mut cleaned = dart_trim(stripped).to_string();
    if cleaned.encode_utf16().count() > 80 {
        cleaned = utf16_truncate(&cleaned, 80);
        cleaned = dart_trim(&cleaned).to_string();
    }
    if cleaned.is_empty() {
        fallback.to_string()
    } else {
        cleaned
    }
}

/// The directory name for a folder, or the unfiled bucket when there is none.
pub fn folder_dir_name(folder_name: Option<&str>) -> String {
    let Some(name) = folder_name else {
        return UNFILED.to_string();
    };
    if dart_trim(name).is_empty() {
        return UNFILED.to_string();
    }
    let name = safe_name(name, UNFILED);
    // A user folder may not take the unfiled bucket's name.
    if name.to_lowercase() == UNFILED.to_lowercase() {
        return format!("{name} (2)");
    }
    name
}

/// A path inside `directory` that does not collide with an existing file.
///
/// `ignore_path` is the file being renamed or moved, so it does not count as a
/// collision with itself. `exists` is the filesystem, injected so the rule can
/// be tested without one.
pub fn unique_path<F>(
    directory: &str,
    file_name: &str,
    ignore_path: Option<&str>,
    sep: char,
    exists: F,
) -> String
where
    F: Fn(&str) -> bool,
{
    let mut stem = file_name;
    let mut extension = "";
    // `lastIndexOf('.') > 0` keeps a leading dot as part of the stem.
    if let Some(dot) = file_name.rfind('.') {
        if dot > 0 {
            stem = &file_name[..dot];
            extension = &file_name[dot..];
        }
    }

    let mut candidate = format!("{directory}{sep}{stem}{extension}");
    let mut counter = 2;
    while exists(&candidate) && Some(candidate.as_str()) != ignore_path {
        candidate = format!("{directory}{sep}{stem} ({counter}){extension}");
        counter += 1;
    }
    candidate
}

pub fn join(a: &str, b: &str, sep: char) -> String {
    format!("{a}{sep}{b}")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{is_dart_whitespace, is_ecma_space};

    #[test]
    fn android_separator_is_a_forward_slash() {
        assert_eq!(
            join("/storage/emulated/0/ToraScan", UNFILED, '/'),
            "/storage/emulated/0/ToraScan/Unsorted"
        );
        assert_eq!(
            unique_path(
                "/storage/emulated/0/ToraScan/Unsorted",
                "Scan.pdf",
                None,
                '/',
                |_| false
            ),
            "/storage/emulated/0/ToraScan/Unsorted/Scan.pdf"
        );
        assert_eq!(
            unique_path("/l", "Scan.pdf", None, '/', |p| p.ends_with("Scan.pdf")
                || p.ends_with("Scan (2).pdf")),
            "/l/Scan (3).pdf"
        );
    }

    #[test]
    fn trim_set_includes_nel_but_the_space_class_does_not() {
        assert!(is_dart_whitespace('\u{0085}'));
        assert!(!is_ecma_space('\u{0085}'));
        assert_eq!(safe_name("\u{0085}  x  \u{0085}", "Untitled"), "x");
    }
}
