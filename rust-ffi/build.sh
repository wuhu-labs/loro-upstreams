#!/usr/bin/env bash
# Builds wuhu-rust-ffi, loro-swift's Rust FFI, Wuhu's iroh C ABI and Wuhu's net
# C ABI in one staticlib with one Rust std, for every target of one kind:
#   build.sh linux <out>   x86_64-unknown-linux-gnu, one tarball
#   build.sh apple <out>   one xcframework: arm64 macOS, iOS, visionOS and their simulators
# Each target's library is checked against what it replaces: loroFFI.h is
# byte-identical to that slice's in loro-swift's xcframework and every C symbol
# of its libloro_swift.a is defined; wuhu_iroh.h is byte-identical to the iroh
# crate's at the commit Cargo.toml pins and every wi_ function it declares is
# defined; wuhu_net.h likewise against the net crate's at its pinned commit,
# with every wn_ function; the library carries exactly one Rust std. Each Apple
# slice keeps each module in a header directory named after it, with its
# reference's module
# map: clang finds an implicit module only at <search path>/<module>/. Each
# crate of PATCHED is the crates.io tarball of that version and sha256 with
# patches/<crate>-<version>.patch applied, extracted into patched/, which
# .cargo/config.toml hands every cargo call here.
set -euxo pipefail
umask 022
KIND=$1
OUT=$(mkdir -p "$2" && cd "$2" && pwd)
LORO=1.17.1
REVISION=10
RUST=1.100.0
XCFRAMEWORK_SHA=f2d172602cf43e0667d57067d5c8a93650ee0bc91139cce6aced8f469352daaf
# The lowest floors of the Swift modules that link it (Wuhu's Loro module).
# Each target's build sees only its own platform's variable: clang refuses a
# compile that finds two in its environment.
MACOS=15.0 IOS=18.0 XROS=2.0
# <crate> <version> <sha256 of its .crate>, one per line.
PATCHED="netdev 0.47.0 98a4d13f8061600697d721c5fd45262aba533a7d4a7670e7c64fd02d68e4a9fb
netwatch 0.20.2 2acf7a1ca9205d7c1fc9a1595193a8cbaa7537b4a07dca93c6ae3de7c8d0e597"
case "$KIND" in
  linux) TARGETS="x86_64-unknown-linux-gnu" ;;
  apple) TARGETS="aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-visionos aarch64-apple-visionos-sim" ;;
  *) echo "usage: $0 linux|apple <out>" >&2; exit 2 ;;
esac
# A target's slice of loro-swift's xcframework. It has no Linux slice; uniffi's
# symbols and header are the same on every target, so Linux takes macOS's.
loro_slice() {
  case "$1" in
    x86_64-unknown-linux-gnu | aarch64-apple-darwin) echo macos-arm64_x86_64 ;;
    aarch64-apple-ios) echo ios-arm64 ;;
    aarch64-apple-ios-sim) echo ios-arm64_x86_64-simulator ;;
    aarch64-apple-visionos) echo xros-arm64 ;;
    aarch64-apple-visionos-sim) echo xros-arm64-simulator ;;
  esac
}
SRC="$(cd "$(dirname "$0")" && pwd -P)"
WORK="$(mktemp -d)"

sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
fetch() { curl -sSfL -o "$2" "$1"; echo "$3  $2" | sha256 -c -; }
# One library's global text symbols of the C API families matching $2, without
# Mach-O's leading underscore; grep fails the build on a library that yields
# none, so each reference must carry its own family. The toolchain's llvm-nm
# reads the bitcode in Rust staticlibs, which Apple's nm cannot.
LORO_API='uniffi_|ffi_loro'
IROH_API='wi_'
NET_API='wn_'
api_symbols() { "$NM" -g --quiet "$1" | awk '$2 == "T" { sub(/^_/, "", $3); print $3 }' | grep -E "^($2)" | sort -u; }

