#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == --self-test ]]; then
    d=$(mktemp -d)
    trap 'rm -rf "$d"' EXIT
    mkdir -p "$d/Products/Phleet.app/Resources"
    ln -s "$d/Products/Phleet.app" "$d/Phleet.app"
    "$0" "$d/Phleet.app"
    if "$0" "$d/missing.app" 2>/dev/null; then exit 1; fi
    for name in en.tzf en.tzf.gz kk-ky.tzf en-ru-uk.tzf.gz silero_vad.onnx tinylid.bin.gz; do
        touch "$d/Phleet.app/Resources/$name"
        if "$0" "$d/Phleet.app" 2>/dev/null; then echo "Missed $name" >&2; exit 1; fi
        rm "$d/Phleet.app/Resources/$name"
    done
    echo "Speech model archive checks passed"
    exit 0
fi
app=${1:?Expected path to Phleet.app}
test -d "$app"
models=$(find -H "$app" -type f \( -iname '*.tzf*' -o -iname '*.onnx*' -o -iname 'tinylid.bin*' \))
if [[ -n "$models" ]]; then
    echo "Unexpected bundled speech models: $models" >&2
    exit 1
fi
