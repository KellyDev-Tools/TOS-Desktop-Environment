# TOS Ambient — GNOME Shell extension

Mutter does not implement `wlr-layer-shell`, so on GNOME the
ambient face's three windows arrive as ordinary toplevels instead
of layer surfaces. This extension is the GNOME host adapter: a
**restacker only**. It places the existing face windows —

- **background** (`tos-background`): below all normal windows, on
  every workspace, sized to the monitor, never focused;
- **chips** (`tos-chips`): above normal windows at the top edge,
  never takes keyboard focus;
- **prompt** (`tos-prompt`): above everything while visible,
  focused on summon, focus returned on dismiss.

It renders nothing, connects to no Brain, and knows nothing about
chip content. The UI is the same Svelte face every other host
shows; the face windows are matched by app id
(`net.kellydev.tos.face.ambient`) plus window title, the identity
contract in `../src/surfaces.rs`.

Summon/dismiss is unchanged: bind a hotkey to
`tos-face-ambient --toggle-prompt` as on any other host.

## Install

Use the install script — it is idempotent, so re-run it after
every pull:

```sh
./install.sh            # sync extension, enable, patch face unit
./install.sh --dry-run  # show what would happen, change nothing
./install.sh --start    # also start/restart the face unit
```

It copies `extension.js` + `metadata.json` into
`~/.local/share/gnome-shell/extensions/tos-ambient@kellydev.net/`
(reporting when the installed copy was stale), enables the
extension, and patches `tos-face-ambient.service` (with a `.bak`
backup) to bind to `graphical-session.target`.

Two silent-failure pitfalls it exists to prevent, both hit on
device:

- **Stale installed extension.** GNOME runs the installed copy,
  not the checkout. Updating the repo without re-copying leaves
  old code running and makes proof results meaningless. The
  script diffs installed vs checkout and reports staleness.
- **`ConditionEnvironment=WAYLAND_DISPLAY` login race.** At login
  the user manager may not have `WAYLAND_DISPLAY` imported yet
  when the target starts, so a unit gated on it is skipped
  silently — no failure, face just never appears; a manual
  restart later works, which makes it look intermittent. The
  script removes the condition and binds the unit with
  `After=`/`PartOf=`/`WantedBy=graphical-session.target`
  (plus `Requires=` on the Brain and face UI units) instead.

On Wayland, GNOME Shell may keep running the old extension code
until you log out and back in after an update. Verify with
`gnome-extensions info tos-ambient@kellydev.net` (state ACTIVE)
and confirm the face surfaces appear after login without a manual
restart.

**NixOS (declarative):** package this directory as a
`gnomeExtensions`-style derivation (or copy it into
`~/.local/share/gnome-shell/extensions` via home-manager
`home.file`), and enable it with
`dconf.settings."org/gnome/shell".enabled-extensions = [ "tos-ambient@kellydev.net" ]`.

## Remove

```sh
gnome-extensions disable tos-ambient@kellydev.net
rm -rf ~/.local/share/gnome-shell/extensions/tos-ambient@kellydev.net
```

Disabling disconnects every signal and restores each face
window's pre-adoption above/sticky state; nothing else on the
system is touched. Layer-shell
hosts (KDE, Sway, Hyprland, COSMIC) neither need nor load this
extension and are unaffected.

## Supported versions

GNOME Shell 45–51 (ESM extension style), as declared in
`metadata.json`. Shell extension APIs churn every release; when a
new GNOME lands, bump `shell-version` only after the on-device
checks pass.

## Status

Built and syntax-checked in CI-less conditions. An earlier
on-device proof was attempted on the maintainer's NixOS host and
hit difficulties (which led to the slim-prompt/extra-keys/chip-flow
redesign); the fixes found there are incorporated. **Runtime
verification of the current revision is still pending** — an
acceptance run on a real GNOME session is required before this is
treated as verified, and it is not covered by this repo's test
suite. The checks that decide whether this feels
ambient: background under windows but above wallpaper, chips
glanceable and clickable without stealing focus, prompt
summon → type → dismiss with focus returned, overview/alt-tab
behaviour, and clean disable. Also: a monitor layout change (or
face window moving monitors) while the prompt is visible must
not steal focus, closing the previously focused app while the
prompt is open must dismiss to a live window, and
disable/re-enable must restore expected placement. Verify the
identity contract on the Wayland session: `get_wm_class()`
returns `net.kellydev.tos.face.ambient` for all three windows.
