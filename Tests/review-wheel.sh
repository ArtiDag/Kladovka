#!/bin/bash
# Positive wheel regression gate. Compiles the unmodified production sources.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/work .build/module-cache/wheel-review build/wheel-review
work=$(mktemp -d "$PWD/.build/work/wheel-review.XXXXXX")
trap 'rm -rf "$work"' EXIT
sources=()
for source in Sources/NotchHub/*.swift; do
  [[ "$source" == "Sources/NotchHub/App.swift" ]] || sources+=("$source")
done
if ! swiftc -module-cache-path "$PWD/.build/module-cache/wheel-review" -parse-as-library \
  "${sources[@]}" Tests/TestSettings.swift Tests/WheelRegressionChecks.swift Tests/WheelNativePreview.swift Tests/WheelReadOnlyChecks.swift -o "$work/wheel-review" \
  2> build/wheel-review/compiler.log; then
  cat build/wheel-review/compiler.log
  exit 1
fi
if [[ "${1:-}" == "--build-native-app" ]]; then
  app="$PWD/build/Kladovka-Wheel-Check.app"
  mkdir -p "$app/Contents/MacOS"
  cp "$work/wheel-review" "$app/Contents/MacOS/WheelCheck"
  cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>app.notchhub.WheelCheck</string>
  <key>CFBundleExecutable</key><string>WheelCheck</string>
  <key>CFBundleName</key><string>Kladovka Wheel Check</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
  codesign --force --sign - "$app"
  echo "Prepared native wheel check app: $app"
  exit 0
fi
if [[ "${1:-}" == "--interactive" ]]; then
  "$work/wheel-review" --interactive
  exit 0
fi
"$work/wheel-review" "$work/fixtures" > build/wheel-review/results.txt 2>&1
mkdir -p build/audit-previews
cp build/wheel-review/wheel-*.png build/audit-previews/
cp build/wheel-review/results.txt Tests/wheel-review-results.txt
cat build/wheel-review/results.txt
