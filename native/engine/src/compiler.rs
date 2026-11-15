use std::collections::VecDeque;
use std::num::NonZeroUsize;
use std::ops::Range;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{LazyLock, Mutex};

use anyhow::{Result, ensure};
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use time::{OffsetDateTime, UtcOffset};
use typst::diag::{FileError, FileResult, Severity, SourceDiagnostic, SourceResult};
use typst::foundations::{Bytes, Datetime};
use typst::layout::{PageRanges, PagedDocument};
use typst::syntax::{FileId, Source, VirtualPath};
use typst::text::{Font, FontBook};
use typst::utils::LazyHash;
use typst::{Library, LibraryExt, World};
use typstyle_core::{Config, Typstyle};

const DEFAULT_TOP_INSET: f64 = 4.0;
const RETAINED_PREVIEWS: usize = 64;
const CACHE_SWEEP_INTERVAL: usize = 32;
const CACHE_GENERATIONS: usize = 4;
const HEADER: &str =
    "#set text(font: \"New Computer Modern\", size: 12pt)\n#set page(fill: white)\n";
const FONTS: [&[u8]; 4] = [
    include_bytes!("../../../src/assets/fonts/NewCM10-Regular.otf"),
    include_bytes!("../../../src/assets/fonts/NewCM10-Bold.otf"),
    include_bytes!("../../../src/assets/fonts/NewCM10-Italic.otf"),
    include_bytes!("../../../src/assets/fonts/NewCMMath-Regular.otf"),
];

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct CompileRequest {
    pub source: String,
    pub prelude: String,
    pub width: f64,
    pub height: f64,
    pub top_inset: Option<f64>,
    pub page_fill: Option<String>,
}

#[derive(Deserialize)]
struct PreviewRequest {
    id: Option<String>,
    #[serde(flatten)]
    request: CompileRequest,
}

impl CompileRequest {
    fn wrap(&self) -> Result<WrappedSource> {
        let Self {
            source,
            prelude,
            width,
            height,
            top_inset,
            page_fill,
        } = self;
        ensure!(
            width.is_finite() && *width > 0.0 && height.is_finite() && *height > 0.0,
            "Text box dimensions must be positive finite numbers."
        );
        let inset = top_inset.unwrap_or(DEFAULT_TOP_INSET);
        ensure!(
            inset.is_finite(),
            "Text box top inset must be a finite number."
        );
        // Match the web wrapper, including the minimum usable height for small boxes.
        let inset = inset.max(0.0).min(height - 1.0_f64.min(height / 2.0));
        let fill = page_fill.as_deref().unwrap_or_default().trim();
        let fill_rule = if fill.is_empty() {
            String::new()
        } else {
            format!("#set page(fill: {fill})")
        };
        let mut text = String::from(HEADER);
        text.push_str(prelude);
        let prelude_range = HEADER.len()..text.len();
        text.push_str(&format!(
            "\n#set page(width: {width}pt, height: {height}pt, margin: (left: 0pt, right: 0pt, top: {inset}pt, bottom: 0pt))\n{fill_rule}\n#block(width: 100%, height: 100%, clip: true)[\n"
        ));
        let source_start = text.len();
        text.push_str(source);
        let source_range = source_start..text.len();
        text.push_str("\n]");
        Ok(WrappedSource {
            text,
            prelude: prelude_range,
            source: source_range,
        })
    }
}

struct WrappedSource {
    text: String,
    prelude: Range<usize>,
    source: Range<usize>,
}

static RUNTIME: LazyLock<Runtime> = LazyLock::new(|| {
    let fonts: Vec<_> = FONTS
        .into_iter()
        .flat_map(|data| Font::iter(Bytes::new(data)))
        .collect();
    let book = LazyHash::new(FontBook::from_fonts(&fonts));
    Runtime {
        library: LazyHash::new(Library::default()),
        book,
        fonts,
        sources: Mutex::new(PreviewSources::default()),
        compiles: AtomicUsize::new(0),
    }
});

struct Runtime {
    library: LazyHash<Library>,
    book: LazyHash<FontBook>,
    fonts: Vec<Font>,
    sources: Mutex<PreviewSources>,
    compiles: AtomicUsize,
}

#[derive(Default)]
struct PreviewSources {
    recent: VecDeque<(String, Source)>,
}

impl PreviewSources {
    fn update(&mut self, key: &str, text: String) -> Source {
        let entry = if let Some(index) = self.recent.iter().position(|(id, _)| id == key) {
            let (id, mut source) = self.recent.remove(index).unwrap();
            // Typst diffs the text and reparses the changed range. The untouched
            // nodes keep their spans, which lets the layout cache reuse them.
            source.replace(&text);
            (id, source)
        } else {
            // Typst permanently interns FileIds in a 16-bit space. Reuse the
            // least recent slot for a new box instead of interning box IDs.
            let file = if self.recent.len() == RETAINED_PREVIEWS {
                self.recent.pop_front().unwrap().1.id()
            } else {
                let path = format!("/.typstability/{}/preview.typ", self.recent.len());
                FileId::new(None, VirtualPath::new(path))
            };
            (key.to_owned(), Source::new(file, text))
        };
        let source = entry.1.clone();
        self.recent.push_back(entry);
        source
    }
}

