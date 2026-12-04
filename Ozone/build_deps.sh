#!/usr/bin/env sh
# Prepares a Linux or macOS build: OzoneUV's C and C++ dependencies (xatlas,
# ufbx, stb_image) are Aftermath's, built as static libraries by
# ../Aftermath/build_deps.sh, which on Linux also builds Odin's vendor:stb
# libraries. build.sh runs it before every build; it only rebuilds what is
# missing or older than its sources ("force" rebuilds everything).
set -e
cd "$(dirname "$0")"
sh ../Aftermath/build_deps.sh "$@"
