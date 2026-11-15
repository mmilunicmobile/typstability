mod pdf;

use std::{
    collections::{HashMap, HashSet},
    time::{SystemTime, UNIX_EPOCH},
};

use anyhow::{Context, Result, bail, ensure};
use base64::{Engine, engine::general_purpose::STANDARD as BASE64};
use serde::{Deserialize, Serialize};
use serde_json::{Value, from_value, json, to_value};

const FILE_FORMAT: &str = "typstability";
const FILE_VERSION: u32 = 1;

#[derive(Deserialize, Serialize)]
struct ProjectFile {
    format: String,
    version: u32,
    document: EditorDocument,
}

impl ProjectFile {
    fn new(document: EditorDocument) -> Self {
        Self {
            format: FILE_FORMAT.to_string(),
            version: FILE_VERSION,
            document,
        }
    }

    fn validate(&mut self) -> Result<Option<lopdf::Document>> {
        ensure!(
            self.format == FILE_FORMAT,
            "This is not a Typstability project file."
        );
        ensure!(
            self.version == FILE_VERSION,
            "This project version is not supported."
        );
        self.document.name = normalized_name(&self.document.name);
        ensure!(
            !self.document.pages.is_empty(),
            "A project must have at least one page."
        );
        validate_default_inset(self.document.default_top_inset)?;

        let source = self
            .document
            .original_pdf
            .as_ref()
            .map(|encoded| {
                pdf::open(
                    &BASE64
                        .decode(encoded)
                        .context("Invalid embedded PDF data.")?,
                )
            })
            .transpose()?;
        let page_count = source.as_ref().map_or(0, |source| source.get_pages().len());
        let mut ids = HashSet::new();
        for page in &self.document.pages {
            validate_id(&page.id, &mut ids)?;
            ensure!(
                page.width > 0.0 && page.height > 0.0,
                "Invalid project page dimensions."
            );
            if let Some(index) = page.source_index {
                ensure!(index < page_count, "Invalid PDF page reference.");
            }
            for element in &page.elements {
                validate_id(element.id(), &mut ids)?;
                element.validate()?;
            }
        }
        Ok(source)
    }
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct EditorDocument {
    name: String,
    prelude: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    default_top_inset: Option<f64>,
    original_pdf: Option<String>,
    pages: Vec<Page>,
    #[serde(default)]
    updated_at: f64,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Page {
    id: String,
    source_index: Option<usize>,
    width: f64,
    height: f64,
    elements: Vec<Element>,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
enum Element {
    Typst {
        id: String,
        #[serde(flatten)]
        bounds: Bounds,
        source: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        top_inset: Option<f64>,
        #[serde(skip_serializing_if = "Option::is_none")]
        page_fill: Option<String>,
    },
    Image {
        id: String,
        #[serde(flatten)]
        bounds: Bounds,
        data_url: String,
        mime: ImageMime,
        #[serde(skip_serializing_if = "Option::is_none")]
        crop: Option<Bounds>,
    },
    Stroke {
        id: String,
        points: Vec<Point>,
        radius: f64,
        color: String,
    },
}

impl Element {
    fn id(&self) -> &str {
        match self {
            Self::Typst { id, .. } | Self::Image { id, .. } | Self::Stroke { id, .. } => id,
        }
    }

    fn validate(&self) -> Result<()> {
        match self {
            Self::Typst {
                bounds, top_inset, ..
            } => {
                bounds.validate()?;
                ensure!(
                    top_inset.is_none_or(|inset| inset >= 0.0),
                    "Invalid Typst top inset."
                );
            }
            Self::Image {
                bounds,
                data_url,
                mime,
                crop,
                ..
            } => {
                bounds.validate()?;
                mime.decode(data_url)?;
                if let Some(crop) = crop {
                    crop.validate()?;
                    let tolerance = 1e-9;
                    ensure!(
                        crop.x >= 0.0
                            && crop.y >= 0.0
                            && crop.x + crop.width <= 1.0 + tolerance
                            && crop.y + crop.height <= 1.0 + tolerance,
                        "Invalid image crop."
                    );
                }
            }
            Self::Stroke { color, radius, .. } => {
                ensure!(
                    color.len() == 7
                        && color.starts_with('#')
                        && color.as_bytes()[1..].iter().all(u8::is_ascii_hexdigit),
                    "Invalid stroke color."
                );
                ensure!(*radius > 0.0, "Invalid pen radius.");
            }
        }
        Ok(())
    }
}

#[derive(Clone, Copy, Deserialize, Serialize)]
struct Point {
    x: f64,
    y: f64,
}

#[derive(Clone, Copy, Deserialize, Serialize)]
struct Bounds {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
}

impl Bounds {
    fn validate(self) -> Result<()> {
        ensure!(
            self.width > 0.0 && self.height > 0.0,
            "Invalid object dimensions."
        );
        Ok(())
    }
}

#[derive(Clone, Copy, Deserialize, Serialize)]
enum ImageMime {
    #[serde(rename = "image/png")]
    Png,
    #[serde(rename = "image/jpeg")]
    Jpeg,
}

impl ImageMime {
    fn decode(self, data_url: &str) -> Result<Vec<u8>> {
        let prefix = match self {
            Self::Png => "data:image/png;base64,",
            Self::Jpeg => "data:image/jpeg;base64,",
        };
        let data = data_url
            .strip_prefix(prefix)
            .context("Invalid embedded image.")?;
        let bytes = BASE64.decode(data).context("Invalid embedded image.")?;
        ensure!(!bytes.is_empty(), "Invalid embedded image.");
        Ok(bytes)
    }
}

fn validate_id<'a>(id: &'a str, ids: &mut HashSet<&'a str>) -> Result<()> {
    ensure!(
        !id.is_empty() && ids.insert(id),
        "Project contains missing or duplicate IDs."
    );
    Ok(())
}

fn validate_default_inset(inset: Option<f64>) -> Result<()> {
    ensure!(
        inset.is_none_or(|inset| (0.0..=200.0).contains(&inset)),
        "Invalid default text box padding."
    );
    Ok(())
}

fn normalized_name(name: &str) -> String {
    match name.trim() {
        "" => "Untitled".to_owned(),
        name => name.to_owned(),
    }
}

fn now_millis() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as f64
}

#[derive(Deserialize)]
struct ProjectRequest {
    project: ProjectFile,
}

#[derive(Deserialize)]
struct ImportRequest {
    pdf: String,
    name: String,
}

#[derive(Deserialize)]
struct ExportRequest {
    project: ProjectFile,
    #[serde(default)]
    artwork: HashMap<String, String>,
}

pub(crate) fn call(operation: &str, request: Value) -> Result<Value> {
    match operation {
        "projectValidate" => {
            let ProjectRequest { mut project } =
                from_value(request).context("Invalid project structure.")?;
            project.validate()?;
            project.document.updated_at = now_millis();
            Ok(to_value(project)?)
        }
        "pdfImport" => {
            let ImportRequest { pdf, name } =
                from_value(request).context("Invalid PDF import request.")?;
            let mut name = name;
            if let Some((stem, extension)) = name.rsplit_once('.')
                && extension.eq_ignore_ascii_case("pdf")
            {
                name.truncate(stem.len());
            }
            let bytes = BASE64.decode(pdf).context("Invalid PDF file data.")?;
            Ok(to_value(pdf::import(bytes, normalized_name(&name))?)?)
        }
        "pdfExport" => {
            let ExportRequest {
                mut project,
                artwork,
            } = from_value(request).context("Invalid PDF export request.")?;
            let source = project.validate()?;
            let bytes = pdf::export(project.document, source, &artwork)?;
            Ok(json!(BASE64.encode(bytes)))
        }
        _ => bail!("Unknown operation: {operation}"),
    }
}

#[cfg(test)]
mod tests;
