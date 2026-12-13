//! loro-swift's FFI crate (its lib.rs, verbatim) and Wuhu's iroh, net and crypto
//! C ABIs in one staticlib with one Rust std.
//! Linux also exposes Wuhu’s Unicode 16 URL IDNA adapter from the same archive.
loro_ffi::uniffi_reexport_scaffolding!();
extern crate wuhu_iroh;
extern crate wuhu_crypto;
extern crate wuhu_net;
#[cfg(target_os = "linux")]
mod url_idna;
