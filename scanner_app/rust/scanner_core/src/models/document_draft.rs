//! Port of `lib/models/document_draft.dart`.
//!
//! An in-memory edit of a saved document. Nothing here writes to the library:
//! the editor renders changed pages into a temporary folder and this records
//! what should replace what.

use super::crop_quad::CropQuad;
use super::scan_document::ScanDocument;
use super::scan_preset::ScanPreset;

/// One page while a saved document is being edited.
#[derive(Debug, Clone, PartialEq)]
pub struct DraftPage {
    /// The page file in the library. For a page that arrived from a merged PDF
    /// this is a temporary file until the edit is saved.
    pub page_path: String,
    /// The untouched source a different filter is rendered from.
    pub original_path: String,
    pub preset: ScanPreset,
    /// The preset the page had when editing began.
    pub source_preset: ScanPreset,
    pub crop: CropQuad,
    /// A fresh render that replaces `page_path` when the edit is saved.
    pub render_path: Option<String>,
    /// True for a page that arrived from a merged PDF and has no library files.
    pub is_new: bool,
    /// For a new page, the temporary file to copy into `orig/` on save.
    pub temp_original_path: Option<String>,
}

impl DraftPage {
    /// What the editor shows: the pending render, or the page on disk.
    pub fn display_path(&self) -> &str {
        self.render_path.as_deref().unwrap_or(&self.page_path)
    }

    pub fn changed(&self) -> bool {
        self.render_path.is_some() || self.is_new
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct DocumentDraft {
    pub pages: Vec<DraftPage>,
    dirty: bool,
}

impl DocumentDraft {
    pub fn from_document(doc: &ScanDocument) -> Result<Self, String> {
        let mut pages = Vec::with_capacity(doc.page_count());
        for i in 0..doc.page_count() {
            let preset = *doc
                .page_presets
                .get(i)
                .ok_or_else(|| format!("RangeError: no preset for page {i}"))?;
            let crop = doc
                .page_crops
                .get(i)
                .cloned()
                .ok_or_else(|| format!("RangeError: no crop for page {i}"))?;
            let original = doc
                .original_paths
                .get(i)
                .cloned()
                .ok_or_else(|| format!("RangeError: no original for page {i}"))?;
            pages.push(DraftPage {
                page_path: doc.page_paths[i].clone(),
                original_path: original,
                preset,
                source_preset: preset,
                crop,
                render_path: None,
                is_new: false,
                temp_original_path: None,
            });
        }
        Ok(Self {
            pages,
            dirty: false,
        })
    }

    /// True once anything that would change the saved document has been done.
    pub fn dirty(&self) -> bool {
        self.dirty
    }

    pub fn length(&self) -> usize {
        self.pages.len()
    }

    /// Rearranges the pages; `order[i]` is the current index that becomes
    /// position `i`. Every part of a page moves with it, so a page can never end
    /// up wearing another page's preset.
    pub fn apply_order(&mut self, order: &[usize]) -> Result<(), String> {
        let mut reordered = Vec::with_capacity(order.len());
        for &i in order {
            let page = self
                .pages
                .get(i)
                .cloned()
                .ok_or_else(|| format!("RangeError: {i} is out of range"))?;
            reordered.push(page);
        }
        self.pages = reordered;
        self.dirty = true;
        Ok(())
    }

    /// Appends pages imported from a merged PDF. An empty list changes nothing.
    pub fn add_all(&mut self, more: Vec<DraftPage>) {
        if more.is_empty() {
            return;
        }
        self.pages.extend(more);
        self.dirty = true;
    }

    /// Points `index` at a fresh render, or back at the library file when
    /// `render_path` is None.
    pub fn set_render(
        &mut self,
        index: usize,
        preset: ScanPreset,
        render_path: Option<String>,
    ) -> Result<(), String> {
        let page = self
            .pages
            .get_mut(index)
            .ok_or_else(|| format!("RangeError: {index} is out of range"))?;
        page.preset = preset;
        page.render_path = render_path;
        self.dirty = true;
        Ok(())
    }

    /// Marks the draft as changed after a bulk operation that edited pages in
    /// place.
    pub fn mark_dirty(&mut self) {
        self.dirty = true;
    }
}
