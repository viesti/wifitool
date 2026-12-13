#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

BUILD_DIR="$ROOT_DIR/build"
APP_DIR="$BUILD_DIR/WifiTool.app"
TARGET_DIR="$BUILD_DIR/target"
DYLIB_PATH="$BUILD_DIR/libwifi_bridge.dylib"

mkdir -p "$BUILD_DIR"

build_bridge() {
  echo "Compiling native/wifi_bridge.mm -> $DYLIB_PATH"
  clang++ \
    -std=c++20 \
    -ObjC++ \
    -fobjc-arc \
    -fPIC \
    -shared \
    -O2 \
    -install_name @rpath/libwifi_bridge.dylib \
    native/wifi_bridge.mm \
    -framework CoreWLAN \
    -framework CoreLocation \
    -framework Foundation \
    -framework AppKit \
    -o "$DYLIB_PATH"
}

find_sign_identity() {
  local identity
  identity="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' \
    | head -n 1 || true)"
  if [[ -n "$identity" ]]; then
    printf '%s\n' "$identity"
  else
    printf '%s\n' "-"
  fi
}

cmd="${1:-app}"
if [[ $# -gt 0 ]]; then
  shift
fi

case "$cmd" in
  run)
    build_bridge
    DYLD_LIBRARY_PATH="$BUILD_DIR${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}" \
      jank \
      --module-path src \
      -I native \
      -L "$BUILD_DIR" \
      -l wifi_bridge \
      --framework CoreWLAN \
      --framework CoreLocation \
      --framework Foundation \
      --framework AppKit \
      run-main wifitool.main -- "$@"
    ;;

  app)
    build_bridge
    mkdir -p "$TARGET_DIR"

    echo "AOT-compiling wifitool.main -> $TARGET_DIR/wifitool"
    jank \
      --module-path src \
      -I native \
      -L "$BUILD_DIR" \
      -l wifi_bridge \
      --framework CoreWLAN \
      --framework CoreLocation \
      --framework Foundation \
      --framework AppKit \
      --runtime static \
      --target-dir "$TARGET_DIR" \
      --name wifitool \
      -O 2 \
      compile wifitool.main

    echo "Assembling $APP_DIR"
    rm -rf "$APP_DIR"
    mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Frameworks"
    cp resources/Info.plist "$APP_DIR/Contents/Info.plist"
    cp "$TARGET_DIR/wifitool" "$APP_DIR/Contents/MacOS/wifitool"
    cp "$DYLIB_PATH" "$APP_DIR/Contents/Frameworks/libwifi_bridge.dylib"

    if ! otool -l "$APP_DIR/Contents/MacOS/wifitool" | grep -q '@executable_path/../Frameworks'; then
      install_name_tool -add_rpath '@executable_path/../Frameworks' "$APP_DIR/Contents/MacOS/wifitool"
    fi

    SIGN_ID="$(find_sign_identity)"
    echo "Signing bundle with identity: $SIGN_ID"
    codesign --force --sign "$SIGN_ID" "$APP_DIR/Contents/Frameworks/libwifi_bridge.dylib"
    codesign --force --sign "$SIGN_ID" "$APP_DIR"

    echo "Done: $APP_DIR"
    ;;

  *)
    echo "Usage: $0 [app | run [args...]]" >&2
    exit 1
    ;;
esac
