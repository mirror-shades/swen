#!/bin/sh
# Give this terminal its own Swen instance so the font override stays local.
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
dir=$(mktemp -d)
export SWEN_SOCKET="$dir/swen"
FONTCONFIG_FILE="$root/terminal/fonts.conf" \
    "$root/bin/swen" run "$root/terminal/desktop.swen" &
pid=$!
cleanup() {
    kill "$pid" 2>/dev/null || true
    wait "$pid" || true
    rmdir "$dir" || true
}
trap cleanup EXIT
i=0
while [ ! -S "$SWEN_SOCKET" ]; do
    if ! kill -0 "$pid" 2>/dev/null || [ "$i" -ge 500 ]; then
        echo 'Failed to start Swen' >&2
        exit 1
    fi
    sleep .01
    i=$((i+1))
done
"$root/bin/swen-terminal" "$@"
