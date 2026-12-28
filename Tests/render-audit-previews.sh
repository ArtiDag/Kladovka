#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/work .build/module-cache/preview
work=$(mktemp -d "$PWD/.build/work/preview.XXXXXX")
trap 'rm -rf "$work"' EXIT
sources=()
for source in Sources/NotchHub/*.swift; do
  [[ "$source" == "Sources/NotchHub/App.swift" ]] || sources+=("$source")
done
if ! swiftc -module-cache-path "$PWD/.build/module-cache/preview" -parse-as-library "${sources[@]}" Tests/TestSettings.swift Tests/AuditPreviews.swift \
  -o "$work/preview" 2>"$work/compiler.log"; then
  cat "$work/compiler.log"
  exit 1
fi
if [[ "${1:-}" == "--build-settings-app" || "${1:-}" == "--build-settings-app-and-render" ]]; then
  app="$PWD/build/Kladovka-Settings-Check.app"
  mkdir -p "$app/Contents/MacOS"
  cp "$work/preview" "$app/Contents/MacOS/SettingsCheck"
  cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>app.notchhub.SettingsCheck</string>
  <key>CFBundleExecutable</key><string>SettingsCheck</string>
  <key>CFBundleName</key><string>Kladovka Settings Check</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST
  codesign --force --sign - "$app"
  echo "Prepared settings check app: $app"
  if [[ "${1:-}" == "--build-settings-app-and-render" ]]; then "$work/preview" "${@:2}"; fi
elif [[ "${1:-}" == "--build-editor-app" ]]; then
  app="$PWD/build/Kladovka-Design-Check.app"
  mkdir -p "$app/Contents/MacOS"
  cp "$work/preview" "$app/Contents/MacOS/DesignCheck"
  cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>app.notchhub.DesignCheck</string>
  <key>CFBundleExecutable</key><string>DesignCheck</string>
  <key>CFBundleName</key><string>Kladovka Design Check</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST
  codesign --force --sign - "$app"
  "$work/preview"
  echo "Prepared editor check app: $app"
else
  "$work/preview" "$@"
fi
