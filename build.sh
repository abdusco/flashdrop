#!/usr/bin/env bash
set -euo pipefail

APP_NAME="FlashDrop"
BUNDLE_ID="dev.abdus.apps.flashdrop"
VERSION="${VERSION:-0.1.0}"
BUILD_DIR="build"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

echo "Building ${APP_NAME} v${VERSION}..."

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

SWIFT_SOURCES=(
  Sources/Core/Models.swift
  Sources/Core/SRSEngine.swift
  Sources/Core/ReviewStore.swift
  Sources/Storage/SQLiteReviewStore.swift
  Sources/Server/LocalHTTPServer.swift
  Sources/UI/HotkeyManager.swift
  Sources/UI/SettingsWindowController.swift
  Sources/UI/FlashcardPillView.swift
  Sources/UI/FloatingPanelController.swift
  Sources/UI/AppController.swift
  Sources/main.swift
)

swiftc \
  -O \
  -parse-as-library \
  -target "$(uname -m)-apple-macosx14.0" \
  -framework AppKit \
  -framework SwiftUI \
  -framework Network \
  -framework Carbon \
  -lsqlite3 \
  "${SWIFT_SOURCES[@]}" \
  -o "${MACOS_DIR}/${APP_NAME}"

cp -R Resources/web "${RESOURCES_DIR}/web"

cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
EOF

if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "${APP_BUNDLE}" >/dev/null 2>&1 || true
fi

echo "Built ${APP_BUNDLE} (v${VERSION})"

if [[ "${1:-}" == "run" ]]; then
  open "${APP_BUNDLE}"
fi
