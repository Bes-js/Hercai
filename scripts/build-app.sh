#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-debug}"
APP_NAME="Hercai"
VERSION="${HERCAI_VERSION:-1.0.0}"
EXECUTABLE_PRODUCT="Hercai"
BUNDLE_ID="com.Bes-js.Hercai"
ENTITLEMENTS_PATH="${ROOT_DIR}/Resources/Hercai.entitlements"
REQUESTED_IDENTITY="${HERCAI_CODESIGN_IDENTITY:-}"
DIST_DIR="${ROOT_DIR}/dist"
APP_DIR="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

echo "==> Building ${APP_NAME} (${CONFIG})..."
cd "${ROOT_DIR}"
swift build -c "${CONFIG}"

BIN_DIR="$(swift build -c "${CONFIG}" --show-bin-path)"
BIN_PATH="${BIN_DIR}/${EXECUTABLE_PRODUCT}"
if [[ ! -f "${BIN_PATH}" ]]; then
  echo "Error: Binary not found at ${BIN_PATH}" >&2
  exit 1
fi

rm -rf "${APP_DIR}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"

if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
  cp "${ROOT_DIR}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi

# Copy SwiftPM resource bundles if present
for bundle in "${BIN_DIR}/"*.bundle; do
  if [[ -d "${bundle}" ]]; then
    cp -R "${bundle}" "${RESOURCES_DIR}/"
  fi
done

cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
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
    <string>3</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Hercai needs microphone access to listen and transcribe your voice commands locally.</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Hercai needs screen recording access for local Vision OCR and visual grounding on desktop tasks.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Hercai can use on-device macOS Speech Recognition for fast wake-word detection and dictation.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Hercai needs Automation access to interact with Safari, Chrome, Notes, Reminders, and macOS Shortcuts.</string>
</dict>
</plist>
EOF

# Resolve code signing identity:
# 1) Explicit HERCAI_CODESIGN_IDENTITY env var
# 2) Valid "Developer ID Application" identity in Keychain (Apple notarization-ready)
# 3) Local persistent "Hercai Local Dev" self-signed cert (preserves macOS TCC across rebuilds)
# 4) Ad-hoc fallback
SIGN_IDENTITY=""
SIGN_MODE="adhoc"

if [[ -n "${REQUESTED_IDENTITY}" ]]; then
  SIGN_IDENTITY="${REQUESTED_IDENTITY}"
  SIGN_LABEL="${REQUESTED_IDENTITY}"
  if [[ "${SIGN_IDENTITY}" == "Developer ID Application:"* || "${SIGN_IDENTITY}" == "Apple Development:"* || "${SIGN_IDENTITY}" == "Apple Distribution:"* || "${SIGN_IDENTITY}" =~ ^[0-9A-Fa-f]{40}$ ]]; then
    SIGN_MODE="apple"
  else
    SIGN_MODE="local"
  fi
else
  DEV_ID_LINE="$(security find-identity -v -p codesigning 2>/dev/null | grep 'Developer ID Application:' | head -n 1 || true)"
  if [[ -n "${DEV_ID_LINE}" ]]; then
    # Use the 40-char SHA-1 hash so non-ASCII characters (e.g. Ö, ü, ş) in certificate CN never fail codesign lookup
    SIGN_IDENTITY="$(echo "${DEV_ID_LINE}" | awk '{print $2}')"
    SIGN_LABEL="$(echo "${DEV_ID_LINE}" | awk -F'"' '{print $2}')"
    SIGN_MODE="apple"
  else
    if [[ -x "${ROOT_DIR}/scripts/setup-signing-cert.sh" ]]; then
      "${ROOT_DIR}/scripts/setup-signing-cert.sh" || true
    fi
    LOCAL_CERT_NAME="Hercai Local Dev"
    CERT_SHA="$(security find-certificate -a -Z -c "${LOCAL_CERT_NAME}" "${HOME}/Library/Keychains/login.keychain-db" 2>/dev/null | awk '/SHA-1 hash:/ {print $3; exit}')"
    if [[ -n "${CERT_SHA}" ]]; then
      SIGN_IDENTITY="${CERT_SHA}"
      SIGN_LABEL="${LOCAL_CERT_NAME}"
      SIGN_MODE="local"
    fi
  fi
fi

if [[ "${SIGN_MODE}" == "apple" ]]; then
  echo "==> Signing ${APP_NAME}.app with Apple identity '${SIGN_LABEL}' (${SIGN_IDENTITY:0:10}..., Hardened Runtime + Timestamp)..."
  SIGN_ARGS=(--force --deep --options runtime --timestamp --sign "${SIGN_IDENTITY}" --identifier "${BUNDLE_ID}")
  if [[ -f "${ENTITLEMENTS_PATH}" ]]; then
    SIGN_ARGS+=(--entitlements "${ENTITLEMENTS_PATH}")
  fi
  codesign "${SIGN_ARGS[@]}" "${APP_DIR}"
  codesign --verify --deep --strict --verbose=2 "${APP_DIR}"
elif [[ "${SIGN_MODE}" == "local" ]]; then
  LOCAL_CN="${REQUESTED_IDENTITY:-Hercai Local Dev}"
  echo "==> Signing ${APP_NAME}.app with persistent local certificate '${LOCAL_CN}'..."
  codesign --force --deep --sign "${SIGN_IDENTITY}" \
    --identifier "${BUNDLE_ID}" \
    --requirements "=designated => identifier \"${BUNDLE_ID}\" and certificate leaf[subject.CN] = \"${LOCAL_CN}\"" \
    "${APP_DIR}"
else
  echo "==> Warning: Falling back to ad-hoc signing (TCC permissions may reset on rebuild)."
  codesign --force --deep --sign - --identifier "${BUNDLE_ID}" "${APP_DIR}"
fi

echo "==> Packaged: ${APP_DIR}"
