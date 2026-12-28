#!/usr/bin/env bash
# Сборка Kladovka.app.   ./build.sh            — собрать в build/
#                        ./build.sh --install  — собрать, положить в /Applications и запустить
set -euo pipefail
cd "$(dirname "$0")"

# Все кэши и промежуточные файлы остаются в папке проекта.
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache/swift"
mkdir -p .build/work
BUILD_WORK="$(mktemp -d "$PWD/.build/work/build.XXXXXX")"
trap 'rm -rf "$BUILD_WORK"' EXIT

if ! command -v swift >/dev/null 2>&1; then
  echo "Нужны инструменты разработчика Apple. Установи командой:  xcode-select --install"
  exit 1
fi

echo "→ Сборка (release)…"
SWIFT_BUILD=(swift build --cache-path "$PWD/.build/cache" --config-path "$PWD/.build/config" --security-path "$PWD/.build/security")
"${SWIFT_BUILD[@]}" -c release --product NotchHub
"${SWIFT_BUILD[@]}" -c release --product MediaRemoteBridge
BIN="$("${SWIFT_BUILD[@]}" -c release --show-bin-path)"

APP="build/Kladovka.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN/NotchHub" "$APP/Contents/MacOS/NotchHub"
cp "$BIN/libMediaRemoteBridge.dylib" "$APP/Contents/Frameworks/"
# Отладочные записи содержат пути к папке сборки; в готовой программе они не нужны (остаются в dSYM).
strip -S "$APP/Contents/MacOS/NotchHub" "$APP/Contents/Frameworks/libMediaRemoteBridge.dylib"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/" || true
cp -R Resources/*.lproj "$APP/Contents/Resources/"   # системные запросы разрешений на русском и английском
cp Resources/ThirdPartyNotices.txt "$APP/Contents/Resources/"
# Bundle the official QPDF binary for the architecture of this local build.
# The checked-in vendor archives keep rebuilds reproducible and offline.
QPDF_ARCH="$(lipo -archs "$BIN/NotchHub")"
case "$QPDF_ARCH" in
  arm64) QPDF_SHA=62e46987a30ea167cbc530ccb22690aec3d8c812ed09979a941bcee92e504b79 ;;
  x86_64) QPDF_SHA=dd3b01f4414d198529bb0f13bba59c2f016a328bb3506695087a96fb80fc1481 ;;
  *) echo "Unsupported architecture for the QPDF helper: $QPDF_ARCH" >&2; exit 1 ;;
esac
QPDF_ZIP="ThirdParty/QPDF/qpdf-12.4.2-bin-macos-$QPDF_ARCH.zip"
printf '%s  %s\n' "$QPDF_SHA" "$QPDF_ZIP" | shasum -a 256 -c
QPDF_DIR="$APP/Contents/Helpers/QPDF"
mkdir -p "$QPDF_DIR/bin" "$QPDF_DIR/lib"
unzip -p "$QPDF_ZIP" bin/qpdf > "$QPDF_DIR/bin/qpdf"
unzip -p "$QPDF_ZIP" lib/libqpdf.30.4.2.dylib > "$QPDF_DIR/lib/libqpdf.30.dylib"
cp ThirdParty/QPDF/LICENSE.txt "$APP/Contents/Resources/QPDF-LICENSE.txt"
cp ThirdParty/QPDF/libjpeg-turbo-LICENSE.md ThirdParty/QPDF/libjpeg-turbo-README.ijg "$APP/Contents/Resources/"

# Нормализация прав: исходные файлы бывают 600, а mktemp — каталоги 700;
# pkg тогда ставит приложение с этими правами, macOS считает bundle «повреждённым» и не открывает его.
find "$APP" -type d -exec chmod 755 {} +
find "$APP" -type f -exec chmod 644 {} +
chmod 755 "$APP/Contents/MacOS/NotchHub" "$APP/Contents/Frameworks/libMediaRemoteBridge.dylib" \
  "$QPDF_DIR/bin/qpdf" "$QPDF_DIR/lib/libqpdf.30.dylib"

# Never weaken the designated requirement to a bundle identifier alone.
# With a certificate, codesign binds identity to its signer; local ad-hoc builds
# retain the default hash-bound requirement and may need renewed macOS permissions.
# Supply a certificate already installed in Keychain, e.g. Developer ID Application.
SIGN_IDENTITY="${KLADOVKA_SIGN_IDENTITY:--}"
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp "$QPDF_DIR/lib/libqpdf.30.dylib"
  codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp "$QPDF_DIR/bin/qpdf"
  codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp "$APP/Contents/Frameworks/libMediaRemoteBridge.dylib"
  codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp --entitlements Resources/Kladovka.entitlements "$APP"
else
  codesign --force --sign - "$QPDF_DIR/lib/libqpdf.30.dylib"
  codesign --force --sign - "$QPDF_DIR/bin/qpdf"
  codesign --force --sign - "$APP/Contents/Frameworks/libMediaRemoteBridge.dylib"
  # Защищённый режим нужен и без сертификата: иначе чужая программа может подсунуть Кладовке свой код
  # и получить выданные ей доступы — к календарю, «Почте», диску.
  codesign --force --sign - --options runtime --entitlements Resources/Kladovka.entitlements "$APP"
fi
codesign --verify --deep --strict "$APP"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "→ Локальная ad-hoc подпись: после установки macOS может запросить разрешения повторно."
fi
# dSYM — чтобы краш-репорты можно было символизировать (без неё в .ips пустые адреса)
rm -rf build/Kladovka.dSYM
xcrun dsymutil "$BIN/NotchHub" -o build/Kladovka.dSYM >/dev/null 2>&1 || true
echo "✓ Готово: $APP (dSYM: build/Kladovka.dSYM)"

# ./build.sh --dmg — установщик для общего доступа: dist/Kladovka.dmg (приложение + ярлык «Программы»).
if [[ "${1:-}" == "--dmg" ]]; then
  STAGE="$BUILD_WORK/dmg"
  mkdir -p "$STAGE"
  ditto --norsrc --noextattr "$APP" "$STAGE/Kladovka.app"     # без служебных атрибутов файлов
  ln -s /Applications "$STAGE/Программы"
  mkdir -p dist
  rm -f dist/Kladovka.dmg
  hdiutil create -volname "Kladovka" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov dist/Kladovka.dmg >/dev/null
  rm -rf "$STAGE"
  echo "✓ Установщик: dist/Kladovka.dmg"
fi

# ./build.sh --pkg — пакет установщика с номером версии в имени.
if [[ "${1:-}" == "--pkg" ]]; then
  PKG_VERSION="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
  PKG_PATH="dist/Kladovka-${PKG_VERSION}.pkg"
  ROOT="$BUILD_WORK/root"; WORK="$BUILD_WORK/package"
  mkdir -p "$ROOT" "$WORK"
  mkdir -p "$ROOT/Applications"
  ditto --norsrc --noextattr "$APP" "$ROOT/Applications/Kladovka.app"
  # Ставим ровно в /Applications: без «переезда» в найденную где-то копию с тем же bundle id.
  COPYFILE_DISABLE=1 pkgbuild --analyze --root "$ROOT" "$WORK/components.plist" >/dev/null
  plutil -replace 0.BundleIsRelocatable -bool NO "$WORK/components.plist"
  # Иначе Installer молча пропускает приложение, если уже стоит версия с большим номером.
  plutil -replace 0.BundleIsVersionChecked -bool NO "$WORK/components.plist"
  # Скрипт после установки: закрыть старую версию и открыть новую.
  mkdir "$WORK/scripts"
  cat Resources/Installer/postinstall > "$WORK/scripts/postinstall"
  chmod 755 "$WORK/scripts/postinstall"
  COPYFILE_DISABLE=1 pkgbuild --root "$ROOT" --component-plist "$WORK/components.plist" --scripts "$WORK/scripts" \
    --identifier app.notchhub.NotchHub.pkg --version "$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)" \
    --install-location / "$WORK/NotchHub-component.pkg" >/dev/null
  productbuild --package "$WORK/NotchHub-component.pkg" "$WORK/raw.pkg" >/dev/null

  # pkgbuild кладёт системную метку com.apple.provenance отдельными «._»-файлами.
  # Пересобираем содержимое через cpio (меток не сохраняет) с владельцем root:admin
  # и полным списком файлов (права + контрольные суммы), затем сворачиваем пакет обратно.
  pkgutil --expand "$WORK/raw.pkg" "$WORK/exp"
  C="$WORK/exp/NotchHub-component.pkg"
  find "$C/Scripts" -name "._*" -delete
  (cd "$ROOT" && find . | cpio -o --format odc -R 0:80 2>/dev/null | gzip -9 -n) > "$C/Payload"
  (cd "$ROOT" && find . | sort | while IFS= read -r p; do
     m=$(stat -f "%p" "$p")
     if [ -d "$p" ]; then printf '%s\t%s\t0/80\n' "$p" "$m"
     else set -- $(cksum "$p"); printf '%s\t%s\t0/80\t%s\t%s\n' "$p" "$m" "$2" "$1"; fi
   done) > "$WORK/bomlist"
  mkbom -i "$WORK/bomlist" "$C/Bom"
  N=$(wc -l < "$WORK/bomlist" | tr -d ' '); KB=$(du -sk "$ROOT" | awk '{print $1}')
  sed -i '' -E "s/numberOfFiles=\"[0-9]+\"/numberOfFiles=\"$N\"/; s/installKBytes=\"[0-9]+\"/installKBytes=\"$KB\"/" "$C/PackageInfo"

  mkdir -p dist
  if [[ -e "$PKG_PATH" && "${KLADOVKA_REPLACE_PKG:-}" != 1 ]]; then
    echo "Установщик $PKG_PATH уже есть. Подними версию в Resources/Info.plist или убери старый файл." >&2
    exit 1
  fi
  rm -f "$PKG_PATH"
  pkgutil --flatten "$WORK/exp" "$PKG_PATH"
  if [[ -n "${KLADOVKA_INSTALLER_IDENTITY:-}" ]]; then
    productsign --sign "$KLADOVKA_INSTALLER_IDENTITY" "$PKG_PATH" "$WORK/signed.pkg"
    mv "$WORK/signed.pkg" "$PKG_PATH"
    pkgutil --check-signature "$PKG_PATH"
  fi
  if [[ -n "${KLADOVKA_NOTARY_PROFILE:-}" ]]; then
    if [[ "$SIGN_IDENTITY" == "-" || -z "${KLADOVKA_INSTALLER_IDENTITY:-}" ]]; then
      echo "Нотарификация требует KLADOVKA_SIGN_IDENTITY и KLADOVKA_INSTALLER_IDENTITY." >&2
      exit 1
    fi
    xcrun notarytool submit "$PKG_PATH" --keychain-profile "$KLADOVKA_NOTARY_PROFILE" --wait
    xcrun stapler staple "$PKG_PATH"
  fi
  rm -rf "$ROOT" "$WORK"
  echo "✓ Установщик: $PKG_PATH"
fi

if [[ "${1:-}" == "--install" ]]; then
  pkill -x NotchHub 2>/dev/null || true
  rm -rf "/Applications/Kladovka.app"
  cp -R "$APP" /Applications/
  open "/Applications/Kladovka.app"
  echo "✓ Установлено в /Applications и запущено"
fi
