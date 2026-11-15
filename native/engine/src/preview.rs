use std::ffi::{CStr, CString, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;

use anyhow::{Context, Result, ensure};
use serde::Deserialize;
use serde_json::json;
use typst::foundations::Smart;
use typst::layout::Page;

use crate::compiler::{self, CompileRequest, Diagnostic};

const MAX_PIXELS: f64 = 2_000_000.0;
const MAX_EDGE: f64 = 4096.0;

#[derive(Deserialize)]
struct Request {
    id: Option<String>,
    #[serde(flatten)]
    compile: CompileRequest,
}

struct Bitmap {
    width: u32,
    height: u32,
    pixels: Vec<u8>,
}

fn render(page: &Page, pixels_per_point: f64) -> Result<Bitmap> {
    let size = page.frame.size();
    let (width, height) = (size.x.to_pt(), size.y.to_pt());
    ensure!(
        (0.0..=f64::from(f32::MAX)).contains(&width)
            && (0.0..=f64::from(f32::MAX)).contains(&height),
        "The preview page has invalid dimensions."
    );
    // Limit work and memory for oversized pages and extreme zoom levels. Use
    // the actual page dimensions, which Typst source may override.
    let scale = pixels_per_point
        .min((MAX_PIXELS / width.max(1.0) / height.max(1.0)).sqrt())
        .min(MAX_EDGE / width.max(height).max(1.0)) as f32;
    ensure!(
        scale >= f32::EPSILON,
        "The preview scale is too small to render."
    );

    // Typst resolves an automatic fill to transparent in PDF and white in
    // PNG. All live previews use the same compositing semantics as the PDF.
    let resolved_page;
    let page = if matches!(page.fill, Smart::Auto) {
        resolved_page = Page {
            fill: Smart::Custom(None),
            ..page.clone()
        };
        &resolved_page
    } else {
        page
    };
    let pixmap = typst_render::render(page, scale);
    Ok(Bitmap {
        width: pixmap.width(),
        height: pixmap.height(),
        pixels: pixmap.take(),
    })
}

fn build(request: &[u8], scale: f64) -> Result<(Option<Bitmap>, Vec<Diagnostic>)> {
    ensure!(
        scale.is_finite() && scale >= 0.0,
        "The preview scale must be a finite nonnegative number."
    );
    let request: Request = serde_json::from_slice(request).context("Invalid preview request")?;
    let layout = compiler::compile_layout(&request.compile, request.id.as_deref())?;
    let bitmap = if scale > 0.0 {
        layout
            .document
            .as_ref()
            .and_then(|document| document.pages.first())
            .map(|page| render(page, scale))
            .transpose()?
    } else {
        None
    };
    Ok((bitmap, layout.diagnostics))
}

#[repr(C)]
pub struct TAPreview {
    pixels: *const u8,
    length: usize,
    width: u32,
    height: u32,
    metadata: *const c_char,
}

impl TAPreview {
    fn new(bitmap: Option<Bitmap>, metadata: CString) -> Self {
        let (pixels, length, width, height) = match bitmap {
            Some(bitmap) => {
                let pixels = bitmap.pixels.into_boxed_slice();
                let length = pixels.len();
                (
                    Box::into_raw(pixels).cast::<u8>().cast_const(),
                    length,
                    bitmap.width,
                    bitmap.height,
                )
            }
            None => (ptr::null(), 0, 0, 0),
        };
        Self {
            pixels,
            length,
            width,
            height,
            metadata: metadata.into_raw(),
        }
    }
}

impl Drop for TAPreview {
    fn drop(&mut self) {
        // SAFETY: These allocations were created by TAPreview::new and are
        // released once by the caller through ta_preview_free.
        unsafe {
            if !self.pixels.is_null() {
                let pixels = ptr::slice_from_raw_parts_mut(self.pixels.cast_mut(), self.length);
                drop(Box::from_raw(pixels));
            }
            drop(CString::from_raw(self.metadata.cast_mut()));
        }
    }
}

/// Compiles a text box to pixels for the live canvas or returns diagnostics.
/// The returned object owns its pixel and metadata buffers.
///
/// # Safety
/// `request` must be a valid, NUL-terminated UTF-8 string for the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_preview(
    request: *const c_char,
    pixels_per_point: f64,
) -> *mut TAPreview {
    let reply = catch_unwind(AssertUnwindSafe(|| {
        ensure!(!request.is_null(), "Missing preview request.");
        // SAFETY: The caller supplied a non-null C string as required by the ABI.
        let request = unsafe { CStr::from_ptr(request) }.to_bytes();
        build(request, pixels_per_point)
    }));
    let (bitmap, metadata) = match reply {
        Ok(Ok((bitmap, diagnostics))) => (bitmap, json!({"value": {"diagnostics": diagnostics}})),
        Ok(Err(error)) => (None, json!({"error": format!("{error:#}")})),
        Err(_) => (
            None,
            json!({"error": "The native engine failed to render the preview."}),
        ),
    };
    let metadata = CString::new(metadata.to_string()).expect("JSON escapes all internal NULs");
    Box::into_raw(Box::new(TAPreview::new(bitmap, metadata)))
}

