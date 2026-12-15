#!/usr/bin/env bash
# Builds wuhu-rust-ffi, loro-swift's Rust FFI and Wuhu's iroh, net and crypto
# C ABIs in one staticlib with one Rust std, for every target of one kind:
#   build.sh linux <out>         x86_64-unknown-linux-gnu, one tarball
#   build.sh musl <out>          x86_64- and aarch64-unknown-linux-musl, one SE-0482 artifact bundle
#   build.sh linux-arm64 <out>   aarch64-unknown-linux-gnu, one tarball (native arm64 host)
#   build.sh android <out>       aarch64/x86_64-linux-android at API $ANDROID_API, one tarball;
#                                $ANDROID_NDK is the NDK
#   build.sh ohos <out>          aarch64/x86_64-unknown-linux-ohos, one tarball; $OHOS_NDK is
#                                the `native` folder of the OpenHarmony SDK
#   build.sh windows <out>       x86_64/aarch64-pc-windows-msvc with the dynamic CRT, one
#                                tarball (Windows host with MSVC and clang)
#   build.sh apple <out>         one xcframework: arm64 macOS, iOS, visionOS and their simulators
# A tarball of several targets keeps one include/ (each target's headers are
# byte-identical) and each library at lib/<target>/.
# Each target's library is checked against what it replaces: loroFFI.h is
# byte-identical to that slice's in loro-swift's xcframework and every C symbol
# of its libloro_swift.a is defined; wuhu_iroh.h is byte-identical to the iroh
# crate's at the commit Cargo.toml pins and every wi_ function it declares is
# defined; wuhu_net.h and wuhu_crypto.h likewise against their crates' at their
# pinned commits, with every wn_ and wc_ function; the library carries exactly
# one Rust std. A musl
# library is for Swift's static Linux SDK, whose libc it must leave alone: it
# defines no libc or unwinder function, every symbol it leaves undefined is in
# musl or the unwinder, and the aarch64 one runs on ARMv8.0 (atomics outside the
# __aarch64_* helpers, which ask the CPU first, are not LSE's). Its C and
# assembly (ring, blake3) are compiled by the zig of ZIG, which brings musl's
# headers for both architectures. Each Apple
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
REVISION=12
RUST=1.100.0
XCFRAMEWORK_SHA=f2d172602cf43e0667d57067d5c8a93650ee0bc91139cce6aced8f469352daaf
# The lowest floors of the Swift modules that link it (Wuhu's Loro module).
# Each target's build sees only its own platform's variable: clang refuses a
# compile that finds two in its environment.
MACOS=15.0 IOS=18.0 XROS=2.0
# Scarif's Android triple (aarch64/x86_64-unknown-linux-android31).
ANDROID_API=31
ZIG=0.17.1
ZIG_SHA=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a
# <crate> <version> <sha256 of its .crate>, one per line.
PATCHED="netdev 0.47.0 98a4d13f8061600697d721c5fd45262aba533a7d4a7670e7c64fd02d68e4a9fb
netwatch 0.20.2 2acf7a1ca9205d7c1fc9a1595193a8cbaa7537b4a07dca93c6ae3de7c8d0e597"
case "$KIND" in
  linux) TARGETS="x86_64-unknown-linux-gnu" ;;
  musl) TARGETS="x86_64-unknown-linux-musl aarch64-unknown-linux-musl" ;;
  linux-arm64) TARGETS="aarch64-unknown-linux-gnu" ;;
  android) TARGETS="aarch64-linux-android x86_64-linux-android"; test -d "$ANDROID_NDK" ;;
  ohos) TARGETS="aarch64-unknown-linux-ohos x86_64-unknown-linux-ohos"; test -d "$OHOS_NDK" ;;
  windows) TARGETS="x86_64-pc-windows-msvc aarch64-pc-windows-msvc" ;;
  apple) TARGETS="aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-visionos aarch64-apple-visionos-sim" ;;
  *) echo "usage: $0 linux|musl|linux-arm64|android|ohos|windows|apple <out>" >&2; exit 2 ;;
