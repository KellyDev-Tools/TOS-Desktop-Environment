#!/usr/bin/env bash
# Install (or update) the TOS Ambient GNOME Shell extension.
#
# Why this script exists: GNOME runs the *installed* copy of the
# extension, so a stale copy under
# ~/.local/share/gnome-shell/extensions keeps old code running no
# matter what the checkout says — silently, and proof results
# against it are meaningless. This script syncs the extension from
# the checkout, reports staleness, and verifies the copy landed.
# Safe to re-run after every pull (or: make install-gnome).
#
# The systemd user units are NOT this script's job: they are
# installed by packaging/systemd-user/install.sh (make
# install-user), and the face unit binds itself to
# graphical-session.target there.
set -euo pipefail

UUID="tos-ambient@kellydev.net"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$SCRIPT_DIR/$UUID"
EXT_DIR="$HOME/.local/share/gnome-shell/extensions/$UUID"

DRY_RUN=0
START=0
FORCE=0

usage() {
    cat <<'EOF'
Usage: install.sh [--dry-run] [--start] [--force]

Sync the TOS Ambient GNOME extension from this checkout into
~/.local/share/gnome-shell/extensions and enable it. Preflight
checks GNOME is present and its version is in metadata.json's
shell-version list.

Options:
  --dry-run   print what would happen, change nothing
  --start     also restart tos-face-ambient.service if present
              (default: leave units alone; see make install-user)
  --force     proceed even if GNOME is missing or its version is
              outside the supported shell-version list
  -h, --help  this text
EOF
}

for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        --start) START=1 ;;
        --force) FORCE=1 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown option: $arg" >&2; usage >&2; exit 2 ;;
    esac
done

run() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "    [dry-run] $*"
    else
        "$@"
    fi
}

for f in extension.js metadata.json; do
    if [ ! -f "$SRC_DIR/$f" ]; then
        echo "error: $SRC_DIR/$f not found — run from a TOS checkout" >&2
        exit 1
    fi
done

# --- Preflight: GNOME present and version compatible ---------------
echo "==> Preflight"
supported="$(python3 -c '
import json, sys
print(" ".join(json.load(open(sys.argv[1]))["shell-version"]))
' "$SRC_DIR/metadata.json" 2>/dev/null || echo "")"
if [ -z "$supported" ]; then
    echo "    warning: could not parse shell-version from metadata.json"
fi

if command -v gnome-shell >/dev/null 2>&1; then
    shell_version_raw="$(gnome-shell --version 2>/dev/null || true)"
    # "GNOME Shell 51.1" -> major 51
    shell_major="$(printf '%s' "$shell_version_raw" | \
        sed -n 's/.*[Ss]hell[[:space:]]*\([0-9][0-9]*\).*/\1/p')"
    if [ -z "$shell_major" ]; then
        echo "    warning: could not parse version from: $shell_version_raw"
    elif [ -n "$supported" ]; then
        case " $supported " in
            *" $shell_major "*)
                echo "    GNOME Shell $shell_major: supported ($supported)"
                ;;
            *)
                echo "    error: GNOME Shell $shell_major is outside the" >&2
                echo "    supported shell-version list ($supported)." >&2
                echo "    Extension APIs churn per release; bump" >&2
                echo "    shell-version only after on-device checks pass," >&2
                echo "    or re-run with --force to install anyway." >&2
                [ "$FORCE" -eq 1 ] || exit 1
                echo "    --force given, proceeding anyway"
                ;;
        esac
    fi
else
    echo "    error: gnome-shell not found — this extension only" >&2
    echo "    does something on GNOME. Layer-shell hosts (KDE, Sway," >&2
    echo "    Hyprland, COSMIC) neither need nor load it." >&2
    [ "$FORCE" -eq 1 ] || exit 1
    echo "    --force given, proceeding anyway"
fi

if command -v gnome-extensions >/dev/null 2>&1; then
    echo "    gnome-extensions CLI: present"
