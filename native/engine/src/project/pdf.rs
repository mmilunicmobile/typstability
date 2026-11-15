use std::{
    collections::{HashMap, HashSet},
    fmt::Write as _,
    io::Cursor,
};

use anyhow::{Context, Result, ensure};
use image::{DynamicImage, ImageBuffer, ImageFormat, RgbaImage};
use lopdf::{
    Dictionary, Document, Object, ObjectId, Stream, StringFormat, decode_text_string, dictionary,
    text_string,
};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::{
    BASE64, Bounds, EditorDocument, Element, Engine, FILE_VERSION, ImageMime, Page, Point,
    ProjectFile, now_millis, validate_default_inset, validate_id,
};
use crate::compiler::{CompileRequest, compile};

const APP_KEY: &[u8] = b"Typstability";
const ANNOTATION_PREFIX: &str = "Typstability:";
const MANIFEST_LIMIT: usize = 256 * 1024 * 1024;
const ARTWORK_LIMIT: usize = 64 * 1024 * 1024;
const LEGACY_PNG_LIMIT: usize = 128 * 1024 * 1024;

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Manifest {
    version: u32,
    prelude: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    default_top_inset: Option<f64>,
    pages: Vec<Vec<Element>>,
}

pub(super) fn open(bytes: &[u8]) -> Result<Document> {
    let pdf = Document::load_mem(bytes).context("The PDF could not be opened.")?;
    ensure!(!pdf.is_encrypted(), "Unlock this PDF before importing it.");
    ensure!(
        pdf.page_iter().next().is_some(),
        "The PDF has no readable pages."
    );
    Ok(pdf)
}

pub(super) fn import(bytes: Vec<u8>, name: String) -> Result<ProjectFile> {
    let mut pdf = open(&bytes)?;
    let manifest = read_manifest(&pdf).ok();
    let known_ids: HashSet<&str> = manifest
        .as_ref()
        .into_iter()
        .flat_map(|manifest| manifest.pages.iter().flatten().map(Element::id))
        .collect();
    let mut pages = Vec::new();

    for (index, page_id) in pdf.page_iter().collect::<Vec<_>>().into_iter().enumerate() {
        let layout = PageLayout::read(&pdf, page_id)?;
        let mut elements = Vec::new();
        if let Some(manifest) = &manifest {
            let annotations = annotation_entries(&pdf, page_id)?;
            let present: HashSet<String> = annotations
                .iter()
                .filter_map(|entry| annotation_id(&pdf, entry))
                .collect();
            if let Some(saved) = manifest.pages.get(index) {
                elements.extend(
                    saved
                        .iter()
                        .filter(|element| present.contains(element.id()))
                        .cloned(),
                );
            }
            let retained: Vec<_> = annotations
                .iter()
                .filter(|entry| {
                    annotation_id(&pdf, entry).is_none_or(|id| !known_ids.contains(id.as_str()))
                })
                .cloned()
                .collect();
            if retained.len() != annotations.len() {
                pdf.get_dictionary_mut(page_id)?.set("Annots", retained);
            }
        }
        let (width, height) = layout.size();
        pages.push(Page {
            id: Uuid::new_v4().to_string(),
            source_index: Some(index),
            width,
            height,
            elements,
        });
    }

    let (prelude, default_top_inset, source) = match manifest {
        Some(manifest) => {
            let mut piece_info = pdf
                .catalog()?
                .get_deref(b"PieceInfo", &pdf)?
                .as_dict()?
                .clone();
            piece_info.remove(APP_KEY);
            if piece_info.is_empty() {
                pdf.catalog_mut()?.remove(b"PieceInfo");
            } else {
                pdf.catalog_mut()?.set("PieceInfo", piece_info);
            }
            pdf.prune_objects();
            let mut data = Vec::new();
            pdf.save_to(&mut data)
                .context("Could not remove the editable layers from the source PDF.")?;
            (manifest.prelude, manifest.default_top_inset, data)
        }
        None => (String::new(), None, bytes),
    };

    Ok(ProjectFile::new(EditorDocument {
        name,
        prelude,
        default_top_inset,
        original_pdf: Some(BASE64.encode(source)),
        pages,
        updated_at: now_millis(),
    }))
}

