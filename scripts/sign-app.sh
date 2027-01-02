#!/bin/bash
# Sign a complete Dopishi bundle after building/staging, before installation.
# Usage: bash scripts/sign-app.sh /path/to/Dopishi.app [path/to/entitlements]
# Use the same Developer ID identity for releases; '-' is local ad-hoc only.
set -euo pipefail

APP_PATH="${1:?Usage: bash scripts/sign-app.sh /path/to/Dopishi.app [path/to/entitlements]}"
PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
ENTITLEMENTS_PATH="${2:-$PROJECT_ROOT/LangSwitcher/LangSwitcher.entitlements}"
SIGNING_IDENTITY="${LANGSWITCHER_SIGNING_IDENTITY:-${DOPISHI_SIGNING_IDENTITY:-}}"
if [[ -z "$SIGNING_IDENTITY" ]]; then
    echo "Set LANGSWITCHER_SIGNING_IDENTITY to the same signing certificate for every update." >&2
    echo "Use '-' explicitly only for disposable builds; ad-hoc updates can lose Accessibility consent." >&2
    exit 1
fi
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_PATH/Contents/Info.plist")
if [[ "$BUNDLE_ID" != "com.dopishi.app" && "$BUNDLE_ID" != "com.langswitcher.app" ]]; then
    echo "Refusing to sign unexpected bundle identifier: $BUNDLE_ID" >&2
    exit 1
fi

SIGN_ARGS=(--force --sign "$SIGNING_IDENTITY")
if [[ "$SIGNING_IDENTITY" != "-" ]]; then
    if [[ "${DOPISHI_SIGN_TIMESTAMP:-auto}" == "none" ]]; then
        SIGN_ARGS+=(--options runtime --timestamp=none)
    else
        SIGN_ARGS+=(--options runtime --timestamp)
    fi
fi

if [[ -d "$APP_PATH/Contents/Frameworks" ]]; then
    while IFS= read -r -d '' fw_exec; do
        if file "$fw_exec" | grep -q "Mach-O"; then
            /usr/bin/codesign "${SIGN_ARGS[@]}" "$fw_exec"
        fi
    done < <(find "$APP_PATH/Contents/Frameworks" -path "*.framework/*" ! -path "*.app/*" ! -path "*.xpc/*" -type f -perm +111 ! -name "*.dylib" ! -name "*.so" -print0)

    while IFS= read -r -d '' lib; do
        /usr/bin/codesign "${SIGN_ARGS[@]}" "$lib"
    done < <(find "$APP_PATH/Contents/Frameworks" -type f \( -name "*.dylib" -o -name "*.so" \) -print0)

    while IFS= read -r -d '' nested; do
        /usr/bin/codesign "${SIGN_ARGS[@]}" "$nested"
    done < <(find "$APP_PATH/Contents/Frameworks" -path "*.framework/*" -type d \( -name "*.xpc" -o -name "*.app" \) -print0)

    while IFS= read -r -d '' fw; do
        /usr/bin/codesign "${SIGN_ARGS[@]}" "$fw"
    done < <(find "$APP_PATH/Contents/Frameworks" -maxdepth 1 -type d -name "*.framework" -print0)
fi

if [[ -d "$APP_PATH/Contents/Helpers" ]]; then
    while IFS= read -r -d '' helper; do
        /usr/bin/codesign "${SIGN_ARGS[@]}" "$helper"
    done < <(find "$APP_PATH/Contents/Helpers" -type f -perm +111 -print0)
fi

APP_SIGN_ARGS=("${SIGN_ARGS[@]}" --identifier "$BUNDLE_ID")
if [[ -f "$ENTITLEMENTS_PATH" ]]; then
    APP_SIGN_ARGS+=(--entitlements "$ENTITLEMENTS_PATH")
fi
/usr/bin/codesign "${APP_SIGN_ARGS[@]}" "$APP_PATH"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$APP_PATH"
DETAILS=$(/usr/bin/codesign --display --verbose=2 "$APP_PATH" 2>&1)
if [[ "$DETAILS" != *"Identifier=$BUNDLE_ID"* || "$DETAILS" == *"Info.plist=not bound"* || "$DETAILS" == *"Sealed Resources=none"* ]]; then
    echo "Bundle signature is incomplete; do not install this app." >&2
    exit 1
fi
printf '%s\n' "$DETAILS"
if [[ "$SIGNING_IDENTITY" == "-" ]]; then
    echo "Local ad-hoc signature: macOS may require renewed Accessibility consent after a rebuild."
fi
