# TOS Android Face (Flutter)

A thin Android face for TOS: **a terminal and a chip system**,
nothing else. It exists to accelerate current TOS development
from a phone — the Brain may run on a server (e.g. tkserver) and
this face connects to it remotely, the same topology as every
other face.

## What it is

- **Grid terminal painter.** The Brain owns terminal emulation
  (Architecture §26.3): it parses the PTY stream once into a
  screen grid and publishes snapshots/updates. This face paints
  the cells it is given — attributes, colours, cursor — and
  sends raw key/text input back uninterpreted for the Brain to
  encode. No terminal emulation, no output parsing, no input
  encoding in the face. Scrollback is served by the Brain
  (`display_scroll`); drag vertically, tap the LIVE pill to jump
  back. Display state and input routing are keyed by session id.
- **Accelerator chips** (Architecture §7.7). Chip content is
  generated Brain-side — the shell hub's directory listing,
  refreshed by the Brain on cwd change and command completion —
  and sent to the face as state, together with the
  Brain-published typing fragment (`chip_filter`) and the
  Brain-held dotfiles switch (`chips_show_hidden`). The face
  generates no chip content locally: no local directory reads,
  no terminal-output inspection. Its only local work is
  presentation — hiding dotfiles per the Brain-held switch and
  narrowing/ordering entries against the Brain-published
  fragment (prefix matches first). Tapping a chip types into the
  terminal: a directory chip runs `cd`, a file chip inserts the
  name, a breadcrumb chip cds to that ancestor. The controls row
  (Tab/Esc/↑/↓/^C/↵ and the `.*` dotfiles switch) mirrors the
  Svelte face.
- **Connection behaviour** mirrors the Svelte face: sequential
  command queue with type-ahead while connecting, exponential
  reconnect backoff, heartbeat watchdog, resubscribe-on-reconnect
  (the snapshot is the whole truth; there is no replay),
  sequence-gap resync, a LOCAL/REMOTE/CONNECTING/DISCONNECTED
  badge, and loud refusal — input that cannot be delivered is
  reported on screen, never silently dropped.

## Pointing it at a Brain

1. Run a Brain with remote access on, bound to an address the
   phone can reach (the tailnet address is the intended path).
2. Open the face, enter the Brain host (tailnet name or IP;
   port 7001 is assumed, a full `wss://host:port` also works),
   and tap **Connect**. The host is persisted in-app; the gear
   in the status bar reopens the connect panel.
3. Tap the terminal to raise the keyboard and type. Chips
   appear once the Brain's state lands.

The Brain's WebSocket listener is TLS with a self-signed
certificate generated for its bind identity. The face accepts
the certificate of the exact host entered — the transport is
expected to be a private mesh (tailnet). Certificate pinning is
the known follow-up, deferred here exactly as in the Svelte
face.

Only the three remote streams are used (terminal, chip state,
and nothing of the prompt stream): `display_subscribe`,
`terminal_key`, `terminal_text`, `terminal_resize`,
`display_scroll`, `get_state`, `chips_set_show_hidden`, plus the
Brain's `display_update` / `state_delta` / `heartbeat` pushes.
Nothing Brain-side was widened for this face.

## Scope limits

Deliberately not here: the prompt overlay, placement UI, and
every parked satellite feature (search, heuristic, priority,
marketplace, logger, AI). Those stay parked; this face is the
terminal + chips accelerator only. One session is shown (the
primary), though the client is session-keyed throughout.

The `rust/` folder is the previous face's flutter_rust_bridge
crate, left untouched: the rebuilt face is pure Dart and does
not use it. Removing it is a separate cleanup.

## Build and test

```sh
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

Tests cover the protocol client against a fake socket (frame
parsing, reconnect/resync, heartbeat stall, loud refusal,
type-ahead), chip filtering/ordering, sentinel input diffing,
and the face widget (connect form, badge, chip tap typing).
On-device behaviour is verified on the maintainer's phone; the
sandbox build is not a device test.
