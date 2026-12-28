#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/work .build/module-cache/audit
work=$(mktemp -d "$PWD/.build/work/audit.XXXXXX")
trap 'rm -rf "$work"' EXIT
sources=()
for source in Sources/NotchHub/*.swift; do
  [[ "$source" == "Sources/NotchHub/App.swift" ]] || sources+=("$source")
done
if ! swiftc -module-cache-path "$PWD/.build/module-cache/audit" -parse-as-library "${sources[@]}" \
  Tests/TestSettings.swift Tests/AppAuditChecks.swift Tests/RegressionChecks.swift Tests/AuditPlaybackChecks.swift Tests/WheelRegressionChecks.swift Tests/AuditDataChecks.swift Tests/AuditRecordingChecks.swift Tests/AuditUXChecks.swift Tests/AuditLockChecks.swift Tests/ReviewFixChecks.swift -o "$work/app-audit" 2>"$work/compiler.log"; then
  cat "$work/compiler.log"
  exit 1
fi
"$work/app-audit" -AppleLanguages "(ru, en)" -AppleLocale ru_RU