fn read_manifest(pdf: &Document) -> Result<Manifest> {
    let piece_info = pdf.catalog()?.get_deref(b"PieceInfo", pdf)?.as_dict()?;
    let application = piece_info.get_deref(APP_KEY, pdf)?.as_dict()?;
    let private = application.get_deref(b"Private", pdf)?.as_dict()?;
    let stream = private.get_deref(b"Manifest", pdf)?.as_stream()?;
    let data = if stream.dict.has(b"Filter") {
        stream.decompressed_content_with_limit(MANIFEST_LIMIT)?
    } else {
        ensure!(
            stream.content.len() <= MANIFEST_LIMIT,
            "The PDF's editable project data is too large."
        );
        stream.content.clone()
    };
    let manifest: Manifest = serde_json::from_slice(&data)?;
    ensure!(
        manifest.version == FILE_VERSION,
        "Unsupported editable PDF version."
    );
    validate_default_inset(manifest.default_top_inset)?;
    let mut ids = HashSet::new();
    for element in manifest.pages.iter().flatten() {
        validate_id(element.id(), &mut ids)?;
        element.validate()?;
    }
    Ok(manifest)
}

fn annotation_entries(pdf: &Document, page_id: ObjectId) -> Result<Vec<Object>> {
    let page = pdf.get_dictionary(page_id)?;
    let Some(annotations) = page.get_deref(b"Annots", pdf).ok() else {
        return Ok(Vec::new());
    };
    if let Ok(entries) = annotations.as_array() {
        return Ok(entries.clone());
    }
    Ok(Vec::new())
}

fn annotation_id(pdf: &Document, object: &Object) -> Option<String> {
    let annotation = pdf.dereference(object).ok()?.1.as_dict().ok()?;
    let encoded = annotation.get_deref(b"NM", pdf).ok()?;
    let name = decode_text_string(encoded).ok()?;
    name.strip_prefix(ANNOTATION_PREFIX).map(str::to_owned)
}

pub(super) fn export(
    document: EditorDocument,
    source: Option<Document>,
    artwork: &HashMap<String, String>,
) -> Result<Vec<u8>> {
    let mut pdf = source.unwrap_or_else(|| Document::with_version("1.7"));
    let source_ids: Vec<_> = pdf.page_iter().collect();
    let pages_root = if let Ok(catalog) = pdf.catalog() {
        catalog.get(b"Pages")?.as_reference()?
    } else {
        let root = pdf.new_object_id();
        let catalog_id = pdf.add_object(dictionary! { "Type" => "Catalog", "Pages" => root });
        pdf.trailer.set("Root", catalog_id);
        root
    };
    let layouts_and_pages = source_ids
        .iter()
        .map(|&id| {
            let layout = PageLayout::read(&pdf, id)?;
            let mut dictionary = pdf.get_dictionary(id)?.clone();
            for key in [b"Resources".as_slice(), b"MediaBox", b"CropBox", b"Rotate"] {
                if let Some(value) = inherited(&pdf, id, key)? {
                    dictionary.set(key, value.clone());
                }
            }
            Ok((layout, dictionary))
        })
        .collect::<Result<Vec<_>>>()?;

    let mut seen = HashSet::new();
    let mut page_refs = Vec::with_capacity(document.pages.len());
    let mut manifest_pages = Vec::with_capacity(document.pages.len());
    for (page_number, model) in document.pages.into_iter().enumerate() {
        let page = match model.source_index {
            Some(index) => {
                let source_id = source_ids[index];
                let (layout, original) = &layouts_and_pages[index];
                let id = if seen.insert(source_id) {
                    source_id
                } else {
                    pdf.new_object_id()
                };
                let mut dictionary = original.clone();
                if id != source_id {
                    let entries = dictionary
                        .get_deref(b"Annots", &pdf)
                        .and_then(Object::as_array)
                        .cloned()
                        .unwrap_or_default();
                    let entries = copy_annotations(&mut pdf, entries, id);
                    dictionary.set("Annots", entries);
                }
                (id, *layout, dictionary)
            }
            None => {
                let layout = PageLayout::blank(model.width, model.height);
                let dictionary = dictionary! {
                    "Type" => "Page",
                    "MediaBox" => rectangle(0.0, 0.0, model.width, model.height),
                    "Resources" => Dictionary::new(),
                };
                (pdf.new_object_id(), layout, dictionary)
            }
        };
        let (id, layout, mut dictionary) = page;
        let mut annotations = dictionary
            .get_deref(b"Annots", &pdf)
            .and_then(Object::as_array)
            .cloned()
            .unwrap_or_default();
        for element in &model.elements {
            if let Some(annotation) =
                make_annotation(&mut pdf, layout, id, &document.prelude, element, artwork)
                    .with_context(|| {
                        format!(
                            "Could not export object {} on page {}.",
                            element.id(),
                            page_number + 1
                        )
                    })?
            {
                annotations.push(annotation);
            }
        }
        if !annotations.is_empty() {
            dictionary.set("Annots", annotations);
        }
        dictionary.set("Parent", pages_root);
        pdf.objects.insert(id, dictionary.into());
        page_refs.push(id.into());
        manifest_pages.push(model.elements);
    }

    pdf.objects.insert(
        pages_root,
        dictionary! {
            "Type" => "Pages",
            "Count" => page_refs.len() as i64,
            "Kids" => Object::Array(page_refs),
        }
        .into(),
    );
    set_manifest(
        &mut pdf,
        Manifest {
            version: FILE_VERSION,
            prelude: document.prelude,
            default_top_inset: document.default_top_inset,
            pages: manifest_pages,
        },
    )?;
    set_info(&mut pdf, &document.name);
    pdf.prune_objects();
    let mut output = Vec::new();
    pdf.save_to(&mut output)
        .context("The PDF could not be saved.")?;
    Ok(output)
}

