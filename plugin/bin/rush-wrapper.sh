#!/bin/bash
# Version-aware auto-download wrapper for Rush.
#
# Pattern shared with sibling che-*-mcp plugins (e.g. che-ical-mcp):
# - Reads desired version from plugin.json (single source of truth)
# - Compares against ~/bin/.Rush.version sidecar
# - Re-downloads when plugin updated but binary stale
# - Atomic file swap (.tmp + mv) so partial downloads never break things
# - Installs a download only when it matches the release's Rush.sha256, and
#   writes the sidecar only after that, so a failed download is retried on the
#   next start (#13)
# - Falls back to releases/latest if plugin.json unreadable or pinned tag missing
#
# Unlike che-ical-mcp this binary has no TCC requirement (TDX is plain HTTPS);
# user only needs to seed credentials via `make setup-tdx` in the source repo or
# `/rush:setup-tdx` skill.

set -u

REPO="PsychQuant/rush"
BINARY_NAME="Rush"
INSTALL_DIR="$HOME/bin"
BINARY="$INSTALL_DIR/$BINARY_NAME"
VERSION_FILE="$INSTALL_DIR/.${BINARY_NAME}.version"

# Locate plugin root via wrapper's own path (more reliable than $CLAUDE_PLUGIN_ROOT
# which isn't guaranteed in MCP spawn env). Wrapper lives at PLUGIN_ROOT/bin/*.sh.
PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLUGIN_JSON="$PLUGIN_ROOT/.claude-plugin/plugin.json"

# Read the desired *binary* version from plugin.json.
#
# IMPORTANT: this is "binaryVersion", NOT "version". The plugin shell version
# ("version") and the binary release version ("binaryVersion") are decoupled —
# a shell-only update (new skill, doc fix) bumps "version" but must NOT make the
# wrapper chase a binary release tag that doesn't exist. Falls back to "version"
# for backward compatibility with plugin.json files predating the split, then to
# "latest" if neither field is parseable.
DESIRED_VERSION=""
if [[ -f "$PLUGIN_JSON" ]]; then
    DESIRED_VERSION=$(grep -oE '"binaryVersion":[[:space:]]*"[^"]+"' "$PLUGIN_JSON" 2>/dev/null \
        | head -1 | cut -d'"' -f4 || true)
    if [[ -z "$DESIRED_VERSION" ]]; then
        DESIRED_VERSION=$(grep -oE '"version":[[:space:]]*"[^"]+"' "$PLUGIN_JSON" 2>/dev/null \
            | head -1 | cut -d'"' -f4 || true)
    fi
fi

# 2.0.0 and later need macOS 15; 1.0.0 is the last version for older systems.
OS_MAJOR=$(sw_vers -productVersion 2>/dev/null | cut -d. -f1 || true)
if [[ "$OS_MAJOR" =~ ^[0-9]+$ ]] && (( OS_MAJOR < 15 )); then DESIRED_VERSION="1.0.0"; fi

# Read currently installed version from sidecar (empty string if file missing/unreadable).
INSTALLED_VERSION=""
[[ -f "$VERSION_FILE" ]] && INSTALLED_VERSION=$(tr -d '[:space:]' < "$VERSION_FILE" 2>/dev/null || true)

# Decide whether to download.
NEED_DOWNLOAD=false
REASON=""
if [[ ! -x "$BINARY" ]]; then
    NEED_DOWNLOAD=true
    REASON="binary not installed"
elif [[ -n "$DESIRED_VERSION" ]] && [[ "$INSTALLED_VERSION" != "$DESIRED_VERSION" ]]; then
    NEED_DOWNLOAD=true
    REASON="plugin wants v${DESIRED_VERSION}, installed is v${INSTALLED_VERSION:-unknown}"
fi

if $NEED_DOWNLOAD; then
    echo "$BINARY_NAME: $REASON — downloading from $REPO..." >&2
    mkdir -p "$INSTALL_DIR"

    # Try pinned tag first, then fall back to latest release.
    URL=""
    for API_URL in \
        "${DESIRED_VERSION:+https://api.github.com/repos/$REPO/releases/tags/v$DESIRED_VERSION}" \
        "https://api.github.com/repos/$REPO/releases/latest"
    do
        [[ -z "$API_URL" ]] && continue
        URL=$(curl -sL --max-time 30 "$API_URL" 2>/dev/null \
            | grep '"browser_download_url"' | grep "/$BINARY_NAME\"" | head -1 \
            | sed 's/.*"\(https[^"]*\)".*/\1/')
        [[ -n "$URL" ]] && break
    done

    if [[ -z "$URL" ]]; then
        if [[ -x "$BINARY" ]]; then
            echo "$BINARY_NAME: WARNING — no download URL found, keeping existing binary" >&2
        else
            echo "$BINARY_NAME: ERROR — no download URL found at $REPO. Install manually: https://github.com/$REPO/releases" >&2
            exit 1
        fi
    else
        # One temp file per process: two sessions starting at once must not write
        # into each other's download. Anything older than 10 minutes was left by a
        # killed run (a download gives up after 5).
        find "$INSTALL_DIR/" -maxdepth 1 -type f -name "${BINARY_NAME}.tmp*" -mmin +10 -delete 2>/dev/null
        TMP_FILE="${BINARY}.tmp.$$"
        FAILURE=""

        # -f: without it curl saves an HTTP error page and still exits 0.
        if ! curl -fsSL --max-time 300 "$URL" -o "$TMP_FILE" 2>/dev/null; then
            FAILURE="download failed"
        else
            EXPECTED_SHA=$(curl -fsSL --max-time 30 "${URL}.sha256" 2>/dev/null | awk 'NR == 1 { print $1 }')
            ACTUAL_SHA=$(shasum -a 256 < "$TMP_FILE" | awk '{ print $1 }')
            if ! [[ "$EXPECTED_SHA" =~ ^[0-9a-f]{64}$ ]]; then
                FAILURE="could not get the checksum ${URL}.sha256"
            elif [[ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]]; then
                FAILURE="the downloaded file does not match ${URL}.sha256"
            elif ! { chmod +x "$TMP_FILE" && mv "$TMP_FILE" "$BINARY"; }; then
                FAILURE="could not write $BINARY"
            fi
        fi

        if [[ -z "$FAILURE" ]]; then
            echo "${DESIRED_VERSION:-unknown}" > "$VERSION_FILE"
            echo "$BINARY_NAME: installed v${DESIRED_VERSION:-latest}" >&2
        else
            rm -f "$TMP_FILE" 2>/dev/null
            if [[ -x "$BINARY" ]]; then
                echo "$BINARY_NAME: WARNING — $FAILURE, keeping existing binary" >&2
            else
                echo "$BINARY_NAME: ERROR — $FAILURE" >&2
                exit 1
            fi
        fi
    fi
fi

exec "$BINARY" "$@"