struct BoxWorld<'a> {
    runtime: &'a Runtime,
    source: &'a Source,
    now: OffsetDateTime,
}

impl World for BoxWorld<'_> {
    fn library(&self) -> &LazyHash<Library> {
        &self.runtime.library
    }
    fn book(&self) -> &LazyHash<FontBook> {
        &self.runtime.book
    }
    fn main(&self) -> FileId {
        self.source.id()
    }

    fn source(&self, id: FileId) -> FileResult<Source> {
        if id == self.main() {
            Ok(self.source.clone())
        } else {
            Err(FileError::NotFound(id.vpath().as_rooted_path().into()))
        }
    }

    fn file(&self, id: FileId) -> FileResult<Bytes> {
        self.source(id).map(Bytes::from_string)
    }

    fn font(&self, index: usize) -> Option<Font> {
        self.runtime.fonts.get(index).cloned()
    }

    fn today(&self, offset: Option<i64>) -> Option<Datetime> {
        let offset = match offset {
            Some(hours) => {
                UtcOffset::from_whole_seconds(i32::try_from(hours).ok()?.checked_mul(3600)?).ok()?
            }
            None => UtcOffset::local_offset_at(self.now).unwrap_or(UtcOffset::UTC),
        };
        let local = self.now.to_offset(offset);
        Datetime::from_ymd(local.year(), local.month().into(), local.day())
    }
}

#[derive(Serialize)]
pub(crate) struct Diagnostic {
    pub message: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    hint: Option<String>,
    severity: &'static str,
    #[serde(flatten, skip_serializing_if = "Option::is_none")]
    range: Option<EditorRange>,
}

#[derive(Serialize)]
struct EditorRange {
    section: &'static str,
    start: usize,
    end: usize,
}

