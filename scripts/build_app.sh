#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-debug}"
APP_NAME="WindowGear"
APP_BUNDLE="${ROOT_DIR}/build/${APP_NAME}.app"

cd "${ROOT_DIR}"

echo "==> Building ${APP_NAME} (${CONFIG})..."
swift build -c "${CONFIG}"
BIN_PATH="$(swift build -c "${CONFIG}" --show-bin-path)/${APP_NAME}"

echo "==> Packaging ${APP_BUNDLE}..."
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

cp -f "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp -f "${ROOT_DIR}/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
    cp -f "${ROOT_DIR}/Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

# Prefer a valid Apple Development identity so macOS TCC Accessibility authorization persists across rebuilds.
SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/ {print $2; exit}')"
if [[ -n "${SIGN_IDENTITY}" ]]; then
    echo "==> Code signing with identity: ${SIGN_IDENTITY}"
    codesign --force --deep --sign "${SIGN_IDENTITY}" --identifier "com.sunshow.windowgear" "${APP_BUNDLE}"
else
    echo "==> Code signing ad-hoc..."
    codesign --force --deep --sign - --identifier "com.sunshow.windowgear" "${APP_BUNDLE}"
fi

touch "${APP_BUNDLE}"
echo "==> Done: ${APP_BUNDLE}"
