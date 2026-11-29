# loro-upstreams

Prebuilt [Loro](https://github.com/loro-dev/loro) FFI libraries for platforms that [loro-swift](https://github.com/loro-dev/loro-swift)'s own release does not cover. Each release is one archive built from an exact upstream tag with the recipe in this repository; its `PROVENANCE.md` records the upstream tag, lockfile hash and toolchain.

- `linux/`: `libloro_swift.a` + `loroFFI.h` for `x86_64-unknown-linux-gnu`, to compile loro-swift's unmodified `Sources/Loro` on Linux. Releases `<loro-swift tag>-linux.<n>`. Superseded by `rust-ffi/`.
- `rust-ffi/`: `libwuhu_rust_ffi.a`, loro-swift's FFI and Wuhu's iroh C ABI (`wuhu_iroh` of wuhu-labs/wuhu-upstreams, pinned by commit) in one staticlib with one Rust std, plus `loroFFI.h` and `wuhu_iroh.h`: a tarball for `x86_64-unknown-linux-gnu` and one `WuhuRustFFI.xcframework` with arm64 macOS, iOS and the iOS simulator, each slice with the modules `loroFFI` and `CIroh` in `Headers/loroFFI` and `Headers/CIroh`. Two Rust staticlibs cannot share a binary (both define `rust_eh_personality`). The `rust-ffi` workflow builds both with `rust-ffi/build.sh linux|apple`, which checks every library against loro-swift's xcframework and the iroh crate's header; its artifacts are uploaded as release `rust-ffi-<loro-swift tag>-iroh-<iroh version>-<n>` (`rust-ffi-<loro-swift tag>-<wasmtime version>-iroh-<iroh release>-<n>` while it carried Wasmtime's C API, up to revision 4, and `rust-ffi-<loro-swift tag>-<wasmtime version>-<n>` before iroh joined).

Loro is MIT licensed (`LICENSE-loro`, in every archive), iroh MIT OR Apache-2.0.