esac
# A target's slice of loro-swift's xcframework. It has only Apple slices;
# uniffi's symbols and header are the same on every target, so every other
# target takes macOS's.
loro_slice() {
  case "$1" in
    aarch64-apple-ios) echo ios-arm64 ;;
    aarch64-apple-ios-sim) echo ios-arm64_x86_64-simulator ;;
    aarch64-apple-visionos) echo xros-arm64 ;;
    aarch64-apple-visionos-sim) echo xros-arm64-simulator ;;
    *) echo macos-arm64_x86_64 ;;
  esac
}
# Git Bash hands native Windows paths back from cargo and rustc.
posix() { if command -v cygpath >/dev/null; then cygpath -u "$1"; else echo "$1"; fi; }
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
CRYPTO_API='wc_'
api_symbols() { "$NM" -g --quiet "$1" | tr -d '\r' | awk '$2 == "T" { sub(/^_/, "", $3); print $3 }' | grep -E "^($2)" | sort -u; }

if ! command -v rustup >/dev/null; then
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain "$RUST" --no-modify-path
  export PATH="$HOME/.cargo/bin:$PATH"
fi
rustup toolchain install "$RUST" --profile minimal --target "$(echo $TARGETS | tr ' ' ,)" --component llvm-tools
RUSTLIB="$(posix "$(rustc "+$RUST" --print sysroot)")/lib/rustlib"
TOOLS="$RUSTLIB/$(rustc "+$RUST" -vV | sed -n 's/^host: //p')/bin"
NM="$TOOLS/llvm-nm"
# One library's global symbols, defined or undefined ($1), the weak ones too when $3 is set.
symbols() { "$NM" -g "--$1-only" --quiet "$2" | awk -v weak="${3-}" 'NF >= 2 && (weak || $(NF-1) !~ /^[wWvV]$/) { print $NF }' | sort -u; }

if [ "$KIND" = musl ]; then
  test "$(uname -sm)" = "Linux x86_64"
  fetch "https://ziglang.org/download/$ZIG/zig-x86_64-linux-$ZIG.tar.xz" "$WORK/zig.tar.xz" "$ZIG_SHA"
  tar xJf "$WORK/zig.tar.xz" -C "$WORK"
  export ZIG_GLOBAL_CACHE_DIR="$WORK/zig-cache" ZIG_LOCAL_CACHE_DIR="$WORK/zig-cache"
  mkdir "$WORK/bin"
  printf '#!/bin/sh\nexec "%s" ar "$@"\n' "$WORK/zig-x86_64-linux-$ZIG/zig" > "$WORK/bin/ar"
  for target in $TARGETS; do
    # The cc crate names its target to clang as Rust does, which zig does not read.
    cat > "$WORK/bin/${target%%-*}-cc" <<EOF
