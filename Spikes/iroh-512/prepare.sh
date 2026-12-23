#!/usr/bin/env bash
# prepare.sh <version> <release|source> <linux-x86_64|windows-x86_64|darwin-aarch64|linux-aarch64>
# `release` : la bibliothèque publiée par n0 ; `source` : compilée ici depuis l'étiquette.
set -euo pipefail
expand() { "$(command -v python3 || command -v python)" -c "import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$1" "$2"; }
version=$1 mode=$2 target=$3
cd "$(dirname "$0")"
rm -rf .deps lib Sources/IrohLib Sources/Iroh/include
mkdir -p .deps lib Sources/IrohLib Sources/Iroh/include
base=https://github.com/n0-computer/iroh-ffi
git -c core.longpaths=true clone -q --depth 1 --branch "v$version" $base .deps/src
cp .deps/src/IrohLib/Sources/IrohLib/IrohLib.swift Sources/IrohLib/
curl -fsSL -o .deps/x.zip $base/releases/download/v$version/IrohLib.xcframework.zip
expand .deps/x.zip .deps/x
cp "$(find .deps/x -path '*macos*' -name iroh_ffiFFI.h | head -1)" Sources/Iroh/include/
printf 'module Iroh {\n  header "iroh_ffiFFI.h"\n  export *\n}\n' > Sources/Iroh/include/module.modulemap
if [ "$mode" = release ]; then
  case $target in
    windows*) curl -fsSL -o .deps/l.zip $base/releases/download/v$version/libiroh-$target.zip
      expand .deps/l.zip lib ;;
    *) curl -fsSL $base/releases/download/v$version/libiroh-$target.tar.gz | tar xz -C lib ;;
  esac
else
  (cd .deps/src && cargo build --release --lib -p iroh-ffi --locked)
  case $target in
    windows*) cp .deps/src/target/release/iroh_ffi.lib lib/iroh.lib ;;
    *) cp .deps/src/target/release/libiroh_ffi.a lib/libiroh.a ;;
  esac
fi
find lib -type f -exec ls -l {} +