if ! command -v rustup >/dev/null; then
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain "$RUST" --no-modify-path
  export PATH="$HOME/.cargo/bin:$PATH"
fi
rustup toolchain install "$RUST" --profile minimal --target "$(echo $TARGETS | tr ' ' ,)" --component llvm-tools
NM="$(rustc "+$RUST" --print sysroot)/lib/rustlib/$(rustc "+$RUST" -vV | sed -n 's/^host: //p')/bin/llvm-nm"

CRATES="$SRC/patched"
rm -rf "$CRATES"
mkdir "$CRATES"
while read -r crate version sha; do
  fetch "https://static.crates.io/crates/$crate/$crate-$version.crate" "$WORK/$crate-$version.crate" "$sha"
  tar xzf "$WORK/$crate-$version.crate" -C "$CRATES"
  (cd "$CRATES/$crate-$version" && patch -p1 -F0 < "$SRC/patches/$crate-$version.patch")
done <<< "$PATCHED"

cd "$SRC"
cargo "+$RUST" metadata --locked --format-version 1 > "$WORK/metadata.json"
# Cargo builds each patched crate from its patched copy, never the registry's.
while read -r crate version sha; do
  jq -e --arg crate "$crate" --arg path "$CRATES/$crate-$version/Cargo.toml" '[.packages[] | select(.name == $crate)] | length == 1 and .[0].source == null and .[0].manifest_path == $path' "$WORK/metadata.json"
done <<< "$PATCHED"
IROH_PACKAGE=$(jq -c '.packages[] | select(.name == "wuhu_iroh")' "$WORK/metadata.json")
IROH_CRATE=$(dirname "$(echo "$IROH_PACKAGE" | jq -r .manifest_path)")
IROH_COMMIT=$(echo "$IROH_PACKAGE" | jq -r .source | sed -n 's/^git+https:\/\/github.com\/wuhu-labs\/wuhu-upstreams?rev=[0-9a-f]*#\([0-9a-f]\{40\}\)$/\1/p')
test -n "$IROH_COMMIT"
NET_PACKAGE=$(jq -c '.packages[] | select(.name == "wuhu_net")' "$WORK/metadata.json")
NET_CRATE=$(dirname "$(echo "$NET_PACKAGE" | jq -r .manifest_path)")
NET_COMMIT=$(echo "$NET_PACKAGE" | jq -r .source | sed -n 's/^git+https:\/\/github.com\/wuhu-labs\/wuhu-upstreams?rev=[0-9a-f]*#\([0-9a-f]\{40\}\)$/\1/p')
test -n "$NET_COMMIT"
IROH=$(jq -r '.packages[] | select(.name == "iroh") | .version' "$WORK/metadata.json")
echo "$IROH" | grep -Ex '[0-9]+\.[0-9]+\.[0-9]+'
NAME="wuhu-rust-ffi-$LORO-iroh-$IROH-$REVISION"

REF="$WORK/reference"
mkdir "$REF"
cd "$REF"
fetch "https://github.com/loro-dev/loro-swift/releases/download/$LORO/loroFFI.xcframework.zip" loro.zip "$XCFRAMEWORK_SHA"
unzip -q loro.zip
for file in wuhu_iroh.h module.modulemap; do
  curl -sSfL -o "$file" "https://raw.githubusercontent.com/wuhu-labs/wuhu-upstreams/$IROH_COMMIT/iroh/include/$file"
done
# The functions the header declares, after the preprocessor dropped its comments.
cc -E -P wuhu_iroh.h | grep -oE "(^|[^A-Za-z0-9_])$IROH_API[A-Za-z0-9_]*[[:space:]]*\(" | sed -E 's/.*(wi_[A-Za-z0-9_]*).*/\1/' | sort -u > iroh.syms
# The net crate's header and module map, apart: both crates name theirs module.modulemap.
mkdir net
for file in wuhu_net.h module.modulemap; do
  curl -sSfL -o "net/$file" "https://raw.githubusercontent.com/wuhu-labs/wuhu-upstreams/$NET_COMMIT/net/include/$file"