fn copy_annotations(pdf: &mut Document, entries: Vec<Object>, page: ObjectId) -> Vec<Object> {
    entries
        .into_iter()
        .filter_map(|entry| {
            let mut annotation = pdf.dereference(&entry).ok()?.1.as_dict().ok()?.clone();
            annotation.set("P", page);
            Some(pdf.add_object(annotation).into())
        })
        .collect()
}

fn set_info(pdf: &mut Document, name: &str) {
    let mut info = pdf
        .trailer
        .get_deref(b"Info", pdf)
        .and_then(Object::as_dict)
        .cloned()
        .unwrap_or_default();
    info.set("Title", text_string(name));
    info.set("Creator", text_string("Typstability"));
    info.set("Producer", text_string("Typstability"));
    let reference = pdf.add_object(info);
    pdf.trailer.set("Info", reference);
}

fn set_manifest(pdf: &mut Document, manifest: Manifest) -> Result<()> {
    let payload = serde_json::to_vec(&manifest)?;
    ensure!(
        payload.len() <= MANIFEST_LIMIT,
        "The editable layers exceed the PDF project data size limit. Save an editable project instead."
    );
    let stream = stream(pdf, Dictionary::new(), payload)?;
    let mut piece_info = pdf
        .catalog()?
        .get_deref(b"PieceInfo", pdf)
        .and_then(Object::as_dict)
        .cloned()
        .unwrap_or_default();
    let time = time::OffsetDateTime::now_utc();
    let date = format!(
        "D:{:04}{:02}{:02}{:02}{:02}{:02}Z",
        time.year(),
        u8::from(time.month()),
        time.day(),
        time.hour(),
        time.minute(),
        time.second()
    );
    piece_info.set(
        APP_KEY,
        dictionary! {
            "LastModified" => Object::string_literal(date),
            "Private" => dictionary! { "Manifest" => stream },
        },
    );
    pdf.catalog_mut()?.set("PieceInfo", piece_info);
    Ok(())
}

