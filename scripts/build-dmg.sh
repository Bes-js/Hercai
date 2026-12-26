#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
VERSION="${HERCAI_VERSION:-1.0.0}"
ARCH="$(uname -m)"
APP_NAME="Hercai"
DIST_DIR="${ROOT_DIR}/dist"
APP_DIR="${DIST_DIR}/${APP_NAME}.app"
DMG_NAME="${APP_NAME}-${VERSION}-macOS-${ARCH}.dmg"
DMG_FINAL="${DIST_DIR}/${DMG_NAME}"
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/hercai-dmg-stage.XXXXXX")"
RW_DMG="${STAGE_DIR}/${APP_NAME}-rw.dmg"

cleanup() {
  if [[ -n "${MOUNT_POINT:-}" && -d "${MOUNT_POINT}" ]]; then
    hdiutil detach "${MOUNT_POINT}" -quiet -force 2>/dev/null || true
  fi
  rm -rf "${STAGE_DIR}"
}
trap cleanup EXIT

echo "==> Packaging ${DMG_NAME} (${CONFIG})..."
HERCAI_VERSION="${VERSION}" "${ROOT_DIR}/scripts/build-app.sh" "${CONFIG}"

if [[ ! -d "${APP_DIR}" ]]; then
  echo "Error: ${APP_DIR} was not produced by build-app.sh" >&2
  exit 1
fi

# 1. Stage .app + /Applications drag-install symlink
mkdir -p "${STAGE_DIR}/root/.background"
cp -R "${APP_DIR}" "${STAGE_DIR}/root/${APP_NAME}.app"
ln -s /Applications "${STAGE_DIR}/root/Applications"

# 2. Generate crisp dark obsidian DMG background (660x420 @2x) using native Swift + CoreGraphics
BG_PNG="${STAGE_DIR}/root/.background/dmg-bg.png"
WORDMARK_PNG="${ROOT_DIR}/Sources/HercaiApp/Resources/hercai-wordmark.png"

swift - "${BG_PNG}" "${WORDMARK_PNG}" <<'SWIFT'
import AppKit

let outPath = CommandLine.arguments[1]
let wordmarkPath = CommandLine.arguments[2]
let w: CGFloat = 660
let h: CGFloat = 420
let scale: CGFloat = 2

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(w * scale),
    pixelsHigh: Int(h * scale),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!
rep.size = NSSize(width: w, height: h)

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// Deep obsidian background matching HercaiTheme.canvas (#0E0F11)
NSColor(red: 0.055, green: 0.059, blue: 0.067, alpha: 1.0).setFill()
NSRect(x: 0, y: 0, width: w, height: h).fill()

// Subtle radial crimson ambient glow near top center
if let grad = NSGradient(colors: [
    NSColor(red: 0.725, green: 0.110, blue: 0.110, alpha: 0.18),
    NSColor(red: 0.055, green: 0.059, blue: 0.067, alpha: 0.0)
]) {
    grad.draw(fromCenter: NSPoint(x: w * 0.5, y: h * 0.85), radius: 10, toCenter: NSPoint(x: w * 0.5, y: h * 0.85), radius: 260, options: [])
}

// Draw wordmark logo centered near top
if let wm = NSImage(contentsOfFile: wordmarkPath) {
    let targetH: CGFloat = 28
    let aspect = wm.size.width / max(1, wm.size.height)
    let targetW = targetH * aspect
    wm.draw(in: NSRect(x: (w - targetW) / 2, y: h - 78, width: targetW, height: targetH))
}

// Center guide arrow from Hercai.app (x=185) -> Applications (x=475)
let arrowY: CGFloat = 200
let arrowPath = NSBezierPath()
arrowPath.lineWidth = 2.4
arrowPath.lineCapStyle = .round
arrowPath.lineJoinStyle = .round
arrowPath.move(to: NSPoint(x: 288, y: arrowY))
arrowPath.line(to: NSPoint(x: 368, y: arrowY))
arrowPath.move(to: NSPoint(x: 356, y: arrowY + 10))
arrowPath.line(to: NSPoint(x: 368, y: arrowY))
arrowPath.line(to: NSPoint(x: 356, y: arrowY - 10))
NSColor(red: 0.863, green: 0.149, blue: 0.149, alpha: 0.85).setStroke()
arrowPath.stroke()

// Subtle instruction caption at bottom
let caption = "Drag Hercai.app into Applications"
let style = NSMutableParagraphStyle()
style.alignment = .center
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
    .foregroundColor: NSColor(white: 1.0, alpha: 0.58),
    .paragraphStyle: style
]
(caption as NSString).draw(in: NSRect(x: 40, y: 42, width: w - 80, height: 22), withAttributes: attrs)