done
cc -E -P net/wuhu_net.h | grep -oE "(^|[^A-Za-z0-9_])$NET_API[A-Za-z0-9_]*[[:space:]]*\(" | sed -E 's/.*(wn_[A-Za-z0-9_]*).*/\1/' | sort -u > net.syms

: > "$WORK/provenance.md"
# Builds and checks one target's library into $WORK/<target>/{lib,include}.
slice() (
  case "$1" in
    *-apple-darwin) export MACOSX_DEPLOYMENT_TARGET=$MACOS ;;
    *-apple-ios*) export IPHONEOS_DEPLOYMENT_TARGET=$IOS ;;
    *-apple-visionos*) export XROS_DEPLOYMENT_TARGET=$XROS ;;
  esac
  local target=$1 dir="$WORK/$1" loro="$REF/loroFFI.xcframework/$(loro_slice "$1")"
  local lib="target/$target/release/libwuhu_rust_ffi.a"
  cd "$SRC"
  cargo "+$RUST" build --locked --release -p wuhu-rust-ffi --target "$target"
  if [ "$target" = x86_64-unknown-linux-gnu ]; then
    cargo "+$RUST" test --locked --release -p wuhu-rust-ffi --target "$target" --lib url_idna::tests
  fi
  mkdir -p "$dir/lib" "$dir/include"
  cp "$lib" "$dir/lib/"
  case "$target" in
    *-linux-*) strip --strip-debug "$dir/lib/libwuhu_rust_ffi.a" ;;
    *-apple-*) strip -S "$dir/lib/libwuhu_rust_ffi.a" ;;
  esac
  cargo "+$RUST" run --locked --release -p uniffi-bindgen -- generate --library "$lib" --no-format --language swift --out-dir "$dir/gen"
  cp "$dir/gen/loroFFI.h" "$dir/include/"
  cp "$IROH_CRATE/include/wuhu_iroh.h" "$dir/include/"
  cp "$NET_CRATE/include/wuhu_net.h" "$dir/include/"

  cd "$dir"
  cmp "$loro/Headers/loroFFI/loroFFI.h" include/loroFFI.h
  cmp "$REF/wuhu_iroh.h" include/wuhu_iroh.h
  cmp "$REF/module.modulemap" "$IROH_CRATE/include/module.modulemap"
  cmp "$REF/net/wuhu_net.h" include/wuhu_net.h
  cmp "$REF/net/module.modulemap" "$NET_CRATE/include/module.modulemap"
  api_symbols "$loro/libloro_swift.a" "$LORO_API" > loro.syms
  sort -u loro.syms "$REF/iroh.syms" "$REF/net.syms" > expected.syms
  api_symbols lib/libwuhu_rust_ffi.a "$LORO_API|$IROH_API|$NET_API|wuhu_idna" > actual.syms
  comm -23 expected.syms actual.syms > missing.syms
  test ! -s missing.syms
  if [ "$target" = x86_64-unknown-linux-gnu ]; then
    grep -x wuhu_idna actual.syms
  fi
  test "$("$NM" -g --quiet lib/libwuhu_rust_ffi.a | grep -c ' T _\{0,1\}rust_eh_personality$')" -eq 1
  echo "- \`$target\`: \`libwuhu_rust_ffi.a\` sha256 \`$(sha256 lib/libwuhu_rust_ffi.a | cut -d' ' -f1)\`, $(wc -l < actual.syms | tr -d ' ') C API symbols, covering all $(wc -l < loro.syms | tr -d ' ') of \`$(loro_slice "$target")/libloro_swift.a\`, all $(wc -l < "$REF/iroh.syms" | tr -d ' ') \`wi_\` functions and all $(wc -l < "$REF/net.syms" | tr -d ' ') \`wn_\` functions; \`loroFFI.h\` is byte-identical to that slice's, \`wuhu_iroh.h\` and \`wuhu_net.h\` to their crates'." >> "$WORK/provenance.md"
)
for target in $TARGETS; do slice "$target"; done