fn make_annotation(
    pdf: &mut Document,
    page: PageLayout,
    page_id: ObjectId,
    prelude: &str,
    element: &Element,
    artwork: &HashMap<String, String>,
) -> Result<Option<Object>> {
    let (bounds, visual) = match element {
        Element::Typst {
            id,
            bounds,
            source,
            top_inset,
            page_fill,
        } => {
            let bytes = if let Some(base64) = artwork.get(id) {
                BASE64
                    .decode(base64)
                    .context("Invalid compiled Typst data.")?
            } else {
                let result = compile(&CompileRequest {
                    source: source.clone(),
                    prelude: prelude.to_owned(),
                    width: bounds.width,
                    height: bounds.height,
                    top_inset: *top_inset,
                    page_fill: page_fill.clone(),
                })?;
                result.pdf.ok_or_else(|| {
                    anyhow::anyhow!(
                        "{}",
                        result
                            .diagnostics
                            .first()
                            .map_or("Typst compilation failed.", |item| item.message.as_str())
                    )
                })?
            };
            let asset = embed_pdf(pdf, &bytes)?;
            let form = form(
                pdf,
                bounds.width,
                bounds.height,
                asset.resources(),
                format!(
                    "q {} 0 0 {} 0 0 cm /Artwork Do Q",
                    bounds.width / asset.width,
                    bounds.height / asset.height
                ),
            )?;
            (*bounds, form)
        }
        Element::Image {
            bounds,
            data_url,
            mime,
            crop,
            ..
        } => {
            let image = embed_image(pdf, &mime.decode(data_url)?, *mime)?;
            let crop = crop.unwrap_or(Bounds {
                x: 0.0,
                y: 0.0,
                width: 1.0,
                height: 1.0,
            });
            let width = bounds.width / crop.width;
            let height = bounds.height / crop.height;
            let left = -crop.x * width;
            let bottom = bounds.height - height + crop.y * height;
            let form = form(
                pdf,
                bounds.width,
                bounds.height,
                resources(image),
                format!(
                    "q 0 0 {} {} re W n {width} 0 0 {height} {left} {bottom} cm /Artwork Do Q",
                    bounds.width, bounds.height
                ),
            )?;
            (*bounds, form)
        }
        Element::Stroke {
            points,
            radius,
            color,
            ..
        } => {
            if points.is_empty() {
                return Ok(None);
            }
            stroke_form(pdf, points, *radius, color)?
        }
    };
    let (rect, width, height, matrix) = page.appearance(bounds);
    let visual = if page.rotation == 0 && page.unit == 1.0 {
        visual
    } else {
        form(
            pdf,
            width,
            height,
            resources(visual),
            format!(
                "q {} {} {} {} {} {} cm /Artwork Do Q",
                matrix[0], matrix[1], matrix[2], matrix[3], matrix[4], matrix[5]
            ),
        )?
    };
    let name = format!("{ANNOTATION_PREFIX}{}", element.id());
    // The web reader expects a hexadecimal PDF text string with a UTF-16BE BOM.
    let mut encoded = vec![0xfe, 0xff];
    encoded.extend(name.encode_utf16().flat_map(u16::to_be_bytes));
    let annotation = pdf.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Stamp", "P" => page_id, "Rect" => rect,
        "F" => 4, "NM" => Object::String(encoded, StringFormat::Hexadecimal),
        "AP" => dictionary! { "N" => visual },
    });
    Ok(Some(annotation.into()))
}

fn stroke_form(
    pdf: &mut Document,
    points: &[Point],
    radius: f64,
    color: &str,
) -> Result<(Bounds, ObjectId)> {
    let first = points[0];
    let (min_x, min_y, max_x, max_y) =
        points
            .iter()
            .fold((first.x, first.y, first.x, first.y), |limits, point| {
                (
                    limits.0.min(point.x),
                    limits.1.min(point.y),
                    limits.2.max(point.x),
                    limits.3.max(point.y),
                )
            });
    let bounds = Bounds {
        x: min_x - radius,
        y: min_y - radius,
        width: (max_x - min_x + radius * 2.0).max(1.0),
        height: (max_y - min_y + radius * 2.0).max(1.0),
    };
    let rgb = [1, 3, 5].map(|offset| {
        u8::from_str_radix(&color[offset..offset + 2], 16).unwrap_or(0) as f64 / 255.0
    });
    let point = |point: Point| (point.x - bounds.x, bounds.height - point.y + bounds.y);
    let (x, y) = point(first);
    let mut commands = format!(
        "q {} {} {} RG {} w 1 J 1 j {x} {y} m",
        rgb[0],
        rgb[1],
        rgb[2],
        radius * 2.0
    );
    if points.len() == 1 {
        write!(commands, " {x} {y} l")?;
    }
    for next in points.iter().skip(1).copied() {
        let (x, y) = point(next);
        write!(commands, " {x} {y} l")?;
    }
    commands.push_str(" S Q");
    let id = form(
        pdf,
        bounds.width,
        bounds.height,
        Dictionary::new(),
        commands,
    )?;
    Ok((bounds, id))
}