#!/bin/sh
for arg; do shift; case "\$arg" in --target=*) ;; *) set -- "\$@" "\$arg" ;; esac; done
exec "$WORK/zig-x86_64-linux-$ZIG/zig" cc -target ${target%%-*}-linux-musl "\$@"
EOF
    export "CC_$(echo "$target" | tr - _)=$WORK/bin/${target%%-*}-cc" "AR_$(echo "$target" | tr - _)=$WORK/bin/ar"
  done
  chmod +x "$WORK/bin"/*
fi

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
  jq -e --arg crate "$crate" '[.packages[] | select(.name == $crate)] | length == 1 and .[0].source == null' "$WORK/metadata.json"
  test "$(posix "$(jq -r --arg crate "$crate" '.packages[] | select(.name == $crate) | .manifest_path' "$WORK/metadata.json")")" = "$CRATES/$crate-$version/Cargo.toml"
done <<< "$PATCHED"
IROH_PACKAGE=$(jq -c '.packages[] | select(.name == "wuhu_iroh")' "$WORK/metadata.json")
IROH_CRATE=$(dirname "$(posix "$(echo "$IROH_PACKAGE" | jq -r .manifest_path)")")
IROH_COMMIT=$(echo "$IROH_PACKAGE" | jq -r .source | sed -n 's/^git+https:\/\/github.com\/wuhu-labs\/wuhu-upstreams?rev=[0-9a-f]*#\([0-9a-f]\{40\}\)$/\1/p')
test -n "$IROH_COMMIT"
NET_PACKAGE=$(jq -c '.packages[] | select(.name == "wuhu_net")' "$WORK/metadata.json")
NET_CRATE=$(dirname "$(posix "$(echo "$NET_PACKAGE" | jq -r .manifest_path)")")
NET_COMMIT=$(echo "$NET_PACKAGE" | jq -r .source | sed -n 's/^git+https:\/\/github.com\/wuhu-labs\/wuhu-upstreams?rev=[0-9a-f]*#\([0-9a-f]\{40\}\)$/\1/p')
test -n "$NET_COMMIT"
CRYPTO_PACKAGE=$(jq -c '.packages[] | select(.name == "wuhu_crypto")' "$WORK/metadata.json")
CRYPTO_CRATE=$(dirname "$(posix "$(echo "$CRYPTO_PACKAGE" | jq -r .manifest_path)")")
CRYPTO_COMMIT=$(echo "$CRYPTO_PACKAGE" | jq -r .source | sed -n 's/^git+https:\/\/github.com\/wuhu-labs\/wuhu-upstreams?rev=[0-9a-f]*#\([0-9a-f]\{40\}\)$/\1/p')
test -n "$CRYPTO_COMMIT"
IROH=$(jq -r '.packages[] | select(.name == "iroh") | .version' "$WORK/metadata.json")
echo "$IROH" | grep -Ex '[0-9]+\.[0-9]+\.[0-9]+'
NAME="wuhu-rust-ffi-$LORO-iroh-$IROH-$REVISION"

REF="$WORK/reference"
mkdir "$REF"
cd "$REF"
fetch "https://github.com/loro-dev/loro-swift/releases/download/$LORO/loroFFI.xcframework.zip" loro.zip "$XCFRAMEWORK_SHA"
# Windows runners have 7-Zip and no unzip.
if command -v unzip > /dev/null; then unzip -q loro.zip; else 7z x -bso0 loro.zip; fi
for file in wuhu_iroh.h module.modulemap; do
  curl -sSfL -o "$file" "https://raw.githubusercontent.com/wuhu-labs/wuhu-upstreams/$IROH_COMMIT/iroh/include/$file"
done
CC=$(command -v cc || command -v clang)
# The functions of the family $2 that the header $1 declares, after the preprocessor dropped its comments.
declared() { "$CC" -E -P "$1" | grep -oE "(^|[^A-Za-z0-9_])$2[A-Za-z0-9_]*[[:space:]]*\(" | sed -E "s/.*($2[A-Za-z0-9_]*).*/\1/" | sort -u; }
declared wuhu_iroh.h "$IROH_API" > iroh.syms
# The net and crypto crates' headers and module maps, apart: every crate names its map module.modulemap.
mkdir net crypto
for file in wuhu_net.h module.modulemap; do
  curl -sSfL -o "net/$file" "https://raw.githubusercontent.com/wuhu-labs/wuhu-upstreams/$NET_COMMIT/net/include/$file"
done
declared net/wuhu_net.h "$NET_API" > net.syms
for file in wuhu_crypto.h module.modulemap; do
  curl -sSfL -o "crypto/$file" "https://raw.githubusercontent.com/wuhu-labs/wuhu-upstreams/$CRYPTO_COMMIT/crypto/include/$file"
done
declared crypto/wuhu_crypto.h "$CRYPTO_API" > crypto.syms
for family in iroh net crypto; do test -s "$family.syms"; done

