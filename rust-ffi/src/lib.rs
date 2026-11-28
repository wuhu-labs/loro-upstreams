//! loro-swift's FFI crate (its lib.rs, verbatim) and Wasmtime's C API artifact
//! crate (crates/c-api/artifact), in one staticlib with one Rust std.
//! Linux also exposes Wuhu’s Unicode 16 URL IDNA adapter from the same archive.
loro_ffi::uniffi_reexport_scaffolding!();
pub use wasmtime_c_api::*;
#[cfg(target_os = "linux")]
mod url_idna;