fn embed_image(pdf: &mut Document, data: &[u8], mime: ImageMime) -> Result<ObjectId> {
    let format = match mime {
        ImageMime::Png => ImageFormat::Png,
        ImageMime::Jpeg => ImageFormat::Jpeg,
    };
    let image = match image::load_from_memory_with_format(data, format) {
        Ok(image) => image.into_rgba8(),
        Err(error) if format == ImageFormat::Png => legacy_png(data)
            .or(Err(error))
            .context("The embedded image could not be decoded.")?,
        Err(error) => return Err(error).context("The embedded image could not be decoded."),
    };
    let (width, height) = image.dimensions();
    let mut rgb = Vec::with_capacity(image.len() / 4 * 3);
    let mut alpha = Vec::with_capacity(image.len() / 4);
    for pixel in image.pixels() {
        rgb.extend_from_slice(&pixel.0[..3]);
        alpha.push(pixel[3]);
    }
    let mut dict = dictionary! {
        "Type" => "XObject", "Subtype" => "Image", "Width" => width, "Height" => height,
        "ColorSpace" => "DeviceRGB", "BitsPerComponent" => 8,
    };
    if alpha.iter().any(|&alpha| alpha != 255) {
        let mask = stream(
            pdf,
            dictionary! {
                "Type" => "XObject", "Subtype" => "Image", "Width" => width, "Height" => height,
                "ColorSpace" => "DeviceGray", "BitsPerComponent" => 8,
            },
            alpha,
        )?;
        dict.set("SMask", mask);
    }
    stream(pdf, dict, rgb)
}

fn legacy_png(data: &[u8]) -> Result<RgbaImage> {
    // The browser's PDF library accepts PNG pixel data with incorrect checksums.
    // Retry those images with the same permission while still bounding decoded pixels.
    let mut decoder = png::Decoder::new(Cursor::new(data));
    decoder.ignore_checksums(true);
    decoder.set_limits(png::Limits {
        bytes: LEGACY_PNG_LIMIT,
    });
    decoder.set_transformations(png::Transformations::normalize_to_color8());
    let mut reader = decoder.read_info()?;
    let size = reader
        .output_buffer_size()
        .filter(|size| *size <= LEGACY_PNG_LIMIT)
        .context("The embedded image is too large.")?;
    let mut pixels = vec![0; size];
    let frame = reader.next_frame(&mut pixels)?;
    pixels.truncate(frame.buffer_size());
    let (w, h) = (frame.width, frame.height);
    let image = match frame.color_type {
        png::ColorType::Grayscale => {
            ImageBuffer::from_raw(w, h, pixels).map(DynamicImage::ImageLuma8)
        }
        png::ColorType::GrayscaleAlpha => {
            ImageBuffer::from_raw(w, h, pixels).map(DynamicImage::ImageLumaA8)
        }
        png::ColorType::Rgb => ImageBuffer::from_raw(w, h, pixels).map(DynamicImage::ImageRgb8),
        png::ColorType::Rgba => ImageBuffer::from_raw(w, h, pixels).map(DynamicImage::ImageRgba8),
        png::ColorType::Indexed => None,
    };
    Ok(image
        .context("The embedded PNG has invalid pixels.")?
        .into_rgba8())
}

struct PdfAsset {
    id: ObjectId,
    width: f64,
    height: f64,
}

