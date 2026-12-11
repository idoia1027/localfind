#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/tests build/modules
sources=(Sources/{Database,SearchTerms,Content,MacSearch,State,FileDates}.swift)
for check in Tests/*.swift; do
    out="build/tests/$(basename "$check" .swift)"
    xcrun swiftc -swift-version 5 -O -module-cache-path build/modules "${sources[@]}" "$check" -o "$out"
    "$out"
done
