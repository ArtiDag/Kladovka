#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/work .build/module-cache/menu-icon
work=$(mktemp -d "$PWD/.build/work/menu-icon.XXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -module-cache-path "$PWD/.build/module-cache/menu-icon" -parse-as-library \
  Sources/NotchHub/MenuBarBrandIcon.swift Tests/RenderMenuBarIcon.swift -o "$work/render"
"$work/render"
