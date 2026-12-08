#!/usr/bin/env bash
# Seed the photos in demo_images/ into a running Android emulator and/or
# iOS simulator gallery, so Photo Bridge has real photos to upload in a demo.
#
# Usage:
#   ./load_demo_images.sh            # every booted device it can find
#   ./load_demo_images.sh android    # Android emulator/device only (adb)
#   ./load_demo_images.sh ios        # iOS simulator only (macOS + Xcode)
#   ./load_demo_images.sh android --clear   # wipe earlier demo photos first (Android)
#
# Env: ANDROID_SERIAL picks the adb device when several are attached.
#      IOS_SIM picks the simulator UDID (default: "booted").
set -euo pipefail

cd "$(dirname "$0")"
IMG_DIR="demo_images"
ANDROID_DIR="/sdcard/Pictures/PhotoBridgeDemo"
IOS_SIM="${IOS_SIM:-booted}"

# Git Bash on Windows rewrites /sdcard/... into C:/Program Files/Git/sdcard/...
export MSYS_NO_PATHCONV=1

target="${1:-all}"
clear=false
[[ "${2:-}" == "--clear" || "${1:-}" == "--clear" ]] && clear=true
[[ "$target" == "--clear" ]] && target="all"

shopt -s nullglob nocaseglob
files=("$IMG_DIR"/*.{jpg,jpeg,png,heic,gif,webp,mp4,mov})
shopt -u nocaseglob

if [[ ${#files[@]} -eq 0 ]]; then
  echo "No images in $IMG_DIR/. Drop some .jpg/.png/.heic files there first." >&2
  exit 1
fi

load_android() {
  if ! command -v adb >/dev/null; then
    echo "[android] adb not found on PATH, skipping."; return 1
  fi
  if ! adb get-state >/dev/null 2>&1; then
    echo "[android] no device/emulator connected, skipping."; return 1
  fi
  echo "[android] device: $(adb get-serialno)"
  $clear && adb shell "rm -rf '$ANDROID_DIR'"
  adb shell "mkdir -p '$ANDROID_DIR'"
  for f in "${files[@]}"; do
    name="$(basename "$f")"
    adb push "$f" "$ANDROID_DIR/$name" >/dev/null
    # Make the photo show up in MediaStore (gallery / photo picker).
    adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE \
      -d "file://$ANDROID_DIR/$name" >/dev/null 2>&1 || true
    echo "[android]   + $name"
  done
  # Android 10+: full rescan, covers devices that ignore the broadcast above.
  adb shell content call --uri content://media --method scan_volume \
    --arg external_primary >/dev/null 2>&1 || true
  echo "[android] ${#files[@]} file(s) in $ANDROID_DIR"
}

load_ios() {
  if ! command -v xcrun >/dev/null; then
    echo "[ios] xcrun not found (iOS simulators need macOS + Xcode), skipping."; return 1
  fi
  if ! xcrun simctl list devices booted | grep -q Booted; then
    echo "[ios] no booted simulator, skipping."; return 1
  fi
  xcrun simctl addmedia "$IOS_SIM" "${files[@]}"
  echo "[ios] added ${#files[@]} file(s) to the Photos library"
}

ok=0
case "$target" in
  android) load_android && ok=1 ;;
  ios)     load_ios && ok=1 ;;
  all)     load_android && ok=1 || true
           load_ios && ok=1 || true ;;
  *) echo "Unknown target '$target' (use android, ios or all)." >&2; exit 2 ;;
esac

[[ $ok -eq 1 ]] || { echo "Nothing was seeded." >&2; exit 1; }