impl PdfAsset {
    fn resources(&self) -> Dictionary {
        resources(self.id)
    }
}

fn embed_pdf(output: &mut Document, data: &[u8]) -> Result<PdfAsset> {
    let mut source = open(data)?;
    let page_id = source
        .page_iter()
        .next()
        .context("The compiled Typst PDF has no pages.")?;
    let layout = PageLayout::read(&source, page_id)?;
    let (width, height) = layout.size();
    let contents = source.get_page_content_with_limit(page_id, ARTWORK_LIMIT)?;
    let prior_root = source.trailer.get(b"Root")?.as_reference()?;
    let page_resources = inherited(&source, page_id, b"Resources")?
        .cloned()
        .unwrap_or_else(|| Dictionary::new().into());
    let group = source.get_dictionary(page_id)?.get(b"Group").ok().cloned();

    // Restrict the copied object graph to page artwork, then avoid ID collisions in the destination.
    source.trailer = dictionary! { "Resources" => page_resources };
    if let Some(group) = group {
        source.trailer.set("Group", group);
    }
    source.prune_objects();
    source.objects.remove(&prior_root);
    source.renumber_objects_with(
        output
            .max_id
            .checked_add(1)
            .context("The PDF contains too many objects.")?,
    );
    let mut dictionary = form_dictionary(width, height);
    dictionary.set("Resources", source.trailer.get(b"Resources")?.clone());
    if let Ok(group) = source.trailer.get(b"Group") {
        dictionary.set("Group", group.clone());
    }
    output.max_id = output.max_id.max(source.max_id);
    output.objects.extend(source.objects);

    let [left, bottom, right, top] = layout.crop;
    let unit = layout.unit;
    let matrix = match layout.rotation {
        90 => [0.0, -unit, unit, 0.0, -bottom * unit, right * unit],
        180 => [-unit, 0.0, 0.0, -unit, right * unit, top * unit],
        270 => [0.0, unit, -unit, 0.0, top * unit, -left * unit],
        _ => [unit, 0.0, 0.0, unit, -left * unit, -bottom * unit],
    };
    let mut wrapped = format!(
        "q {} {} {} {} {} {} cm\n",
        matrix[0], matrix[1], matrix[2], matrix[3], matrix[4], matrix[5]
    )
    .into_bytes();
    wrapped.extend(contents);
    wrapped.extend_from_slice(b"\nQ");
    let id = stream(output, dictionary, wrapped)?;
    Ok(PdfAsset { id, width, height })
}

fn resources(id: ObjectId) -> Dictionary {
    dictionary! { "XObject" => dictionary! { "Artwork" => id } }
}

fn stream(pdf: &mut Document, dictionary: Dictionary, contents: Vec<u8>) -> Result<ObjectId> {
    let mut stream = Stream::new(dictionary, contents);
    stream.compress()?;
    Ok(pdf.add_object(stream))
}

fn form_dictionary(width: f64, height: f64) -> Dictionary {
    dictionary! {
        "Type" => "XObject", "Subtype" => "Form", "FormType" => 1,
        "BBox" => rectangle(0.0, 0.0, width, height),
    }
}

fn form(
    pdf: &mut Document,
    width: f64,
    height: f64,
    resources: Dictionary,
    contents: String,
) -> Result<ObjectId> {
    let mut dictionary = form_dictionary(width, height);
    dictionary.set("Resources", resources);
    stream(pdf, dictionary, contents.into_bytes())
}

fn rectangle(left: f64, bottom: f64, right: f64, top: f64) -> Object {
    Object::Array(
        [left, bottom, right, top]
            .into_iter()
            .map(|value| Object::Real(value as f32))
            .collect(),
    )
}

#[derive(Clone, Copy)]
struct PageLayout {
    crop: [f64; 4],
    rotation: i64,
    unit: f64,
}

impl PageLayout {
    fn blank(width: f64, height: f64) -> Self {
        Self {
            crop: [0.0, 0.0, width, height],
            rotation: 0,
            unit: 1.0,
        }
    }

