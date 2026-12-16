#!/bin/bash
# Charon — construit Charon.app (SwiftUI natif) avec les seuls Command Line Tools.
#   bash build_app.sh            → build/Charon.app
#   bash build_app.sh --install  → copie aussi dans ~/Applications
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD="${BUILD_DIR:-$HERE/build}"
APP="$BUILD/Charon.app"
VERSION="1.0.0"

echo "▸ compilation release (arm64 + x86_64)"
# Deux compilations puis lipo : pour viser macOS 12, Swift lie une bibliothèque
# de compatibilité (libswiftCompatibility56) que les Command Line Tools récents
# ne livrent plus qu'en arm64. La part Intel s'en passe : Charon n'utilise ni
# async/await ni la concurrence Swift, que cette bibliothèque rétro-porte surtout.
ARMFLAGS=(--arch arm64 --scratch-path "$HERE/.build/arm64")
swift build -c release --package-path "$HERE" "${ARMFLAGS[@]}" --product Charon
ARM="$(swift build -c release --package-path "$HERE" "${ARMFLAGS[@]}" --show-bin-path)/Charon"
X86FLAGS=(--arch x86_64 --scratch-path "$HERE/.build/x86_64" -Xswiftc -runtime-compatibility-version -Xswiftc none)
swift build -c release --package-path "$HERE" "${X86FLAGS[@]}" --product Charon
X86="$(swift build -c release --package-path "$HERE" "${X86FLAGS[@]}" --show-bin-path)/Charon"
BIN="$BUILD/Charon-universel"
mkdir -p "$BUILD"
lipo -create "$ARM" "$X86" -output "$BIN"

echo "▸ bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Charon"

echo "▸ icône, police, licences"
ASSETS="$HERE/../charon/assets"         # partagés avec la version Python
cp "$ASSETS/icon/icon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ASSETS/fonts/DotGothic16-Regular.ttf" "$ASSETS/fonts/OFL.txt" "$APP/Contents/Resources/"
cp "$HERE/../LICENSE" "$HERE/../LICENSES/Apache-2.0.txt" "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Charon</string>
    <key>CFBundleDisplayName</key><string>Charon</string>
    <key>CFBundleExecutable</key><string>Charon</string>
    <key>CFBundleIdentifier</key><string>com.robotariis.charon</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>12.3</string>
    <key>CFBundleDocumentTypes</key>
    <array><dict>
        <key>CFBundleTypeName</key><string>SysEx MIDI</string>
        <key>CFBundleTypeExtensions</key><array><string>syx</string></array>
        <key>CFBundleTypeRole</key><string>Viewer</string>
        <key>LSHandlerRank</key><string>Alternate</string>
    </dict></array>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>Robōtariis</string>
</dict>
</plist>
PLIST

echo "▸ signature ad-hoc"
codesign --force --deep --sign - "$APP" >/dev/null

if [[ "${1:-}" == "--install" ]]; then
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/Charon.app"
    cp -R "$APP" "$HOME/Applications/"
    echo "✓ installé : ~/Applications/Charon.app"
fi
echo "✓ $APP"
