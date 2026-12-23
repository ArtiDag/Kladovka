#!/bin/bash
# Standalone integration checks: works with Command Line Tools, without XCTest/Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/work .build/module-cache/pdf
work=$(mktemp -d "$PWD/.build/work/pdf.XXXXXX")
trap 'rm -rf "$work"' EXIT
sources=()
for source in Sources/NotchHub/*.swift; do
  [[ "$source" == "Sources/NotchHub/App.swift" ]] || sources+=("$source")
done
swiftc -module-cache-path "$PWD/.build/module-cache/pdf" -parse-as-library "${sources[@]}" \
  Tests/NotchHubTests/PDFConversionTests.swift -o "$work/pdf-checks"
"$work/pdf-checks"
