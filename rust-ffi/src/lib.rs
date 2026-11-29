//! loro-swift's FFI crate (its lib.rs, verbatim) and Wuhu's iroh C ABI in one
//! staticlib with one Rust std.
//! Linux also exposes Wuhu’s Unicode 16 URL IDNA adapter from the same archive.
loro_ffi::uniffi_reexport_scaffolding!();
extern crate wuhu_iroh;
#[cfg(target_os = "linux")]
mod url_idna;