DIST="$WORK/dist"
mkdir -p "$DIST/recipe"
cd "$SRC"
cp ../LICENSE-loro "$DIST/LICENSE-loro"
cp -R build.sh Cargo.toml Cargo.lock .cargo patches src uniffi-bindgen WuhuURLIDNA.h LICENSE-url-idna "$DIST/recipe/"
cp PROVENANCE.md "$DIST/PROVENANCE.md"
{
  echo
  echo "## This build"
  echo
  echo "- \`$(uname -srm)\`, \`$(rustc "+$RUST" -V)\`$([ "$KIND" = apple ] && echo ", \`$(xcodebuild -version | tr '\n' ' ' | sed 's/ $//')\`; deployment targets macOS $MACOS, iOS $IOS, visionOS $XROS")."
  echo "- \`Cargo.lock\` sha256 \`$(sha256 Cargo.lock | cut -d' ' -f1)\`."
  while read -r crate version sha; do
    echo "- \`$crate\` $version: the crates.io \`.crate\` of sha256 \`$sha\` with \`patches/$crate-$version.patch\` (sha256 \`$(sha256 "patches/$crate-$version.patch" | cut -d' ' -f1)\`)."
  done <<< "$PATCHED"
  echo "- References: loro-swift $LORO's \`loroFFI.xcframework.zip\` (sha256 \`$XCFRAMEWORK_SHA\`); \`iroh/include/wuhu_iroh.h\` of wuhu-labs/wuhu-upstreams at \`$IROH_COMMIT\`; \`net/include/wuhu_net.h\` of wuhu-labs/wuhu-upstreams at \`$NET_COMMIT\`."
  cat "$WORK/provenance.md"
} >> "$DIST/PROVENANCE.md"

case "$KIND" in
  linux)
    cp -R "$WORK/x86_64-unknown-linux-gnu/lib" "$WORK/x86_64-unknown-linux-gnu/include" "$DIST/"
    cp WuhuURLIDNA.h "$DIST/include/"
    cp LICENSE-url-idna "$DIST/"
    echo "- Linux URL IDNA: \`include/WuhuURLIDNA.h\` sha256 \`$(sha256 WuhuURLIDNA.h | cut -d' ' -f1)\`, global text symbol \`wuhu_idna\`, notice \`LICENSE-url-idna\`." >> "$DIST/PROVENANCE.md"
    mv "$DIST" "$WORK/wuhu-rust-ffi"
    tar czf "$OUT/$NAME-x86_64-linux-gnu.tar.gz" -C "$WORK" wuhu-rust-ffi
    ;;
  apple)
    LIBRARIES=()
    for target in $TARGETS; do
      headers="$WORK/$target/Headers"
      mkdir -p "$headers/loroFFI" "$headers/CIroh" "$headers/CWuhuNet"
      cp "$WORK/$target/include/loroFFI.h" "$REF/loroFFI.xcframework/$(loro_slice "$target")/Headers/loroFFI/module.modulemap" "$headers/loroFFI/"
      cp "$WORK/$target/include/wuhu_iroh.h" "$REF/module.modulemap" "$headers/CIroh/"
      cp "$WORK/$target/include/wuhu_net.h" "$REF/net/module.modulemap" "$headers/CWuhuNet/"
      LIBRARIES+=(-library "$WORK/$target/lib/libwuhu_rust_ffi.a" -headers "$WORK/$target/Headers")
    done
    xcodebuild -create-xcframework "${LIBRARIES[@]}" -output "$DIST/WuhuRustFFI.xcframework"
    (cd "$DIST" && zip -qry "$OUT/$NAME-apple.xcframework.zip" .)
    ;;
esac
sha256 "$OUT"/*
