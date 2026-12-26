#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p bin
# Arch's Ghostty package can ship a stale .pc file. Prefer a local SDK if present.
sdk=${VT_PREFIX:-"$PWD/bin/vt-deps/usr"}
if [ -f "$sdk/include/ghostty/vt.h" ]; then
    set -- -I"$sdk/include" -L"$sdk/lib" -Wl,--disable-new-dtags,-rpath,"$sdk/lib" -lghostty-vt
else
    pkg-config --atleast-version=1.1.0 libghostty-vt || {
        echo 'Need libghostty-vt 1.1 or later (or set VT_PREFIX to its prefix)' >&2
        exit 1
    }
    set -- $(pkg-config --cflags --libs libghostty-vt)
fi
"${CC:-cc}" -std=c11 -O3 -Wall -Wextra terminal/main.c -o bin/swen-terminal "$@" -lutil
