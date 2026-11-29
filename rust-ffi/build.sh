#!/usr/bin/env bash
# Builds wuhu-rust-ffi for one target: loro-swift's Rust FFI, Wasmtime's C API
# and Wuhu's iroh C ABI in one staticlib with one Rust std. Usage: build.sh
# <rust target> <out dir>. Checks the result against the upstream artifacts it
# replaces: the same Loro header as loro-swift's xcframework, the same Wasmtime
# include tree as upstream's prebuilt C API, the same iroh header as
# wuhu-upstreams' release, and every C API symbol of the three upstream libraries.
set -euxo pipefail
umask 022
TARGET=$1
OUT=$2
LORO=1.17.1
WASMTIME=50.0.1
IROH=1.5.0-wuhu.12
REVISION=4
RUST=1.100.0
IROH_RELEASE="https://github.com/wuhu-labs/wuhu-upstreams/releases/download/iroh%2F$IROH"
case "$TARGET" in
  x86_64-unknown-linux-gnu)
    ASSET=x86_64-linux-gnu
    UPSTREAM=x86_64-linux
    UPSTREAM_SHA=e2c0c26e1aef52f82f0b9918ad6f34cc30f4b557aee3e261cb127a9462be8f4d
    IROH_ASSET=iroh-1.5.0-linux-x86_64.tar.gz
    IROH_SHA=e8eb2909118ef288cd42378892b615b740cc849a5a3f02a9e71fb89f4cb7eda1
    IROH_HEADER=include/wuhu_iroh.h
    IROH_LIB=lib/libwuhu_iroh.a
    ;;
  aarch64-apple-darwin)
    ASSET=aarch64-apple-darwin
    UPSTREAM=aarch64-macos
    UPSTREAM_SHA=a49327ca596fae51cd92e230265132112bb7896c5a24e4d58cd05b56612e26bb
    IROH_ASSET=iroh-1.5.0-apple.zip
    IROH_SHA=6d99e73a13681e23b93f9d2d5a3b60648d1239c5749d3f7763811d9f8ac2f6b4
    IROH_HEADER=CIroh.xcframework/macos-arm64/Headers/wuhu_iroh.h
    IROH_LIB=CIroh.xcframework/macos-arm64/libwuhu_iroh.a
    ;;
  *) echo "unsupported target $TARGET" >&2; exit 1 ;;
esac
LORO_SLICE=macos-arm64_x86_64
XCFRAMEWORK_SHA=f2d172602cf43e0667d57067d5c8a93650ee0bc91139cce6aced8f469352daaf
NAME="wuhu-rust-ffi-$LORO-$WASMTIME-iroh-$IROH-$REVISION-$ASSET"
SRC="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
fetch() { curl -sSfL -o "$2" "$1"; echo "$3  $2" | sha256 -c -; }
# One library's global text symbols of the C API families matching $2, without
# Mach-O's leading underscore; grep fails the build on a library that yields
# none, so each reference must carry its own family. The toolchain's llvm-nm
# reads the bitcode in Rust staticlibs, which Apple's nm cannot.
WASMTIME_API='wasm|wasi'
LORO_API='uniffi_|ffi_loro'
IROH_API='wi_'
api_symbols() { "$NM" -g --quiet "$1" | awk '$2 == "T" { sub(/^_/, "", $3); print $3 }' | grep -E "^($2)" | sort -u; }

if ! command -v rustup >/dev/null; then
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain "$RUST" --no-modify-path
  export PATH="$HOME/.cargo/bin:$PATH"
fi
rustup toolchain install "$RUST" --profile minimal --target "$TARGET" --component llvm-tools
NM="$(rustc "+$RUST" --print sysroot)/lib/rustlib/$(rustc "+$RUST" -vV | sed -n 's/^host: //p')/bin/llvm-nm"
command -v cmake

cd "$SRC"
cargo "+$RUST" build --locked --release -p wuhu-rust-ffi --target "$TARGET"
if [ "$TARGET" = x86_64-unknown-linux-gnu ]; then
  cargo "+$RUST" test --locked --release -p wuhu-rust-ffi --target "$TARGET" --lib url_idna::tests
fi
LIB="target/$TARGET/release/libwuhu_rust_ffi.a"
cargo "+$RUST" run --locked --release -p uniffi-bindgen -- generate --library "$LIB" --no-format --language swift --out-dir "$WORK/gen"
# Cargo 1.100 lays build scripts out as build/<package>/<hash>/out, earlier ones as build/<package>-<hash>/out.
INCLUDE=$(find "target/$TARGET/release/build" -path '*/wasmtime-c-api-impl*/out/include' -type d)
test -d "$INCLUDE"
# The iroh crate is the commit wuhu-upstreams' iroh/$IROH tag names, the one its release was built from.
IROH_PACKAGE=$(cargo "+$RUST" metadata --locked --format-version 1 | jq -c '.packages[] | select(.name == "wuhu_iroh")')
IROH_CRATE=$(dirname "$(echo "$IROH_PACKAGE" | jq -r .manifest_path)")
IROH_COMMIT=$(git ls-remote https://github.com/wuhu-labs/wuhu-upstreams "refs/tags/iroh/$IROH" "refs/tags/iroh/$IROH^{}" | tail -1 | cut -f1)
test -n "$IROH_COMMIT"
test "$(echo "$IROH_PACKAGE" | jq -r .source | sed 's/.*#//')" = "$IROH_COMMIT"

DIST="$WORK/wuhu-rust-ffi"
mkdir -p "$DIST/lib"
cp "$LIB" "$DIST/lib/"
case "$TARGET" in
  *-linux-*) strip --strip-debug "$DIST/lib/libwuhu_rust_ffi.a" ;;
  *-apple-*) strip -S "$DIST/lib/libwuhu_rust_ffi.a" ;;
