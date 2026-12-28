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

From the repo root (the Makefile is the command index):

```sh
make install-user    # Brain + face UI + ambient face units
make install-gnome   # this extension (GNOME hosts only)
```

Or run the extension script directly — it is idempotent, so
re-run it after every pull:

```sh
bash install.sh            # preflight, sync extension, enable
bash install.sh --dry-run  # show what would happen, change nothing
bash install.sh --start    # also restart tos-face-ambient.service
bash install.sh --force    # install despite GNOME version check
```

Preflight checks before touching anything: GNOME Shell present,
its major version inside `metadata.json`'s `shell-version` list
(45–51; outside fails clearly unless `--force`), the
`gnome-extensions` CLI present, session type (Wayland expected),
and the extension directory writable. It then copies
`extension.js` + `metadata.json` into
`~/.local/share/gnome-shell/extensions/tos-ambient@kellydev.net/`
(reporting when the installed copy was stale), enables the
extension, and verifies the installed copy matches the checkout.
It does **not** touch systemd units — those are
`packaging/systemd-user/`'s job (`make install-user`).

Two silent-failure pitfalls, both hit on device:

- **Stale installed extension.** GNOME runs the installed copy,
  not the checkout. Updating the repo without re-copying leaves
  old code running and makes proof results meaningless. The
  script diffs installed vs checkout and reports staleness.
- **Face skipped at login.** `tos.target` is
  `WantedBy=default.target` and starts before `WAYLAND_DISPLAY`
  is imported into the user manager; the face unit's
  `ConditionEnvironment=WAYLAND_DISPLAY` (deliberate: skip
  cleanly from TTY/SSH) then skips it silently — no failure,
  face just never appears, and a manual restart later works,
  which makes it look intermittent. Fixed at the source: the
  packaged face unit is `WantedBy=graphical-session.target`
  (in addition to `tos.target`), and the packaging installer
  enables it explicitly so that symlink exists.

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
acceptance run on 2026-12-28 found prompt adoption throwing on a
nonexistent MetaWindow `hidden` signal (MetaWindow has no
shown/hidden signals), which aborted placement and could leave
other surfaces unadopted; visibility now derives from the actor's
mapped+visible state and adoption is failure-isolated per window.
Re-proof: `make install-gnome`, log out/in (Wayland Shell caches
extension code), then prompt summon/dismiss/focus-return and chips
above windows. An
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
