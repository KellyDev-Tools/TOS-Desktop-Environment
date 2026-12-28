#!/usr/bin/env bash
# Install (or update) the TOS Ambient GNOME Shell extension and make
# the ambient face unit start reliably at login.
#
# Why this script exists: both halves fail silently when done by
# hand. GNOME runs the *installed* copy of the extension, so a stale
# copy under ~/.local/share/gnome-shell/extensions keeps old code
# running no matter what the checkout says. And a face unit gated on
# ConditionEnvironment=WAYLAND_DISPLAY is skipped at login when the
# user manager has not imported WAYLAND_DISPLAY yet — the face
# simply never starts, with no failure anywhere. This script syncs
# the extension from the checkout and binds the unit to
# graphical-session.target instead. Safe to re-run after every pull.
set -euo pipefail

UUID="tos-ambient@kellydev.net"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$SCRIPT_DIR/$UUID"
EXT_DIR="$HOME/.local/share/gnome-shell/extensions/$UUID"
UNIT_DIR="$HOME/.config/systemd/user"
UNIT_NAME="tos-face-ambient.service"
UNIT_PATH="$UNIT_DIR/$UNIT_NAME"

DRY_RUN=0
START=0

usage() {
    cat <<'EOF'
Usage: install.sh [--dry-run] [--start]

Sync the TOS Ambient GNOME extension from this checkout into
~/.local/share/gnome-shell/extensions, enable it, and patch the
tos-face-ambient user unit so it starts with the graphical session
instead of being skipped when WAYLAND_DISPLAY is not yet imported
into the user manager at login.

Options:
  --dry-run   print what would happen, change nothing
  --start     also start/restart tos-face-ambient.service
              (default: leave it stopped and print the command)
  -h, --help  this text
EOF
}

for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        --start) START=1 ;;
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

echo "==> Face unit: $UNIT_PATH"
if [ ! -f "$UNIT_PATH" ]; then
    echo "    warning: unit not found — skipping unit step."
    echo "    The face binary path is host-specific, so this script"
    echo "    does not invent one. Install the units first (see"
    echo "    packaging/systemd-user/install.sh), then re-run."
else
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "    [dry-run] back up to $UNIT_PATH.bak and patch:"
        echo "    [dry-run]   remove ConditionEnvironment=WAYLAND_DISPLAY"
        echo "    [dry-run]   [Unit] After/PartOf/Requires graphical-session binding"
        echo "    [dry-run]   [Install] WantedBy=graphical-session.target"
    else
        cp "$UNIT_PATH" "$UNIT_PATH.bak"
        python3 - "$UNIT_PATH" <<'PYEOF'
import sys

path = sys.argv[1]
lines = open(path).read().splitlines()

# Drop the login-race condition: at login the user manager may not
# have WAYLAND_DISPLAY imported yet, so the unit is skipped silently.
lines = [l for l in lines
         if l.strip() != "ConditionEnvironment=WAYLAND_DISPLAY"]

unit_keys = [
    ("After", "graphical-session.target tos-brain.service tos-face-ui.service"),
    ("PartOf", "graphical-session.target"),
    ("Requires", "tos-brain.service tos-face-ui.service"),
]

def ensure_section(lines, section, key, value):
    """Ensure `key=value` exists in [section], preserving other lines.
    An existing key whose value already covers the requirement is
    left alone; a key with a different value gets the required
    tokens merged in (After/PartOf/Requires/WantedBy all accept
    space-separated lists, possibly across repeated lines)."""
    want = value.split()
    in_section = False
    section_start = None
    have = []
    for i, line in enumerate(lines):
        s = line.strip()
        if s.startswith("[") and s.endswith("]"):
            if in_section:
                break
            in_section = s == f"[{section}]"
            if in_section:
                section_start = i
            continue
        if in_section and s.startswith(key + "="):
            have += s[len(key) + 1:].split()
    missing = [t for t in want if t not in have]
    if not missing:
        return lines
    addition = f"{key}=" + " ".join(missing if have else want)
    if section_start is None:
        return lines + ["", f"[{section}]", addition]
    # Insert at the end of the section.
    end = len(lines)
    for i in range(section_start + 1, len(lines)):
        s = lines[i].strip()
        if s.startswith("[") and s.endswith("]"):
            end = i
            break
    return lines[:end] + [addition] + lines[end:]

for key, value in unit_keys:
    lines = ensure_section(lines, "Unit", key, value)
lines = ensure_section(lines, "Install", "WantedBy",
                       "graphical-session.target")

open(path, "w").write("\n".join(lines) + "\n")
PYEOF
        echo "    patched (backup: $UNIT_PATH.bak)"
    fi
    if command -v systemctl >/dev/null 2>&1; then
        run systemctl --user daemon-reload
        run systemctl --user enable "$UNIT_NAME"
        if [ "$START" -eq 1 ]; then
            echo "==> Starting $UNIT_NAME"
            run systemctl --user restart "$UNIT_NAME"
        else
            echo "    Start it now with:"
            echo "    systemctl --user restart $UNIT_NAME"
        fi
    else
        echo "    systemctl not found — skipping daemon-reload/enable"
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
    if [ -f "$UNIT_PATH" ]; then
        if grep -q '^ConditionEnvironment=WAYLAND_DISPLAY' "$UNIT_PATH"; then
            echo "    unit: WAYLAND_DISPLAY condition still present" >&2
            fail=1
        else
            echo "    unit: no WAYLAND_DISPLAY condition"
        fi
        if grep -A5 '^\[Install\]' "$UNIT_PATH" | \
           grep -q '^WantedBy=.*graphical-session\.target'; then
            echo "    unit: WantedBy includes graphical-session.target"
        else
            echo "    unit: WantedBy missing graphical-session.target" >&2
            fail=1
        fi
    fi
fi

if [ "$fail" -ne 0 ]; then
    echo "Verification FAILED — see above." >&2
    exit 1
fi
echo "Done. If the extension code changed, log out and back in so"
echo "GNOME Shell loads the new copy, then confirm the face surfaces"
echo "appear without a manual restart."
