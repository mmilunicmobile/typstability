mod compiler;
mod editor_syntax;
mod preview;
mod project;

use std::ffi::{CStr, CString, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};

use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};

fn dispatch(operation: &str, request: Value) -> Result<Value> {
    match operation {
        "compile" | "virtualSource" | "format" => compiler::call(operation, request),
        "editorSyntax" => editor_syntax::call(request),
        _ => project::call(operation, request),
    }
}

/// Calls the native engine and returns a JSON response owned by the caller.
///
/// # Safety
/// Both pointers must remain valid, NUL-terminated UTF-8 strings during the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_call(operation: *const c_char, request: *const c_char) -> *mut c_char {
    let reply = catch_unwind(AssertUnwindSafe(|| -> Result<Value> {
        ensure!(
            !operation.is_null() && !request.is_null(),
            "Missing native engine request."
        );
        // SAFETY: The caller supplied non-null C strings as required by the ABI.
        let operation = unsafe { CStr::from_ptr(operation) }.to_str()?;
        let request = unsafe { CStr::from_ptr(request) }.to_bytes();
        dispatch(
            operation,
            serde_json::from_slice(request).context("Invalid native engine request")?,
        )
    }));
    let reply = match reply {
        Ok(Ok(value)) => json!({"value": value}),
        Ok(Err(error)) => json!({"error": format!("{error:#}")}),
        Err(_) => json!({"error": "The native engine failed to complete the operation."}),
    };
    // JSON escapes all interior NUL characters.
    CString::new(reply.to_string()).unwrap().into_raw()
}

/// Releases one response returned by [`ta_call`].
///
/// # Safety
/// `response` must be null or a live pointer returned by `ta_call`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ta_free(response: *mut c_char) {
    if !response.is_null() {
        // SAFETY: Ownership of a still-live response was transferred to this function.
        drop(unsafe { CString::from_raw(response) });
    }
}