impl Diagnostic {
    fn from_typst(
        issue: &SourceDiagnostic,
        source: &Source,
        sections: &[(&'static str, Range<usize>)],
    ) -> Self {
        let range = source.range(issue.span).and_then(|range| {
            sections
                .iter()
                .find(|(_, section)| section.start <= range.start && range.start <= section.end)
                .and_then(|(section, bound)| {
                    let prefix = source.text().get(bound.start..range.start)?;
                    let marked = source.text().get(range.start..range.end.min(bound.end))?;
                    let start = prefix.encode_utf16().count();
                    Some(EditorRange {
                        section,
                        start,
                        end: start + marked.encode_utf16().count(),
                    })
                })
        });
        let hint = (!issue.hints.is_empty()).then(|| issue.hints.join("\n"));
        let severity = match issue.severity {
            Severity::Error => "error",
            Severity::Warning => "warning",
        };
        Self {
            message: issue.message.to_string(),
            hint,
            severity,
            range,
        }
    }
}

pub(crate) struct Compiled {
    pub pdf: Option<Vec<u8>>,
    pub diagnostics: Vec<Diagnostic>,
}

pub(crate) fn compile(request: &CompileRequest) -> Result<Compiled> {
    compile_pdf(request, None)
}

fn compile_pdf(request: &CompileRequest, id: Option<&str>) -> Result<Compiled> {
    let (pdf, diagnostics) = compile_with(request, id, |document| {
        let options = typst_pdf::PdfOptions {
            page_ranges: Some(PageRanges::new(vec![
                Some(NonZeroUsize::MIN)..=Some(NonZeroUsize::MIN),
            ])),
            tagged: false,
            ..Default::default()
        };
        typst_pdf::pdf(&document, &options)
    })?;
    Ok(Compiled { pdf, diagnostics })
}

pub(crate) struct Layout {
    pub document: Option<PagedDocument>,
    pub diagnostics: Vec<Diagnostic>,
}

pub(crate) fn compile_layout(request: &CompileRequest, id: Option<&str>) -> Result<Layout> {
    let (document, diagnostics) = compile_with(request, id, Ok)?;
    Ok(Layout {
        document,
        diagnostics,
    })
}

fn compile_with<T>(
    request: &CompileRequest,
    id: Option<&str>,
    render: impl FnOnce(PagedDocument) -> SourceResult<T>,
) -> Result<(Option<T>, Vec<Diagnostic>)> {
    let WrappedSource {
        text,
        prelude,
        source: body,
    } = request.wrap()?;
    let runtime = &*RUNTIME;
    let source = if let Some(id) = id {
        runtime
            .sources
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .update(id, text)
    } else {
        // Export can run while the preview worker is busy and leaves its sources warm.
        Source::new(FileId::new(None, VirtualPath::new("/preview.typ")), text)
    };
    // Eviction walks every memoized function. Amortize the sweep across edits
    // and keep enough generations for a box to stay warm between visits.
    let count = runtime.compiles.fetch_add(1, Ordering::Relaxed);
    if count % CACHE_SWEEP_INTERVAL == CACHE_SWEEP_INTERVAL - 1 {
        typst::comemo::evict(CACHE_GENERATIONS);
    }
    let world = BoxWorld {
        runtime,
        source: &source,
        now: OffsetDateTime::now_utc(),
    };
    let sections = [("source", body), ("prelude", prelude)];
    let result = typst::compile::<PagedDocument>(&world);
    let mut diagnostics: Vec<_> = result
        .warnings
        .iter()
        .map(|issue| Diagnostic::from_typst(issue, &source, &sections))
        .collect();
    let output = match result.output.and_then(render) {
        Ok(output) => Some(output),
        Err(issues) => {
            diagnostics.extend(
                issues
                    .iter()
                    .map(|issue| Diagnostic::from_typst(issue, &source, &sections)),
            );
            None
        }
    };
    Ok((output, diagnostics))
}

pub(crate) fn call(operation: &str, request: Value) -> Result<Value> {
    match operation {
        "compile" => {
            let input: PreviewRequest = serde_json::from_value(request)?;
            let compiled = compile_pdf(&input.request, input.id.as_deref())?;
            Ok(
                json!({ "pdf": compiled.pdf.map(|pdf| STANDARD.encode(pdf)), "diagnostics": compiled.diagnostics }),
            )
        }
        "virtualSource" => {
            let request: CompileRequest = serde_json::from_value(request)?;
            let wrapped = request.wrap()?;
            Ok(json!({
                "sourceStart": wrapped.text[..wrapped.source.start].encode_utf16().count(),
                "preludeStart": wrapped.text[..wrapped.prelude.start].encode_utf16().count(),
                "text": wrapped.text,
            }))
        }
        "format" => {
            #[derive(Deserialize)]
            struct FormatRequest {
                source: String,
            }
            let request: FormatRequest = serde_json::from_value(request)?;
            let formatter = Typstyle::new(Config {
                reorder_import_items: false,
                ..Config::default()
            });
            Ok(Value::String(
                formatter.format_text(request.source).render()?,
            ))
        }
        _ => unreachable!("Only compiler operations are dispatched here"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn request(source: &str, prelude: &str) -> CompileRequest {
        CompileRequest {
            source: source.into(),
            prelude: prelude.into(),
            width: 250.0,
            height: 80.0,
            top_inset: None,
            page_fill: Some("none".into()),
        }
    }

    #[test]
    fn compiles_a_pdf_with_bundled_fonts_and_shared_styles() {
        let output = compile(&request(
            "#local-answer, $frac(1, 2)$",
            "#let local-answer = 42",
        ))
        .unwrap();
        assert!(output.diagnostics.is_empty());
        let pdf = lopdf::Document::load_mem(&output.pdf.unwrap()).unwrap();
        let pages = pdf.get_pages();
        assert_eq!(pages.len(), 1);
        let page = pdf.get_dictionary(*pages.values().next().unwrap()).unwrap();
        let bounds = page.get(b"MediaBox").unwrap().as_array().unwrap();
        assert_eq!(bounds[2].as_float().unwrap(), 250.0);
        assert_eq!(bounds[3].as_float().unwrap(), 80.0);
    }

    #[test]
    fn compiler_diagnostics_map_to_utf16_in_the_visible_source() {
        let output = compile(&request("🙂 #unknown-symbol", "#let label = [🎉]")).unwrap();
        assert!(output.pdf.is_none());
        let range = output.diagnostics[0].range.as_ref().unwrap();
        assert_eq!(range.section, "source");
        assert_eq!((range.start, range.end), (4, 18));
        let output = compile(&request("Hello", "// 🙂\n#let answer = bogus")).unwrap();
        let range = output.diagnostics[0].range.as_ref().unwrap();
        assert_eq!(range.section, "prelude");
        assert_eq!((range.start, range.end), (20, 25));
    }

    #[test]
    fn interleaved_box_edits_preserve_unchanged_syntax_spans() {
        let mut sources = PreviewSources::default();
        let before = sources.update("first", "Kept paragraph.\n\nOriginal text.\n".into());
        let first_paragraph = before.root().children().next().unwrap();
        let original_span = first_paragraph.span();
        let other = sources.update("other", "#let sample = [Other box]\n#sample".into());
        assert_ne!(before.id(), other.id());

        let edited = sources.update("first", "Kept paragraph.\n\nNew text.\n".into());
        assert_eq!(edited.id(), before.id());
        assert_eq!(
            edited.root().children().next().unwrap().span(),
            original_span
        );
        assert_eq!(
            &edited.text()[edited.range(original_span).unwrap()],
            first_paragraph.text().as_str()
        );
        assert_eq!(edited.text(), "Kept paragraph.\n\nNew text.\n");
    }

    #[test]
    fn evicted_boxes_reuse_virtual_file_slots() {
        let mut sources = PreviewSources::default();
        let first = sources.update("first", "Original".into());
        for index in 1..RETAINED_PREVIEWS {
            sources.update(&index.to_string(), "Another box".into());
        }

        let replacement = sources.update("replacement", "Replacement".into());
        assert_eq!(replacement.id(), first.id());
        assert_eq!(sources.recent.len(), RETAINED_PREVIEWS);
        assert_eq!(replacement.text(), "Replacement");
    }
}