: > "$WORK/provenance.md"
# The C compiler and linker of a cross target: $1 runs with the flags after it.
cross_cc() {
  local target=$1 tool="$WORK/bin/$1-clang" var
  shift
  mkdir -p "$WORK/bin"
  printf '#!/bin/sh\nexec %s "$@"\n' "$*" > "$tool"
  chmod +x "$tool"
  var=$(echo "$target" | tr a-z- A-Z_)
  export "CC_${target//-/_}=$tool" "CARGO_TARGET_${var}_LINKER=$tool"
}
# Builds and checks one target's library into $WORK/<target>/{lib,include}.
slice() (
  case "$1" in
    *-apple-darwin) export MACOSX_DEPLOYMENT_TARGET=$MACOS ;;
    *-apple-ios*) export IPHONEOS_DEPLOYMENT_TARGET=$IOS ;;
    *-apple-visionos*) export XROS_DEPLOYMENT_TARGET=$XROS ;;
    *-linux-android)
      cross_cc "$1" "$ANDROID_NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/$1$ANDROID_API-clang"
      export "AR_${1//-/_}=$ANDROID_NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-ar" ;;
    *-linux-ohos)
      cross_cc "$1" "$OHOS_NDK/llvm/bin/clang" "--target=$1" "--sysroot=$OHOS_NDK/sysroot" -fuse-ld=lld
      export "AR_${1//-/_}=$OHOS_NDK/llvm/bin/llvm-ar" ;;
  esac
  local target=$1 dir="$WORK/$1" loro="$REF/loroFFI.xcframework/$(loro_slice "$1")"
  local lib="target/$target/release/libwuhu_rust_ffi.a"
  case "$target" in
    *-windows-msvc)
      lib="target/$target/release/wuhu_rust_ffi.lib"
      # Swift on Windows links the dynamic CRT, Rust's default there.
      if rustc "+$RUST" --print cfg --target "$target" | grep -F crt-static; then exit 1; fi ;;
  esac
  cd "$SRC"
  cargo "+$RUST" rustc --locked --release -p wuhu-rust-ffi --target "$target" -- --print native-static-libs 2> "$WORK/$target.log" || { cat "$WORK/$target.log"; exit 1; }
  cat "$WORK/$target.log"
  local native
  native=$(tr -d '\r' < "$WORK/$target.log" | sed -n 's/^note: native-static-libs: //p')
  test -n "$native"
  case "$target" in
    *-linux-gnu)
      cargo "+$RUST" test --locked --release -p wuhu-rust-ffi --target "$target" --lib url_idna::tests ;;
  esac
  mkdir -p "$dir/lib" "$dir/include"
  cp "$lib" "$dir/lib/libwuhu_rust_ffi.a"
  case "$target" in
    *-linux-gnu) strip --strip-debug "$dir/lib/libwuhu_rust_ffi.a" ;;
    *-apple-*) strip -S "$dir/lib/libwuhu_rust_ffi.a" ;;
    # llvm-strip refuses the import-library members of an MSVC archive ("unsupported object file format"); its CodeView debug sections are about 2% of it.
    *-windows-msvc) ;;
    *) "$TOOLS/llvm-strip" --strip-debug "$dir/lib/libwuhu_rust_ffi.a" ;;
  esac
  case "$target" in *-linux-ohos)
    # compiler_builtins' emutls frees a thread's emulated TLS in the first round of
    # pthread key destructors (it waits a round only on Bionic), so a destructor later
    # in that round, libdispatch's among them, reads freed memory. The OpenHarmony
    # SDK's compiler-rt, which every OHOS link carries, waits a round: it serves
    # __emutls_get_address once this member, which nothing here calls, is gone.
    local emutls
    emutls=$("$OHOS_NDK/llvm/bin/llvm-ar" t "$dir/lib/libwuhu_rust_ffi.a" | grep -- '-emutls\.o$')
    test "$(echo "$emutls" | wc -l)" -eq 1
    symbols defined "$dir/lib/libwuhu_rust_ffi.a" weak > "$WORK/$target.defined"
    "$OHOS_NDK/llvm/bin/llvm-ar" d "$dir/lib/libwuhu_rust_ffi.a" "$emutls"
    test "$(symbols defined "$dir/lib/libwuhu_rust_ffi.a" weak | comm -23 "$WORK/$target.defined" -)" = __emutls_get_address
    if symbols undefined "$dir/lib/libwuhu_rust_ffi.a" | grep -x __emutls_get_address; then exit 1; fi
    ;;
  esac
  cargo "+$RUST" run --locked --release -p uniffi-bindgen -- generate --library "$lib" --no-format --language swift --out-dir "$dir/gen"
  cp "$dir/gen/loroFFI.h" "$dir/include/"
  cp "$IROH_CRATE/include/wuhu_iroh.h" "$dir/include/"
  cp "$NET_CRATE/include/wuhu_net.h" "$dir/include/"
  cp "$CRYPTO_CRATE/include/wuhu_crypto.h" "$dir/include/"

  cd "$dir"
  cmp "$loro/Headers/loroFFI/loroFFI.h" include/loroFFI.h
  cmp "$REF/wuhu_iroh.h" include/wuhu_iroh.h
  cmp "$REF/module.modulemap" "$IROH_CRATE/include/module.modulemap"
  cmp "$REF/net/wuhu_net.h" include/wuhu_net.h
  cmp "$REF/net/module.modulemap" "$NET_CRATE/include/module.modulemap"
  cmp "$REF/crypto/wuhu_crypto.h" include/wuhu_crypto.h
  cmp "$REF/crypto/module.modulemap" "$CRYPTO_CRATE/include/module.modulemap"
  api_symbols "$loro/libloro_swift.a" "$LORO_API" > loro.syms
  sort -u loro.syms "$REF/iroh.syms" "$REF/net.syms" "$REF/crypto.syms" > expected.syms
  api_symbols lib/libwuhu_rust_ffi.a "$LORO_API|$IROH_API|$NET_API|$CRYPTO_API|wuhu_idna" > actual.syms
  comm -23 expected.syms actual.syms > missing.syms
  test ! -s missing.syms
  case "$target" in
    *-linux-gnu | *-linux-musl | *-linux-ohos) grep -x wuhu_idna actual.syms ;;
    *) if grep -x wuhu_idna actual.syms; then exit 1; fi ;;
  esac
  test "$("$NM" -g --quiet lib/libwuhu_rust_ffi.a | tr -d '\r' | grep -c ' T _\{0,1\}rust_eh_personality$')" -eq 1
  local note=
  case "$target" in *-linux-ohos)
    note=" Its compiler_builtins \`emutls.o\` member is removed: it defined nothing else, and the library neither defines nor calls \`__emutls_get_address\`, which the OpenHarmony SDK's compiler-rt serves to the link."
    ;;
  esac
  case "$target" in *-linux-musl)
    # Against the musl and unwinder rustup ships for the target. A weak definition
    # yields to libc's (compiler_builtins' copies of libm are such); no other may meet one.
    symbols defined "$RUSTLIB/$target/lib/self-contained/libc.a" weak > libc.syms
    symbols defined "$RUSTLIB/$target/lib/self-contained/libunwind.a" weak >> libc.syms
    sort -u -o libc.syms libc.syms
    for name in malloc free memcpy __libc_start_main _Unwind_Resume; do grep -x "$name" libc.syms; done
    symbols defined lib/libwuhu_rust_ffi.a | comm -12 - libc.syms > libc-inside.syms
    test ! -s libc-inside.syms
    symbols defined lib/libwuhu_rust_ffi.a weak > defined.syms
    symbols undefined lib/libwuhu_rust_ffi.a | comm -23 - defined.syms | comm -23 - libc.syms > unresolved.syms
    test ! -s unresolved.syms
    note=" It defines nothing that musl or the unwinder defines ($(wc -l < libc.syms | tr -d ' ') symbols) but $(comm -12 defined.syms libc.syms | wc -l | tr -d ' ') weak copies of libm functions, and all it leaves undefined is theirs."
    ;;
  esac
  if [ "$target" = aarch64-unknown-linux-musl ]; then
    "$TOOLS/llvm-objdump" -d --no-show-raw-insn lib/libwuhu_rust_ffi.a | perl -ne '
      $f = $1 if /^[0-9a-f]+ <(.+)>:/;
      next unless /^\s*[0-9a-f]+:\s+(ldadd|ldclr|ldeor|ldset|ld[su]max|ld[su]min|swp|casp?|st(add|clr|eor|set|[su]max|[su]min))[a-z]*\s/;
      if ($f =~ /^__aarch64_(cas|ldadd|ldclr|ldeor|ldset|swp)\d+_/) { $guarded++ } else { $bare++; print STDERR "LSE in $f\n" }
      END { print $guarded + 0, " ", $bare + 0, "\n" }' > lse
    test "$(cut -d' ' -f2 lse)" -eq 0
    note="$note Its $(cut -d' ' -f1 lse) LSE instructions are all inside \`__aarch64_*\` helpers."
  fi
  echo "- \`$target\`: \`libwuhu_rust_ffi.a\` sha256 \`$(sha256 lib/libwuhu_rust_ffi.a | cut -d' ' -f1)\`, $(wc -l < actual.syms | tr -d ' ') C API symbols, covering all $(wc -l < loro.syms | tr -d ' ') of \`$(loro_slice "$target")/libloro_swift.a\`, all $(wc -l < "$REF/iroh.syms" | tr -d ' ') \`wi_\` functions, all $(wc -l < "$REF/net.syms" | tr -d ' ') \`wn_\` functions and all $(wc -l < "$REF/crypto.syms" | tr -d ' ') \`wc_\` functions; \`loroFFI.h\` is byte-identical to that slice's, \`wuhu_iroh.h\`, \`wuhu_net.h\` and \`wuhu_crypto.h\` to their crates'.$note A binary linking it links \`$native\` (rustc's native-static-libs)." >> "$WORK/provenance.md"
)
for target in $TARGETS; do slice "$target"; done