    fn read(pdf: &Document, page_id: ObjectId) -> Result<Self> {
        let media_bounds = inherited(pdf, page_id, b"MediaBox")?
            .and_then(box_coordinates)
            .unwrap_or([0.0, 0.0, 612.0, 792.0]);
        let crop = inherited(pdf, page_id, b"CropBox")?
            .and_then(box_coordinates)
            .unwrap_or(media_bounds);
        let crop = [
            media_bounds[0].max(crop[0]),
            media_bounds[1].max(crop[1]),
            media_bounds[2].min(crop[2]),
            media_bounds[3].min(crop[3]),
        ];
        let crop = if crop[0] < crop[2] && crop[1] < crop[3] {
            crop
        } else {
            media_bounds
        };
        let rotation = inherited(pdf, page_id, b"Rotate")?
            .and_then(|value| value.as_i64().ok())
            .unwrap_or(0);
        let rotation = if rotation % 90 == 0 {
            rotation.rem_euclid(360)
        } else {
            0
        };
        let unit = pdf
            .get_dictionary(page_id)?
            .get_deref(b"UserUnit", pdf)
            .ok()
            .and_then(as_number)
            .filter(|unit| *unit > 0.0)
            .unwrap_or(1.0);
        Ok(Self {
            crop,
            rotation,
            unit,
        })
    }

    fn size(self) -> (f64, f64) {
        let width = (self.crop[2] - self.crop[0]) * self.unit;
        let height = (self.crop[3] - self.crop[1]) * self.unit;
        if self.rotation % 180 == 0 {
            (width, height)
        } else {
            (height, width)
        }
    }

    fn point(self, x: f64, y: f64) -> (f64, f64) {
        let [left, bottom, right, top] = self.crop;
        let (x, y) = (x / self.unit, y / self.unit);
        match self.rotation {
            90 => (left + y, bottom + x),
            180 => (right - x, bottom + y),
            270 => (right - y, top - x),
            _ => (left + x, top - y),
        }
    }

    fn appearance(self, bounds: Bounds) -> (Object, f64, f64, [f64; 6]) {
        let (x1, y1) = self.point(bounds.x, bounds.y);
        let (x2, y2) = self.point(bounds.x + bounds.width, bounds.y + bounds.height);
        let rect = rectangle(x1.min(x2), y1.min(y2), x1.max(x2), y1.max(y2));
        let (width, height) = ((x1 - x2).abs(), (y1 - y2).abs());
        let u = self.unit.recip();
        let matrix = match self.rotation {
            90 => [0.0, u, -u, 0.0, width, 0.0],
            180 => [-u, 0.0, 0.0, -u, width, height],
            270 => [0.0, -u, u, 0.0, 0.0, height],
            _ => [u, 0.0, 0.0, u, 0.0, 0.0],
        };
        (rect, width, height, matrix)
    }
}

fn as_number(object: &Object) -> Option<f64> {
    let value = match object {
        Object::Integer(value) => *value as f64,
        Object::Real(value) => f64::from(*value),
        _ => return None,
    };
    value.is_finite().then_some(value)
}

fn box_coordinates(object: &Object) -> Option<[f64; 4]> {
    let [first, second, third, fourth] = object.as_array().ok()?.as_slice() else {
        return None;
    };
    let (x1, y1, x2, y2) = (
        as_number(first)?,
        as_number(second)?,
        as_number(third)?,
        as_number(fourth)?,
    );
    (x1 != x2 && y1 != y2).then_some([x1.min(x2), y1.min(y2), x1.max(x2), y1.max(y2)])
}

fn inherited<'a>(
    pdf: &'a Document,
    mut page_id: ObjectId,
    key: &[u8],
) -> Result<Option<&'a Object>> {
    let mut seen = HashSet::new();
    loop {
        ensure!(seen.insert(page_id), "The PDF page tree contains a cycle.");
        let entry = pdf.get_dictionary(page_id)?;
        if let Ok(value) = entry.get_deref(key, pdf) {
            return Ok(Some(value));
        }
        match entry.get(b"Parent").and_then(Object::as_reference) {
            Ok(id) => page_id = id,
            Err(_) => return Ok(None),
        }
    }
}
