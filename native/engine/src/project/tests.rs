use std::io::Cursor;

use image::{DynamicImage, ImageFormat, Rgba, RgbaImage};
use lopdf::{Dictionary, Document, Object, Stream, dictionary};
use serde_json::Value;

use super::*;

fn writable_source() -> Document {
    let mut document = Document::with_version("1.7");
    let pages_root = document.new_object_id();
    let catalog = document.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages_root });
    document.trailer.set("Root", catalog);
    let original_annot = document.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Text", "NM" => Object::string_literal("OtherApp:note"),
        "Rect" => vec![10.into(), 10.into(), 20.into(), 20.into()],
    });
    let content = document.add_object(Stream::new(Dictionary::new(), b"20 25 30 40 re f".to_vec()));
    let rotated = document.add_object(dictionary! {
        "Type" => "Page", "Parent" => pages_root,
        "CropBox" => vec![30.into(), 40.into(), 130.into(), 240.into()],
        "Rotate" => 90, "UserUnit" => 2, "Contents" => content,
        "Annots" => vec![Object::Reference(original_annot)],
    });
    let second = document.add_object(dictionary! { "Type" => "Page", "Parent" => pages_root });
    document.objects.insert(pages_root, dictionary! {
        "Type" => "Pages", "Count" => 2, "Kids" => vec![Object::Reference(rotated), Object::Reference(second)],
        "MediaBox" => vec![0.into(), 0.into(), 300.into(), 500.into()],
        "Resources" => Dictionary::new(),
    }.into());
    document
}

fn import(document: &mut Document) -> Result<Value> {
    let mut bytes = Vec::new();
    document.save_to(&mut bytes)?;
    call(
        "pdfImport",
        json!({ "pdf": BASE64.encode(bytes), "name": "Fixture.PDF" }),
    )
}

fn export(project: &Value) -> Result<Document> {
    let encoded = call("pdfExport", json!({ "project": project }))?;
    Ok(Document::load_mem(
        &BASE64.decode(encoded.as_str().unwrap())?,
    )?)
}

#[test]
fn blank_assets_roundtrip_preserves_native_artwork_and_web_fields() -> Result<()> {
    let image = DynamicImage::ImageRgba8(RgbaImage::from_pixel(4, 4, Rgba([204, 50, 83, 180])));
    let mut png = Cursor::new(vec![]);
    image.write_to(&mut png, ImageFormat::Png)?;
    let data_url = format!("data:image/png;base64,{}", BASE64.encode(png.into_inner()));
    let elements = json!([
        { "id": "equation-🖋", "kind": "typst", "x": 10, "y": 15, "width": 180, "height": 60,
            "source": "$ sum_(n=1)^5 n = 15 $", "topInset": 8, "pageFill": "none", "previewSvg": "<svg/>" },
        { "id": "photo", "kind": "image", "x": 30, "y": 80, "width": 90, "height": 60,
            "dataUrl": data_url, "mime": "image/png", "crop": { "x": 0.1, "y": 0.2, "width": 0.5, "height": 0.4 } },
        { "id": "curve", "kind": "stroke", "points": [{ "x": 30, "y": 40 }, { "x": 50, "y": 70 }], "radius": 2, "color": "#113355" },
    ]);
    let project = json!({ "format": "typstability", "version": 1, "document": {
        "name": " Example ", "prelude": "#set text(size: 18pt)", "defaultTopInset": 6,
        "originalPdf": null, "updatedAt": 0,
        "pages": [{ "id": "blank", "sourceIndex": null, "width": 612, "height": 792, "elements": elements }],
    }});
    let validated = call("projectValidate", json!({ "project": project }))?;
    assert_eq!(validated["document"]["name"], "Example");
    let expected_elements = &validated["document"]["pages"][0]["elements"];
    assert!(expected_elements[0].get("previewSvg").is_none());

    let mut exported = export(&validated)?;
    let page = exported.page_iter().next().unwrap();
    let annotations = exported.get_dictionary(page)?.get(b"Annots")?.as_array()?;
    assert_eq!(annotations.len(), 3);
    for annotation in annotations {
        let annotation = exported.dereference(annotation)?.1.as_dict()?;
        assert_eq!(annotation.get(b"F")?.as_i64()?, 4);
        let appearance = annotation
            .get(b"AP")?
            .as_dict()?
            .get_deref(b"N", &exported)?
            .as_stream()?;
        assert_eq!(appearance.dict.get(b"Subtype")?.as_name()?, b"Form");
        assert!(!appearance.content.is_empty());
    }

    let imported = import(&mut exported)?;
    let document = &imported["document"];
    assert_eq!(document["prelude"], "#set text(size: 18pt)");
    assert_eq!(document["defaultTopInset"], 6.0);
    assert_eq!(&document["pages"][0]["elements"], expected_elements);
    let clean_source =
        Document::load_mem(&BASE64.decode(document["originalPdf"].as_str().unwrap())?)?;
    let clean_page = clean_source.page_iter().next().unwrap();
    assert!(clean_source.catalog()?.get(b"PieceInfo").is_err());
    assert!(
        clean_source
            .get_dictionary(clean_page)?
            .get_deref(b"Annots", &clean_source)?
            .as_array()?
            .is_empty()
    );
    Ok(())
}