/// Frees a preview and its buffers.
///
/// # Safety
/// `response` must be null or a live pointer returned by `ta_preview`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_preview_free(response: *mut TAPreview) {
    if !response.is_null() {
        // SAFETY: Ownership of a still-live preview was transferred to this function.
        drop(unsafe { Box::from_raw(response) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    fn request(source: &str, fill: &str) -> Vec<u8> {
        serde_json::to_vec(&json!({
            "id": "raster-preview-test",
            "source": source,
            "prelude": "",
            "width": 120,
            "height": 60,
            "topInset": 0,
            "pageFill": fill,
        }))
        .unwrap()
    }

    fn pixel(bitmap: &Bitmap, x: u32, y: u32) -> &[u8] {
        let offset = ((y * bitmap.width + x) * 4) as usize;
        &bitmap.pixels[offset..offset + 4]
    }

    #[test]
    fn renders_top_down_rgba_with_transparent_and_opaque_fills() {
        let source = r##"#place(top + left, dx: 9pt, dy: 5pt, rect(width: 20pt, height: 10pt, fill: rgb("#ff000080"), stroke: none))"##;
        let (bitmap, diagnostics) = build(&request(source, "none"), 2.0).unwrap();
        assert!(diagnostics.is_empty());
        let bitmap = bitmap.unwrap();
        assert_eq!((bitmap.width, bitmap.height), (240, 120));
        assert_eq!(pixel(&bitmap, 38, 16), [128, 0, 0, 128]);
        assert_eq!(pixel(&bitmap, 38, 103), [0, 0, 0, 0]);
        assert_eq!(pixel(&bitmap, 190, 16), [0, 0, 0, 0]);

        let (bitmap, diagnostics) = build(&request("", r##"rgb("#204060")"##), 1.0).unwrap();
        assert!(diagnostics.is_empty());
        let bitmap = bitmap.unwrap();
        assert_eq!(pixel(&bitmap, 25, 19), [32, 64, 96, 255]);

        let (bitmap, _) = build(&request("", "auto"), 1.0).unwrap();
        assert_eq!(pixel(&bitmap.unwrap(), 25, 19), [0, 0, 0, 0]);
    }

    #[test]
    fn diagnostics_only_abi_does_not_allocate_pixels() {
        let (bitmap, diagnostics) = build(&request("Ready", "white"), 0.0).unwrap();
        assert!(bitmap.is_none());
        assert!(diagnostics.is_empty());

        let request = CString::new(request("🙂 #unknown-identifier", "white")).unwrap();
        // SAFETY: The request is a live CString and we release the returned allocation once.
        unsafe {
            let response = ta_preview(request.as_ptr(), 0.0);
            assert!((*response).pixels.is_null());
            assert_eq!((*response).length, 0);
            let json = CStr::from_ptr((*response).metadata).to_bytes();
            let metadata: Value = serde_json::from_slice(json).unwrap();
            ta_preview_free(response);
            assert_eq!(metadata["value"]["diagnostics"][0]["section"], "source");
            assert_eq!(metadata["value"]["diagnostics"][0]["start"], 4);
        }
    }

    #[test]
    fn extreme_zoom_is_bounded() {
        let (bitmap, _) = build(&request("", "white"), 1_000.0).unwrap();
        let bitmap = bitmap.unwrap();
        assert!(bitmap.pixels.len() <= (MAX_PIXELS * 4.01) as usize);
        assert!(bitmap.width <= MAX_EDGE as u32);
        assert!((f64::from(bitmap.width) / f64::from(bitmap.height) - 2.0).abs() < 0.01);
        assert!(build(&request("", "white"), f64::MIN_POSITIVE).is_err());
    }
}
