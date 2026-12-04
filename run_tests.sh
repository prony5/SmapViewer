#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h}"
mkdir -p "$ROOT/.build"
swiftc "$ROOT/Sources/MapDocument.swift" "$ROOT/Tests/main.swift" -o "$ROOT/.build/parser-checks"
"$ROOT/.build/parser-checks"
