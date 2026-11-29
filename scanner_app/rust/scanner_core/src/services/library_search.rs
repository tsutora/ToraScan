//! Port of `lib/services/library_search.dart`.
//!
//! Only the name a scan was saved under is searched: ToraScan never reads the
//! page itself. Matching ignores case and runs of spaces, and every word of the
//! query has to appear somewhere in the name, so `kwitansi okt` finds
//! `Kwitansi Sewa Kendaraan Oktober 2026`.

use crate::{collapse_spaces, dart_trim};

fn normalize(value: &str) -> String {
    dart_trim(&collapse_spaces(&value.to_lowercase())).to_string()
}

/// Whether `title` answers `query`. An empty query answers everything.
pub fn name_matches(title: &str, query: &str) -> bool {
    let q = normalize(query);
    if q.is_empty() {
        return true;
    }
    let name = normalize(title);
    q.split(' ').all(|word| name.contains(word))
}

/// The names whose titles match `query`, in the order they were given.
pub fn search_by_name<'a>(titles: &[&'a str], query: &str) -> Vec<&'a str> {
    if normalize(query).is_empty() {
        return titles.to_vec();
    }
    titles
        .iter()
        .copied()
        .filter(|title| name_matches(title, query))
        .collect()
}
