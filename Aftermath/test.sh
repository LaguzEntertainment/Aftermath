#!/usr/bin/env sh
# Tests every Aftermath package (see test.bat). Run build_deps.sh first:
# Linux and macOS need its .a libraries.
set -e
cd "$(dirname "$0")"
FLAGS="-collection:aftermath=. -vet -strict-style"
for p in par solve mesh spatial remesh graph bitmap bake model model/fbx uv gpu ui; do
	echo "== $p"
	odin test $p $FLAGS -define:ODIN_TEST_LOG_LEVEL=warning || { echo "FAILED: $p"; exit 1; }
done
for p in platform uv/xatlas; do
	echo "== $p (compile only)"
	odin check $p -no-entry-point $FLAGS || { echo "FAILED: $p"; exit 1; }
done
echo "All Aftermath packages passed."