else
    echo "    warning: gnome-extensions CLI not found — the"
    echo "    extension will be copied but must be enabled manually"
fi

case "${XDG_SESSION_TYPE:-unknown}" in
    wayland)
        echo "    session: Wayland (expected; identity contract is"
        echo "    verified on the Wayland session)"
        ;;
    x11)
        echo "    warning: session is X11 — the extension targets the"
        echo "    GNOME Wayland session; behaviour may differ"
        ;;
    *)
        echo "    session: ${XDG_SESSION_TYPE:-unset} (not in a graphical"
        echo "    session? install still works; enable after login)"
        ;;
esac

# Extension dir writable (or creatable).
ext_parent="$(dirname "$EXT_DIR")"
if [ -d "$EXT_DIR" ]; then
    [ -w "$EXT_DIR" ] || {
        echo "    error: $EXT_DIR is not writable" >&2; exit 1; }
elif [ -d "$ext_parent" ] && [ ! -w "$ext_parent" ]; then
    echo "    error: $ext_parent is not writable" >&2
    exit 1
fi
echo "    extension dir: $EXT_DIR (writable)"

# --- Sync extension -------------------------------------------------
echo "==> Extension: $SRC_DIR -> $EXT_DIR"
for f in extension.js metadata.json; do
    if [ -f "$EXT_DIR/$f" ] && ! cmp -s "$SRC_DIR/$f" "$EXT_DIR/$f"; then
        echo "    $f: installed copy differs from checkout (stale) — updating"
    elif [ -f "$EXT_DIR/$f" ]; then
        echo "    $f: already up to date"
    else
        echo "    $f: not installed yet"
    fi
done
run mkdir -p "$EXT_DIR"
run install -m644 "$SRC_DIR/extension.js" "$EXT_DIR/extension.js"
run install -m644 "$SRC_DIR/metadata.json" "$EXT_DIR/metadata.json"

if command -v gnome-extensions >/dev/null 2>&1; then
    echo "==> Enabling $UUID"
    run gnome-extensions enable "$UUID" || \
        echo "    warning: enable failed (Shell may need a relogin first)"
else
    echo "==> gnome-extensions not found — enable manually:"
    echo "    gnome-extensions enable $UUID"
fi
echo "    Note: on Wayland, GNOME Shell may keep running the old"
echo "    extension code until you log out and back in. Verify with:"
echo "    gnome-extensions info $UUID"

if [ "$START" -eq 1 ]; then
    if command -v systemctl >/dev/null 2>&1 && \
       systemctl --user cat tos-face-ambient.service >/dev/null 2>&1; then
        echo "==> Restarting tos-face-ambient.service"
        run systemctl --user restart tos-face-ambient.service
    else
        echo "==> --start: tos-face-ambient.service not found —"
        echo "    install the units first (make install-user)"
    fi
fi

echo "==> Verifying"
fail=0
if [ "$DRY_RUN" -eq 1 ]; then
    echo "    [dry-run] verification skipped"
else
    for f in extension.js metadata.json; do
        if cmp -s "$SRC_DIR/$f" "$EXT_DIR/$f"; then
            echo "    $f: installed copy matches checkout"
        else
            echo "    $f: MISMATCH between installed copy and checkout" >&2
            fail=1
        fi
    done
    if command -v gnome-extensions >/dev/null 2>&1; then
        state="$(gnome-extensions info "$UUID" 2>/dev/null | \
                 sed -n 's/^[[:space:]]*State:[[:space:]]*//p' || true)"
        echo "    extension state: ${state:-unknown (check after relogin)}"
    fi
fi

if [ "$fail" -ne 0 ]; then
    echo "Verification FAILED — see above." >&2
    exit 1
fi
echo "Done. If the extension code changed, log out and back in so"
echo "GNOME Shell loads the new copy, then confirm the face surfaces"
echo "appear without a manual restart."