DIST="$WORK/dist"
mkdir -p "$DIST/recipe"
cd "$SRC"
cp ../LICENSE-loro "$DIST/LICENSE-loro"
cp -R build.sh Cargo.toml Cargo.lock .cargo patches src uniffi-bindgen WuhuURLIDNA.h LICENSE-url-idna "$DIST/recipe/"
cp PROVENANCE.md "$DIST/PROVENANCE.md"
# macOS's bash 3.2 cannot parse a case inside a quoted command substitution.
case "$KIND" in
  apple) TOOLCHAIN=", \`$(xcodebuild -version | tr '\n' ' ' | sed 's/ $//')\`; deployment targets macOS $MACOS, iOS $IOS, visionOS $XROS" ;;
  android) TOOLCHAIN=", Android NDK $(sed -n 's/^Pkg.Revision *= *//p' "$ANDROID_NDK/source.properties"), API $ANDROID_API" ;;
  ohos) TOOLCHAIN=", OpenHarmony SDK native $(jq -r '.version + " (API " + .apiVersion + ")"' "$OHOS_NDK/oh-uni-package.json")" ;;
  windows) TOOLCHAIN=", MSVC with the dynamic CRT" ;;
  musl) TOOLCHAIN=", zig $ZIG (sha256 \`$ZIG_SHA\`) for C and assembly" ;;
  *) TOOLCHAIN= ;;