#[test]
fn duplicate_and_reordered_pdf_pages_retain_crop_rotation_and_original_annotations() -> Result<()> {
    let imported = import(&mut writable_source())?;
    let pages = &imported["document"]["pages"];
    assert_eq!(pages[0]["width"], 400.0);
    assert_eq!(pages[0]["height"], 200.0);
    assert_eq!(pages[1]["width"], 300.0);
    let make_stroke = |id| json!({ "id": id, "kind": "stroke", "points": [{ "x": 20, "y": 30 }], "radius": 2, "color": "#334455" });
    let mut rotated = pages[0].clone();
    rotated["elements"] = json!([make_stroke("ink-1")]);
    let mut repeated = rotated.clone();
    repeated["id"] = json!("repeated");
    repeated["elements"] = json!([make_stroke("ink-2")]);
    let mut project = imported.clone();
    project["document"]["pages"] = json!([pages[1], rotated, repeated]);

    let mut document = export(&project)?;
    let output_ids = document.page_iter().collect::<Vec<_>>();
    assert_eq!(output_ids.len(), 3);
    assert_ne!(output_ids[1], output_ids[2]);
    assert_ne!(output_ids[0], output_ids[1]);
    for page in &output_ids[1..] {
        let dictionary = document.get_dictionary(*page)?;
        let annotations = dictionary.get_deref(b"Annots", &document)?.as_array()?;
        assert_eq!(annotations.len(), 2);
        let original = document.dereference(&annotations[0])?.1.as_dict()?;
        let added = document.dereference(&annotations[1])?.1.as_dict()?;
        assert_eq!(original.get(b"NM")?.as_str()?, b"OtherApp:note");
        assert_eq!(
            added.get(b"Rect")?.as_array()?,
            &[44.0.into(), 49.0.into(), 46.0.into(), 51.0.into()]
        );
        assert!(
            document
                .get_page_content_with_limit(*page, 100)?
                .starts_with(b"20 25")
        );
    }

    let reimported = import(&mut document)?;
    let new_pages = &reimported["document"]["pages"];
    assert_eq!(new_pages[0]["width"], 300.0);
    assert_eq!(new_pages[1]["width"], 400.0);
    assert_eq!(new_pages[2]["width"], 400.0);
    assert_eq!(new_pages[1]["elements"][0]["id"], "ink-1");
    assert_eq!(new_pages[2]["elements"][0]["id"], "ink-2");
    let clean = Document::load_mem(
        &BASE64.decode(reimported["document"]["originalPdf"].as_str().unwrap())?,
    )?;
    for id in clean.page_iter().skip(1) {
        assert_eq!(
            clean
                .get_dictionary(id)?
                .get_deref(b"Annots", &clean)?
                .as_array()?
                .len(),
            1
        );
    }

    project["document"]["pages"][0]["sourceIndex"] = json!(50);
    assert!(
        call("projectValidate", json!({ "project": project }))
            .unwrap_err()
            .to_string()
            .contains("Invalid PDF page reference")
    );
    Ok(())
}

#[test]
fn web_png_with_invalid_checksums_retains_its_pixels() -> Result<()> {
    let image = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL/nwAAAABJRU5ErkJggg==";
    let pdf = export(
        &json!({ "format": "typstability", "version": 1, "document": {
            "name": "Legacy image", "prelude": "", "originalPdf": null,
            "pages": [{ "id": "page", "sourceIndex": null, "width": 120, "height": 100,
                "elements": [{ "id": "image", "kind": "image", "x": 10, "y": 10, "width": 50,
                               "height": 50, "mime": "image/png", "dataUrl": image }] }],
        }}),
    )?;
    let artwork = pdf
        .objects
        .values()
        .filter_map(|object| object.as_stream().ok())
        .find(|stream| {
            stream.dict.get(b"Subtype").and_then(Object::as_name).ok() == Some(b"Image".as_slice())
        })
        .context("Missing image artwork.")?;
    assert_eq!(artwork.content, &[255, 0, 0]);
    Ok(())
}
