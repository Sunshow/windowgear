#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-debug}"
RAW_VERSION="${2:-0.2.0}"
VERSION="${RAW_VERSION#v}"
APP_NAME="WindowGear"
APP_BUNDLE="${APP_BUNDLE_OUT:-${ROOT_DIR}/build/${APP_NAME}.app}"

cd "${ROOT_DIR}"

echo "==> Building ${APP_NAME} (${CONFIG}, v${VERSION})..."
swift build -c "${CONFIG}"
BIN_PATH="$(swift build -c "${CONFIG}" --show-bin-path)/${APP_NAME}"

echo "==> Packaging ${APP_BUNDLE}..."
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

cp -f "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp -f "${ROOT_DIR}/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${APP_BUNDLE}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${VERSION}" "${APP_BUNDLE}/Contents/Info.plist"

if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
    cp -f "${ROOT_DIR}/Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

AUTO_DETECT_DEV_CERT=1 CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-}" \
    bash "${ROOT_DIR}/build/darwin/sign_app.sh" "${APP_BUNDLE}"

touch "${APP_BUNDLE}"
echo "==> Done: ${APP_BUNDLE}"
