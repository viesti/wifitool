#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

BUILD_DIR="$ROOT_DIR/build"
APP_DIR="$BUILD_DIR/WifiTool.app"
TARGET_DIR="$BUILD_DIR/target"
DYLIB_PATH="$BUILD_DIR/libwifi_bridge.dylib"
RELEASE_ZIP_NAME="WifiTool-macos-arm64.zip"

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
  if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    printf '%s\n' "$SIGN_IDENTITY"
    return
  fi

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

extract_rpaths() {
  local bin="$1"
  otool -l "$bin" | awk '
    $1 == "cmd" && $2 == "LC_RPATH" { in_rpath = 1; next }
    in_rpath && $1 == "path" { print $2; in_rpath = 0 }
  '
}

resolve_dylib_source() {
  local dep="$1"
  shift
  local base
  base="$(basename "$dep")"

  if [[ "$dep" == /* && -e "$dep" ]]; then
    printf '%s\n' "$dep"
    return 0
  fi

  local dir
  for dir in "$@"; do
    [[ -z "$dir" ]] && continue
    if [[ -e "$dir/$base" ]]; then
      printf '%s\n' "$dir/$base"
      return 0
    fi
  done

  return 1
}

bundle_dylibs() {
  local app_bin="$APP_DIR/Contents/MacOS/wifitool"
  local frameworks_dir="$APP_DIR/Contents/Frameworks"

  local search_dirs=("$BUILD_DIR")
  local rp
  while IFS= read -r rp; do
    [[ -n "$rp" && "$rp" != @* ]] && search_dirs+=("$rp")
  done < <(extract_rpaths "$app_bin")

  local jank_bin
  jank_bin="$(command -v jank || true)"
  if [[ -n "$jank_bin" ]]; then
    local jank_real
    jank_real="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$jank_bin" 2>/dev/null || printf '%s' "$jank_bin")"
    local jank_prefix
    jank_prefix="$(cd "$(dirname "$jank_real")/.." && pwd)"
    local lib_dir
    for lib_dir in "$jank_prefix"/lib/jank/*/lib; do
      [[ -d "$lib_dir" ]] && search_dirs+=("$lib_dir")
    done
  fi

  local queue=("$app_bin")
  local idx=0
  while [[ $idx -lt ${#queue[@]} ]]; do
    local target="${queue[$idx]}"
    idx=$((idx + 1))

    local deps=()
    local dep
    while IFS= read -r dep; do
      [[ -n "$dep" ]] && deps+=("$dep")
    done < <(otool -L "$target" | awk 'NR > 1 { print $1 }')

    for dep in "${deps[@]}"; do
      case "$dep" in
        /System/Library/*|/usr/lib/*)
          continue
          ;;
      esac

      local base
      base="$(basename "$dep")"
      local bundled="$frameworks_dir/$base"

      if [[ ! -f "$bundled" ]]; then
        local src
        if ! src="$(resolve_dylib_source "$dep" "${search_dirs[@]}")"; then
          echo "Error: unable to locate non-system dylib dependency: $dep" >&2
          exit 1
        fi
        echo "Bundling $src -> $bundled"
        cp -L "$src" "$bundled"
        chmod u+w "$bundled"
        install_name_tool -id "@rpath/$base" "$bundled"
        search_dirs+=("$(dirname "$src")")
        queue+=("$bundled")
      fi

      if [[ "$dep" != "@rpath/$base" ]]; then
        install_name_tool -change "$dep" "@rpath/$base" "$target"
      fi
    done
  done

  while IFS= read -r rp; do
    [[ -z "$rp" ]] && continue
    if [[ "$rp" != "@executable_path/../Frameworks" ]]; then
      install_name_tool -delete_rpath "$rp" "$app_bin"
    fi
  done < <(extract_rpaths "$app_bin")

  if ! extract_rpaths "$app_bin" | grep -qx '@executable_path/../Frameworks'; then
    install_name_tool -add_rpath '@executable_path/../Frameworks' "$app_bin"
  fi
}

verify_self_contained() {
  local app_bin="$APP_DIR/Contents/MacOS/wifitool"
  local frameworks_dir="$APP_DIR/Contents/Frameworks"

  local target
  for target in "$app_bin" "$frameworks_dir"/*.dylib; do
    local dep
    while IFS= read -r dep; do
      [[ -z "$dep" ]] && continue
      case "$dep" in
        /System/Library/*|/usr/lib/*|@rpath/*)
          ;;
        *)
          echo "Error: non-portable dependency in $target: $dep" >&2
          exit 1
          ;;
      esac
    done < <(otool -L "$target" | awk 'NR > 1 { print $1 }')
  done

  local rpaths
  rpaths="$(extract_rpaths "$app_bin")"
  if [[ "$rpaths" != "@executable_path/../Frameworks" ]]; then
    echo "Error: unexpected LC_RPATH entries in $app_bin:" >&2
    printf '%s\n' "$rpaths" >&2
    exit 1
  fi
}

build_app() {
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

  bundle_dylibs
  verify_self_contained

  local sign_id
  sign_id="$(find_sign_identity)"
  echo "Signing bundle with identity: $sign_id"
  local dylib
  for dylib in "$APP_DIR/Contents/Frameworks"/*.dylib; do
    codesign --force --sign "$sign_id" "$dylib"
  done
  codesign --force --sign "$sign_id" "$APP_DIR"

  echo "Done: $APP_DIR"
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
    build_app
    ;;

  bridge)
    build_bridge
    ;;

  release)
    export SIGN_IDENTITY="${SIGN_IDENTITY:--}"
    build_app
    zip_path="$BUILD_DIR/$RELEASE_ZIP_NAME"
    rm -f "$zip_path" "$zip_path.sha256"
    echo "Packaging $zip_path"
    ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$zip_path"
    (cd "$BUILD_DIR" && shasum -a 256 "$RELEASE_ZIP_NAME" > "$RELEASE_ZIP_NAME.sha256")
    echo "Release artifact: $zip_path"
    echo "Checksum:         $zip_path.sha256"
    ;;

  test)
    jank --module-path src:test run-main wifitool.ie-test
    ;;

  *)
    echo "Usage: $0 [app | bridge | release | test | run [args...]]" >&2
    exit 1
    ;;
esac