NSGraphicsContext.restoreGraphicsState()
if let pngData = rep.representation(using: .png, properties: [:]) {
    try? pngData.write(to: URL(fileURLWithPath: outPath))
}
SWIFT

# 3. Create writable DMG, mount, configure volume icon & Finder window layout
rm -f "${DMG_FINAL}" "${RW_DMG}"
hdiutil create \
  -srcfolder "${STAGE_DIR}/root" \
  -volname "${APP_NAME}" \
  -fs HFS+ \
  -fsargs "-c c=64,a=16,e=16" \
  -format UDRW \
  -ov \
  "${RW_DMG}" >/dev/null

MOUNT_OUTPUT="$(hdiutil attach -readwrite -noverify -noautoopen "${RW_DMG}")"
MOUNT_POINT="$(echo "${MOUNT_OUTPUT}" | awk '/\/Volumes\// { idx=index($0, "/Volumes/"); print substr($0, idx); exit }')"

if [[ -n "${MOUNT_POINT}" && -d "${MOUNT_POINT}" ]]; then
  if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
    cp "${ROOT_DIR}/Resources/AppIcon.icns" "${MOUNT_POINT}/.VolumeIcon.icns"
    SetFile -c icnC "${MOUNT_POINT}/.VolumeIcon.icns" 2>/dev/null || true
    SetFile -a C "${MOUNT_POINT}" 2>/dev/null || true
  fi

  # Apply clean Finder drag-install window layout (non-fatal in headless CI)
  osascript >/dev/null 2>&1 <<EOF || true
  tell application "Finder"
    tell disk "${APP_NAME}"
      open
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      set bounds of container window to {180, 140, 840, 560}
      set viewOptions to the icon view options of container window
      set arrangement of viewOptions to not arranged
      set icon size of viewOptions to 108
      set background picture of viewOptions to file ".background:dmg-bg.png"
      set position of item "${APP_NAME}.app" of container window to {185, 215}
      set position of item "Applications" of container window to {475, 215}
      close
      open
      update without registering applications
      delay 1
      close
    end tell
  end tell
EOF

  sync
  hdiutil detach "${MOUNT_POINT}" -quiet || hdiutil detach "${MOUNT_POINT}" -force -quiet
  MOUNT_POINT=""
fi

# 4. Convert to compressed read-only UDZO DMG & verify integrity
hdiutil convert "${RW_DMG}" -format UDZO -imagekey zlib-level=9 -ov -o "${DMG_FINAL}" >/dev/null
hdiutil verify "${DMG_FINAL}" >/dev/null

# Developer ID signing + Apple Notarization (auto-detects Developer ID Application SHA-1 in Keychain if not set)
DMG_SIGN_IDENTITY="${HERCAI_CODESIGN_IDENTITY:-}"
DMG_SIGN_LABEL="${DMG_SIGN_IDENTITY}"
if [[ -z "${DMG_SIGN_IDENTITY}" ]]; then
  DEV_ID_LINE="$(security find-identity -v -p codesigning 2>/dev/null | grep 'Developer ID Application:' | head -n 1 || true)"
  if [[ -n "${DEV_ID_LINE}" ]]; then
    DMG_SIGN_IDENTITY="$(echo "${DEV_ID_LINE}" | awk '{print $2}')"
    DMG_SIGN_LABEL="$(echo "${DEV_ID_LINE}" | awk -F'"' '{print $2}')"
  fi
fi
if [[ -n "${DMG_SIGN_IDENTITY}" ]]; then
  echo "==> Signing DMG with '${DMG_SIGN_LABEL}' (${DMG_SIGN_IDENTITY:0:10}...)..."
  codesign --force --sign "${DMG_SIGN_IDENTITY}" --timestamp "${DMG_FINAL}"
fi
if [[ -n "${HERCAI_NOTARY_PROFILE:-}" ]]; then
  echo "==> Submitting DMG for Apple notarization (profile: ${HERCAI_NOTARY_PROFILE})..."
  xcrun notarytool submit "${DMG_FINAL}" --keychain-profile "${HERCAI_NOTARY_PROFILE}" --wait
  xcrun stapler staple "${DMG_FINAL}"
fi

SHA256="$(shasum -a 256 "${DMG_FINAL}" | awk '{print $1}')"
SIZE_HR="$(du -h "${DMG_FINAL}" | awk '{print $1}')"
echo "==> DMG ready: ${DMG_FINAL} (${SIZE_HR})"
echo "==> SHA-256:   ${SHA256}"
