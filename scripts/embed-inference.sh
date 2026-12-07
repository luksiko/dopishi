#!/bin/bash
# Embeds local AI inference engine and supporting libraries into the application bundle.
# Usage: bash scripts/embed-inference.sh /path/to/LangSwitcher.app
set -euo pipefail

APP_PATH="${1:?Usage: bash scripts/embed-inference.sh /path/to/LangSwitcher.app}"

if [[ ! -d "$APP_PATH/Contents" ]]; then
    echo "Error: invalid bundle at $APP_PATH" >&2
    exit 1
fi

HELPERS_DIR="$APP_PATH/Contents/Helpers"
FRAMEWORKS_DIR="$APP_PATH/Contents/Frameworks"

chmod -R u+w "$APP_PATH/Contents" 2>/dev/null || true
mkdir -p "$HELPERS_DIR" "$FRAMEWORKS_DIR"

# 1. Embed llama-server executable
if [[ -f "/opt/homebrew/bin/llama-server" ]]; then
    rm -f "$HELPERS_DIR/llama-server"
    cp -fp /opt/homebrew/bin/llama-server "$HELPERS_DIR/"
fi

# 2. Embed supporting dylibs and libraries
if [[ -d "/opt/homebrew/lib" ]]; then
    cp -fp /opt/homebrew/lib/libllama*.dylib "$FRAMEWORKS_DIR/" 2>/dev/null || true
    cp -fp /opt/homebrew/lib/libggml*.dylib "$FRAMEWORKS_DIR/" 2>/dev/null || true
    cp -fp /opt/homebrew/lib/libmtmd*.dylib "$FRAMEWORKS_DIR/" 2>/dev/null || true
fi

if [[ -d "/opt/homebrew/opt/openssl@4/lib" ]]; then
    cp -fp /opt/homebrew/opt/openssl@4/lib/libssl*.dylib "$FRAMEWORKS_DIR/" 2>/dev/null || true
    cp -fp /opt/homebrew/opt/openssl@4/lib/libcrypto*.dylib "$FRAMEWORKS_DIR/" 2>/dev/null || true
fi

if [[ -f "/opt/homebrew/opt/libomp/lib/libomp.dylib" ]]; then
    cp -fp /opt/homebrew/opt/libomp/lib/libomp.dylib "$FRAMEWORKS_DIR/" 2>/dev/null || true
fi

LIBEXEC_SRC=$(find /opt/homebrew/Cellar/ggml -name "libexec" -type d 2>/dev/null | head -n 1 || true)
if [[ -n "$LIBEXEC_SRC" && -d "$LIBEXEC_SRC" ]]; then
    cp -R -p "$LIBEXEC_SRC" "$FRAMEWORKS_DIR/" 2>/dev/null || true
fi

# Symlink Contents/lib -> Frameworks for any relative lookups
if [[ ! -e "$APP_PATH/Contents/lib" ]]; then
    ln -s Frameworks "$APP_PATH/Contents/lib"
fi

# Make copied binaries writable before install_name_tool modifications
chmod -R u+w "$HELPERS_DIR" "$FRAMEWORKS_DIR" 2>/dev/null || true

# 3. Relocate Homebrew /usr/local dynamic library references to @rpath
relocate_deps() {
    local target="$1"
    local is_dylib="$2"

    if [[ "$is_dylib" == "1" ]]; then
        install_name_tool -id "@rpath/$(basename "$target")" "$target"
    fi

    while IFS= read -r dep; do
        [[ -z "$dep" ]] && continue
        local base
        base=$(basename "$dep")
        if [[ -e "$FRAMEWORKS_DIR/$base" ]]; then
            install_name_tool -change "$dep" "@rpath/$base" "$target"
        elif [[ -e "$FRAMEWORKS_DIR/libexec/$base" ]]; then
            install_name_tool -change "$dep" "@rpath/libexec/$base" "$target"
        else
            echo "Error: missing embedded dependency $dep required by $target" >&2
            exit 1
        fi
    done < <(otool -L "$target" | tail -n +2 | awk '{print $1}' | grep -E '^(/opt/homebrew/|/usr/local/)' || true)
}

while IFS= read -r -d '' lib; do
    relocate_deps "$lib" 1
done < <(find "$FRAMEWORKS_DIR" ! -path "*.framework/*" -type f \( -name "*.dylib" -o -name "*.so" \) -print0)

if [[ -f "$HELPERS_DIR/llama-server" ]]; then
    # Remove any hardcoded Homebrew /usr/local LC_RPATH entries
    while IFS= read -r rpath; do
        [[ -z "$rpath" ]] && continue
        install_name_tool -delete_rpath "$rpath" "$HELPERS_DIR/llama-server"
    done < <(otool -l "$HELPERS_DIR/llama-server" | awk '/cmd LC_RPATH/{flag=1;next} flag && /path /{print $2; flag=0}' | grep -E '^(/opt/homebrew/|/usr/local/)' || true)

    # Ensure @executable_path/../Frameworks is present in LC_RPATH
    if ! otool -l "$HELPERS_DIR/llama-server" | awk '/cmd LC_RPATH/{flag=1;next} flag && /path /{print $2; flag=0}' | grep -Fxq '@executable_path/../Frameworks'; then
        install_name_tool -add_rpath '@executable_path/../Frameworks' "$HELPERS_DIR/llama-server"
    fi

    relocate_deps "$HELPERS_DIR/llama-server" 0
fi

# 4. Verify no external Homebrew or /usr/local linkages remain
UNRESOLVED_REFS=""
if [[ -f "$HELPERS_DIR/llama-server" ]]; then
    refs=$(otool -L "$HELPERS_DIR/llama-server" | tail -n +2 | awk '{print $1}' | grep -E '^(/opt/homebrew/|/usr/local/)' || true)
    if [[ -n "$refs" ]]; then
        UNRESOLVED_REFS+="$HELPERS_DIR/llama-server: $refs"$'\n'
    fi
fi
while IFS= read -r -d '' lib; do
    refs=$(otool -L "$lib" | tail -n +2 | awk '{print $1}' | grep -E '^(/opt/homebrew/|/usr/local/)' || true)
    if [[ -n "$refs" ]]; then
        UNRESOLVED_REFS+="$lib: $refs"$'\n'
    fi
done < <(find "$FRAMEWORKS_DIR" ! -path "*.framework/*" -type f \( -name "*.dylib" -o -name "*.so" \) -print0)

if [[ -n "$UNRESOLVED_REFS" ]]; then
    echo "Error: unresolved external dynamic library references remain:" >&2
    printf '%s\n' "$UNRESOLVED_REFS" >&2
    exit 1
fi

echo "Embedded AI inference engine into $APP_PATH"