esac
{
  echo
  echo "## This build"
  echo
  echo "- \`$(uname -srm)\`, \`$(rustc "+$RUST" -V)\`$TOOLCHAIN."
  echo "- \`Cargo.lock\` sha256 \`$(sha256 Cargo.lock | cut -d' ' -f1)\`."
  while read -r crate version sha; do
    echo "- \`$crate\` $version: the crates.io \`.crate\` of sha256 \`$sha\` with \`patches/$crate-$version.patch\` (sha256 \`$(sha256 "patches/$crate-$version.patch" | cut -d' ' -f1)\`)."
  done <<< "$PATCHED"
  echo "- References: loro-swift $LORO's \`loroFFI.xcframework.zip\` (sha256 \`$XCFRAMEWORK_SHA\`); \`iroh/include/wuhu_iroh.h\` of wuhu-labs/wuhu-upstreams at \`$IROH_COMMIT\`; \`net/include/wuhu_net.h\` of wuhu-labs/wuhu-upstreams at \`$NET_COMMIT\`; \`crypto/include/wuhu_crypto.h\` of wuhu-labs/wuhu-upstreams at \`$CRYPTO_COMMIT\`."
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
  musl)
    BUNDLE="$WORK/wuhu-rust-ffi.artifactbundle"
    mv "$DIST" "$BUNDLE"
    cp -R "$WORK/x86_64-unknown-linux-musl/include" "$BUNDLE/"
    cmp "$WORK/aarch64-unknown-linux-musl/include/loroFFI.h" "$BUNDLE/include/loroFFI.h"
    cp WuhuURLIDNA.h "$BUNDLE/include/"
    cp LICENSE-url-idna "$BUNDLE/"
    echo "- Linux URL IDNA: \`include/WuhuURLIDNA.h\` sha256 \`$(sha256 WuhuURLIDNA.h | cut -d' ' -f1)\`, global text symbol \`wuhu_idna\`, notice \`LICENSE-url-idna\`." >> "$BUNDLE/PROVENANCE.md"
    # One map for the one header directory; loro-swift's names Darwin's modules, which Linux lacks.
    {
      grep -v '^ *use ' "$REF/loroFFI.xcframework/$(loro_slice x86_64-unknown-linux-musl)/Headers/loroFFI/module.modulemap"
      cat "$REF/module.modulemap" "$REF/net/module.modulemap" "$REF/crypto/module.modulemap"
      printf 'module WuhuURLIDNA {\n    header "WuhuURLIDNA.h"\n    export *\n}\n'
    } > "$BUNDLE/include/module.modulemap"
    test "$(grep -c '^module ' "$BUNDLE/include/module.modulemap")" -eq 5
    VARIANTS=
    for target in $TARGETS; do
      triple="${target%%-*}-swift-linux-musl"
      mkdir "$BUNDLE/$triple"
      cp "$WORK/$target/lib/libwuhu_rust_ffi.a" "$BUNDLE/$triple/"
      VARIANTS="$VARIANTS${VARIANTS:+,}{\"path\":\"$triple/libwuhu_rust_ffi.a\",\"supportedTriples\":[\"$triple\"],\"staticLibraryMetadata\":{\"headerPaths\":[\"include\"],\"moduleMapPath\":\"include/module.modulemap\"}}"
    done
    echo "{\"schemaVersion\":\"1.0\",\"artifacts\":{\"WuhuRustFFI\":{\"type\":\"staticLibrary\",\"version\":\"${NAME#wuhu-rust-ffi-}\",\"variants\":[$VARIANTS]}}}" | jq . > "$BUNDLE/info.json"
    (cd "$WORK" && zip -qry "$OUT/$NAME-linux-musl.artifactbundle.zip" wuhu-rust-ffi.artifactbundle)
    ;;
  linux-arm64 | android | ohos | windows)
    mkdir -p "$DIST/lib"
    first=${TARGETS%% *}
    cp -R "$WORK/$first/include" "$DIST/"
    for target in $TARGETS; do
      diff -r "$WORK/$first/include" "$WORK/$target/include"
      if [ "$KIND" = linux-arm64 ]; then
        cp "$WORK/$target/lib/libwuhu_rust_ffi.a" "$DIST/lib/"
      else
        cp -R "$WORK/$target/lib" "$DIST/lib/$target"
      fi
    done
    case "$KIND" in
      linux-arm64 | ohos)
        cp WuhuURLIDNA.h "$DIST/include/"
        cp LICENSE-url-idna "$DIST/"
        echo "- URL IDNA (target_os linux): \`include/WuhuURLIDNA.h\` sha256 \`$(sha256 WuhuURLIDNA.h | cut -d' ' -f1)\`, global text symbol \`wuhu_idna\`, notice \`LICENSE-url-idna\`." >> "$DIST/PROVENANCE.md"
        ;;
    esac
    mv "$DIST" "$WORK/wuhu-rust-ffi"
    case "$KIND" in
      linux-arm64) tar czf "$OUT/$NAME-aarch64-linux-gnu.tar.gz" -C "$WORK" wuhu-rust-ffi ;;
      *) tar czf "$OUT/$NAME-$KIND.tar.gz" -C "$WORK" wuhu-rust-ffi ;;
    esac
    ;;
  apple)
    LIBRARIES=()
    for target in $TARGETS; do
      headers="$WORK/$target/Headers"
      mkdir -p "$headers/loroFFI" "$headers/CIroh" "$headers/CWuhuNet" "$headers/CWuhuCrypto"
      cp "$WORK/$target/include/loroFFI.h" "$REF/loroFFI.xcframework/$(loro_slice "$target")/Headers/loroFFI/module.modulemap" "$headers/loroFFI/"
      cp "$WORK/$target/include/wuhu_iroh.h" "$REF/module.modulemap" "$headers/CIroh/"
      cp "$WORK/$target/include/wuhu_net.h" "$REF/net/module.modulemap" "$headers/CWuhuNet/"
      cp "$WORK/$target/include/wuhu_crypto.h" "$REF/crypto/module.modulemap" "$headers/CWuhuCrypto/"
      LIBRARIES+=(-library "$WORK/$target/lib/libwuhu_rust_ffi.a" -headers "$WORK/$target/Headers")
    done
    xcodebuild -create-xcframework "${LIBRARIES[@]}" -output "$DIST/WuhuRustFFI.xcframework"
    (cd "$DIST" && zip -qry "$OUT/$NAME-apple.xcframework.zip" .)
    ;;
esac
sha256 "$OUT"/*
