#!/bin/bash
# Copies the part of whisper.cpp that Windows and Linux compile (#511): Whisper and ggml into the
# CWhisper target, ggml's processor backend into CWhisperCPU, which alone is compiled for AVX2.
# Neither the graphics backends, nor the examples, nor the processors Polyvibe does not run on. The
# files are copied as they are: nothing is patched.
#
# Usage: update-whisper.sh <checkout of https://github.com/ggml-org/whisper.cpp at a release>
set -euo pipefail
checkout=$(cd "$1" && pwd)
sources=$(cd "$(dirname "$0")/../Packages/VibeManagerKit/Sources" && pwd)
vendor="$sources/CWhisper/vendor"
processor="$sources/CWhisperCPU/vendor"
rm -rf "$vendor" "$processor"
mkdir -p "$vendor"/{include,src} "$vendor"/ggml/{include,src} "$processor"
cp "$checkout/LICENSE" "$vendor/"
cp "$checkout/LICENSE" "$processor/"
cp "$checkout/include/whisper.h" "$vendor/include/"
cp "$checkout"/src/whisper{.cpp,-arch.h,-logging.h} "$vendor/src/"
# Included whatever the build is; empty functions outside the Mac.
mkdir "$vendor/src/aneforge"
cp "$checkout"/src/aneforge/whisper-aneforge.{cpp,h} "$vendor/src/aneforge/"
for name in ggml ggml-alloc ggml-backend ggml-cpp ggml-cpu ggml-opt gguf; do
  cp "$checkout/ggml/include/$name.h" "$vendor/ggml/include/"
done
from="$checkout/ggml/src" to="$vendor/ggml/src"
cp "$from"/{ggml.c,ggml.cpp,ggml-alloc.c,ggml-backend.cpp,ggml-backend-meta.cpp} "$to/"
cp "$from"/{ggml-backend-reg.cpp,ggml-backend-dl.cpp,ggml-opt.cpp,ggml-threading.cpp} "$to/"
cp "$from"/{ggml-quants.c,gguf.cpp} "$from"/ggml-{backend-dl,backend-impl,common,feats}.h "$to/"
cp "$from"/ggml-{impl,quants,threading}.h "$to/"
mkdir "$processor/ggml-cpu"
cp "$from"/ggml-cpu/*.{c,cpp,h} "$processor/ggml-cpu/"
for folder in amx tiled llamafile arch/x86; do
  mkdir -p "$processor/ggml-cpu/$folder"
  cp "$from/ggml-cpu/$folder"/* "$processor/ggml-cpu/$folder/"
done
# For a build of ggml in several libraries, chosen at run time: not Polyvibe's.
rm "$processor/ggml-cpu/arch/x86/cpu-feats.cpp"
# What CMake generates.
version=$(grep -E '^set\(GGML_VERSION_(MAJOR|MINOR|PATCH) ' "$checkout/ggml/CMakeLists.txt" \
  | tr -dc '0-9\n' | paste -sd. -)
commit=$(git -C "$checkout" rev-parse HEAD)
printf '#pragma once\n\n#define GGML_VERSION "%s"\n#define GGML_COMMIT  "%s"\n' \
  "$version" "${commit:0:8}" >"$to/ggml-version.h"
echo "$commit" >"$vendor/COMMIT"
du -sh "$vendor" "$processor"