esac
cp -R "$INCLUDE" "$DIST/include"
# The crate's conf.h.in has CRLF endings; upstream's installed conf.h has LF.
sed 's/\r$//' "$DIST/include/wasmtime/conf.h" > "$WORK/conf.h"
mv "$WORK/conf.h" "$DIST/include/wasmtime/conf.h"
cp "$WORK/gen/loroFFI.h" "$DIST/include/"
cp "$IROH_CRATE/include/wuhu_iroh.h" "$DIST/include/"
if [ "$TARGET" = x86_64-unknown-linux-gnu ]; then
  cp "$SRC/WuhuURLIDNA.h" "$DIST/include/"
  cp "$SRC/LICENSE-url-idna" "$DIST/"
fi
cp ../LICENSE-loro "$DIST/LICENSE-loro"
mkdir -p "$DIST/recipe"
cp -R build.sh Cargo.toml Cargo.lock src uniffi-bindgen WuhuURLIDNA.h LICENSE-url-idna "$DIST/recipe/"

cd "$WORK"
fetch "https://github.com/bytecodealliance/wasmtime/releases/download/v$WASMTIME/wasmtime-v$WASMTIME-$UPSTREAM-c-api.tar.xz" wasmtime.tar.xz "$UPSTREAM_SHA"
tar xJf wasmtime.tar.xz
UP="wasmtime-v$WASMTIME-$UPSTREAM-c-api"
cp "$UP/LICENSE" "$DIST/LICENSE-wasmtime"
fetch "https://github.com/loro-dev/loro-swift/releases/download/$LORO/loroFFI.xcframework.zip" loro.zip "$XCFRAMEWORK_SHA"
unzip -q loro.zip
cmp "loroFFI.xcframework/$LORO_SLICE/Headers/loroFFI/loroFFI.h" "$DIST/include/loroFFI.h"
diff -r "$UP/include" "$DIST/include" -x loroFFI.h -x WuhuURLIDNA.h -x wuhu_iroh.h
mkdir iroh
fetch "$IROH_RELEASE/$IROH_ASSET" "iroh/$IROH_ASSET" "$IROH_SHA"
case "$IROH_ASSET" in
  *.zip) (cd iroh && unzip -q "$IROH_ASSET") ;;
  *) tar xzf "iroh/$IROH_ASSET" -C iroh ;;
esac
cmp "iroh/$IROH_HEADER" "$DIST/include/wuhu_iroh.h"
# uniffi's symbols are the same on every target, so the xcframework's macOS
# slice is the Loro reference for each.
api_symbols "$UP/lib/libwasmtime.a" "$WASMTIME_API" > wasmtime.syms
api_symbols "loroFFI.xcframework/$LORO_SLICE/libloro_swift.a" "$LORO_API" > loro.syms
api_symbols "iroh/$IROH_LIB" "$IROH_API" > iroh.syms
sort -u wasmtime.syms loro.syms iroh.syms > expected.syms
api_symbols "$DIST/lib/libwuhu_rust_ffi.a" "$WASMTIME_API|$LORO_API|$IROH_API|wuhu_idna" > actual.syms
if [ "$TARGET" = x86_64-unknown-linux-gnu ]; then
  grep -x wuhu_idna actual.syms
fi
comm -23 expected.syms actual.syms > missing.syms
test ! -s missing.syms
test "$("$NM" -g --quiet "$DIST/lib/libwuhu_rust_ffi.a" | grep -c ' T _\{0,1\}rust_eh_personality$')" -eq 1

cp "$SRC/PROVENANCE.md" "$DIST/PROVENANCE.md"
{
  echo
  echo "## This build"
  echo
  echo "- Target \`$TARGET\`, \`$(uname -srm)\`."
  echo "- \`$(rustc "+$RUST" -V)\`, \`$(cmake --version | head -1)\`."
  echo "- \`Cargo.lock\` sha256 \`$(sha256 "$SRC/Cargo.lock" | cut -d' ' -f1)\`."
  echo "- \`lib/libwuhu_rust_ffi.a\` sha256 \`$(sha256 "$DIST/lib/libwuhu_rust_ffi.a" | cut -d' ' -f1)\`."
  echo "- $(wc -l < actual.syms | tr -d ' ') C API symbols, covering all $(wc -l < wasmtime.syms | tr -d ' ') of upstream \`$UP\` \`libwasmtime.a\` (sha256 \`$UPSTREAM_SHA\`) and all $(wc -l < loro.syms | tr -d ' ') of \`libloro_swift.a\` in loro-swift $LORO's \`loroFFI.xcframework\` \`$LORO_SLICE\` (sha256 \`$XCFRAMEWORK_SHA\`); \`loroFFI.h\` is byte-identical to the xcframework's and \`include/\` otherwise to upstream's apart from the Linux-only IDNA header below."
  echo "- iroh: all $(wc -l < iroh.syms | tr -d ' ') \`wi_\` symbols of \`$IROH_LIB\` in wuhu-upstreams' iroh/$IROH release asset \`$IROH_ASSET\` (sha256 \`$IROH_SHA\`); \`include/wuhu_iroh.h\` is byte-identical to its header."
  if [ "$TARGET" = x86_64-unknown-linux-gnu ]; then
    echo "- Linux URL IDNA: \`include/WuhuURLIDNA.h\` sha256 \`$(sha256 "$DIST/include/WuhuURLIDNA.h" | cut -d' ' -f1)\`, global text symbol \`wuhu_idna\`, notice \`LICENSE-url-idna\`."
  fi
} >> "$DIST/PROVENANCE.md"

mkdir -p "$OUT"
tar czf "$OUT/$NAME.tar.gz" wuhu-rust-ffi
sha256 "$OUT/$NAME.tar.gz"
