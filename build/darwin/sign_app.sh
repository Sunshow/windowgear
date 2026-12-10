#!/usr/bin/env bash
set -euo pipefail

APP_BUNDLE="${1:-}"
if [[ -z "$APP_BUNDLE" || ! -d "$APP_BUNDLE" ]]; then
  echo "Usage: $0 <path/to/App.app>" >&2
  exit 2
fi

BUNDLE_ID="${BUNDLE_IDENTIFIER:-com.sunshow.windowgear}"

_CLI_IDENTITY="${CODESIGN_IDENTITY:-}"
if [[ -f ".env.signing" ]]; then
  # shellcheck disable=SC1091
  source ".env.signing"
fi

IDENTITY="${_CLI_IDENTITY:-${CODESIGN_IDENTITY:-}}"

# For local dev builds (when AUTO_DETECT_DEV_CERT=1 and no explicit identity was given),
# prefer a local Apple Development certificate so macOS TCC Accessibility approval persists across rebuilds.
if [[ -z "$IDENTITY" && "${AUTO_DETECT_DEV_CERT:-0}" == "1" ]]; then
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/ {print $2; exit}' || true)"
fi

IDENTITY="${IDENTITY:--}"

if [[ "$IDENTITY" == "-" ]]; then
  echo "==> Signing ${APP_BUNDLE} (ad-hoc)..."
  codesign --force --deep --sign - "$APP_BUNDLE"
  codesign --verify --deep --strict "$APP_BUNDLE"
elif [[ "$IDENTITY" == Developer\ ID* ]]; then
  echo "==> Signing ${APP_BUNDLE} with Developer ID (Hardened Runtime + Timestamp): ${IDENTITY}"
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP_BUNDLE"
  codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
else
  echo "==> Signing ${APP_BUNDLE} with identity (Hardened Runtime): ${IDENTITY}"
  codesign --force --options runtime --sign "$IDENTITY" "$APP_BUNDLE"
  codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
fi
