#!/bin/bash
# Hermes Gateway — start an Android emulator and install the debug APK.
# Usage: bash scripts/emulator.sh
# Requires KVM (/dev/kvm) and an AVD named hermes_test (override with AVD=...).
# The emulator stays in the foreground; Ctrl+C stops it.

set -e
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Android}"
export ANDROID_AVD_HOME="${ANDROID_AVD_HOME:-$HOME/.config/.android/avd}"
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
AVD="${AVD:-hermes_test}"
APK="$REPO_ROOT/HermesGateway/build/app/outputs/flutter-apk/app-debug.apk"
PKG=io.github.alhan.hermes_gateway

if [ ! -e /dev/kvm ]; then
  echo "ERROR: /dev/kvm missing — enable nested virtualization for this host." >&2
  exit 2
fi

EMUPID=""
cleanup() {
  echo; echo "Stopping emulator (Ctrl+C)..."
  [ -n "$EMUPID" ] && adb emu kill >/dev/null 2>&1 || true
  exit 0
}
trap cleanup INT

if ! adb devices | grep -q '^emulator-.*device$'; then
  echo "Starting emulator ($AVD)..."
  "$ANDROID_HOME/emulator/emulator" -avd "$AVD" -no-audio \
    -no-boot-anim -gpu swiftshader_indirect -memory 2048 -partition-size 4096 \
    > /tmp/hermes-emulator.log 2>&1 &
  EMUPID=$!
  echo -n "Waiting for boot"
  for i in $(seq 1 120); do
    st=$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')
    [ "$st" = "1" ] && { echo " OK (~$((i*5))s)"; break; }
    echo -n "."
    sleep 5
  done
  [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] || {
    echo " ERROR: boot did not complete, see /tmp/hermes-emulator.log"
    adb emu kill >/dev/null 2>&1 || true
    exit 3
  }
else
  echo "Emulator already running."
fi

# The emulator is not on the tailnet; forward the host API port into it so a
# profile URL of http://127.0.0.1:8642 works.
adb reverse tcp:8642 tcp:8642

if [ ! -f "$APK" ]; then
  echo "APK missing, building debug..."
  (cd "$REPO_ROOT/HermesGateway" && flutter build apk --debug)
fi
adb install -r "$APK"
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null
echo "adb reverse tcp:8642 installed — profile URL can be http://127.0.0.1:8642"

echo "APK installed and launched."
echo "Emulator runs in this console — Ctrl+C to stop."
if [ -n "$EMUPID" ]; then
  wait "$EMUPID"
fi
