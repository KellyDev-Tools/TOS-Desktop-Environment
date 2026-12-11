/// TOS Android face: a terminal and a chip system.
///
/// A thin face (Architecture §26.3): it paints the Brain's grid,
/// sends raw key/text input uninterpreted, and overlays the
/// accelerator chips (§7.7) fed by Brain-held context. No prompt
/// overlay, no placement UI, no parked satellite features — the
/// terminal stays a completely normal terminal, and the chips
/// accelerate typing into it.
library;

import 'dart:async';

import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'src/brain_client.dart';
import 'src/chips.dart';
import 'src/grid_painter.dart';
import 'src/terminal_input.dart';
import 'src/theme.dart';

const _hostPrefsKey = 'tos_remote_host';
const _tokenPrefsKey = 'tos_auth_token';

void main() {
  runApp(const TOSFaceApp());
}

class TOSFaceApp extends StatelessWidget {
  const TOSFaceApp({super.key, this.client, this.initialHost, this.initialToken});

  /// Injectable for tests; normally the screen owns its client.
  final BrainClient? client;

  /// Injectable for tests; normally read from preferences.
  final String? initialHost;

  /// Injectable for tests; normally read from preferences.
  final String? initialToken;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'TOS Face',
      theme: TOSTheme.darkTheme,
      home: FaceScreen(
          client: client, initialHost: initialHost, initialToken: initialToken),
    );
  }
}

class FaceScreen extends StatefulWidget {
  const FaceScreen({super.key, this.client, this.initialHost, this.initialToken});

  final BrainClient? client;
  final String? initialHost;
  final String? initialToken;

  @override
  State<FaceScreen> createState() => _FaceScreenState();
}

class _FaceScreenState extends State<FaceScreen> with WidgetsBindingObserver {
  late final BrainClient _client;
  late final bool _ownsClient;
  StreamSubscription<void>? _changes;

  final _hostController = TextEditingController();
  final _tokenController = TextEditingController();
  final _inputController = TextEditingController(text: inputSentinel);
  final _inputFocus = FocusNode();
  final _keyGate = KeyArrivalGate();
  bool _editingHost = false;
  bool _hostLoaded = false;
  String? _refusal;

  Size _cell = const Size(8, 17);
  int _lastRows = 0;
  int _lastCols = 0;
  Timer? _resizeTimer;
  double _scrollAcc = 0;
  Timer? _scrollTimer;

  @override
  void initState() {
    super.initState();
    _ownsClient = widget.client == null;
    _client = widget.client ?? BrainClient();
    _cell = measureCell();
    WidgetsBinding.instance.addObserver(this);
    _changes = _client.changes.listen((_) {
      if (!mounted) return;
      if (_client.state == ConnectionState.connected) _refusal = null;
      // An auth refusal lands the user back on the connection
      // setup, where the token can be fixed — not on a dead
      // DISCONNECTED terminal.
      if (_client.authError != null) _editingHost = true;
      setState(() {});
    });
    _inputController.addListener(_onInputChanged);
    _loadHost();
  }

  Future<void> _loadHost() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = widget.initialHost ?? prefs.getString(_hostPrefsKey);
    final savedToken = widget.initialToken ?? prefs.getString(_tokenPrefsKey);
    if (!mounted) return;
    setState(() {
      _hostLoaded = true;
      if (savedToken != null && savedToken.isNotEmpty) {
        _tokenController.text = savedToken;
      }
      if (saved != null && saved.isNotEmpty) {
        _hostController.text = saved;
        final url = normalizeBrainUrl(saved);
        if (url != null) {
          unawaited(_client.connect(url, token: _tokenController.text));
        }
      } else {
        // Unconfigured first run: land on connection setup.
        _editingHost = true;
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Wake trigger: a resumed face retries immediately instead
    // of waiting out a backoff or a half-open socket.
    if (state == AppLifecycleState.resumed) _client.wake();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _changes?.cancel();
    _resizeTimer?.cancel();
    _scrollTimer?.cancel();
    _hostController.dispose();
    _tokenController.dispose();
    _inputController.dispose();
    _inputFocus.dispose();
    if (_ownsClient) unawaited(_client.dispose());
    super.dispose();
  }

  // --- Actions, all loud on refusal ---

  Future<void> _guard(Future<bool> action, String what) async {
    final ok = await action;
    if (!mounted) return;
    setState(() {
      _refusal = ok ? null : 'Not sent — Brain unreachable: $what';
    });
  }

  Future<void> _connectFromField() async {
    final text = _hostController.text.trim();
    final url = normalizeBrainUrl(text);
    if (url == null) {
      setState(() => _refusal = 'Enter a Brain host (tailnet name or IP)');
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_hostPrefsKey, text);
    await prefs.setString(_tokenPrefsKey, _tokenController.text.trim());
    if (!mounted) return;
    setState(() {
      _editingHost = false;
      _refusal = null;
    });
    await _client.connect(url, token: _tokenController.text);
  }

  void _onInputChanged() {
    final value = _inputController.text;
    if (value == inputSentinel) return;
    final captured = diffSentinelInput(value);
    _inputController.value = const TextEditingValue(
      text: inputSentinel,
      selection: TextSelection.collapsed(offset: 1),
    );
    for (final input in captured) {
      if (input.text != null) {
        unawaited(_guard(_client.sendText(input.text!), input.text!));
      } else if (input.key != null) {
        // Enter/Backspace may also arrive as key events; the
        // gate suppresses whichever copy comes second.
        if (!_keyGate.admit(input.key!.key, DateTime.now())) continue;
        unawaited(_guard(_client.sendKey(input.key!), input.key!.key));
      }
    }
  }

  KeyEventResult _onHardwareKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    final ctrl = keyboard.isControlPressed;
    final alt = keyboard.isAltPressed;
    final shift = keyboard.isShiftPressed;
    if (keyboard.isMetaPressed) return KeyEventResult.ignored;

    final label = event.logicalKey.keyLabel;
    final named = namedKeyNames[label];
    final fKey = RegExp(r'^F([1-9]|1[0-2])$').hasMatch(label) ? label : null;
    if (named != null || fKey != null) {
      // Plain Enter/Backspace may also arrive through the field
      // diff, or only here (soft keyboards differ); the gate
      // suppresses whichever copy comes second.
      if (!ctrl &&
          !alt &&
          (named == 'Enter' || named == 'Backspace') &&
          !_keyGate.admit(named!, DateTime.now())) {
        return KeyEventResult.handled;
      }
      final key = named ?? fKey!;
      unawaited(_guard(
        _client.sendKey(TerminalKeyEvent(
            key: key, code: key, ctrl: ctrl, alt: alt, shift: shift)),
        key,
      ));
      return KeyEventResult.handled;
    }
    if ((ctrl || alt) && label.length == 1) {
      final key = label.toLowerCase();
      unawaited(_guard(
        _client.sendKey(TerminalKeyEvent(
            key: key,
            code: 'Key${label.toUpperCase()}',
            ctrl: ctrl,
            alt: alt,
            shift: shift)),
        '${ctrl ? '^' : 'Alt+'}$label',
      ));
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _queueScroll(double deltaPx) {
    _scrollAcc += deltaPx;
    if (_scrollTimer != null) return;
    _scrollTimer = Timer(const Duration(milliseconds: 40), () {
      _scrollTimer = null;
      // Dragging down pulls older lines into view.
      final lines = (_scrollAcc / _cell.height).truncate();
      _scrollAcc = 0;
      if (lines != 0) unawaited(_client.scroll(lines));
    });
  }

  void _maybeResize(Size size) {
    final cols = (size.width / _cell.width).floor().clamp(2, 1000);
    final rows = (size.height / _cell.height).floor().clamp(2, 1000);
    if (rows == _lastRows && cols == _lastCols) return;
    _lastRows = rows;
    _lastCols = cols;
    _resizeTimer?.cancel();
    _resizeTimer = Timer(const Duration(milliseconds: 100), () {
      if (_client.state == ConnectionState.connected) {
        unawaited(_client.resize(rows, cols));
      }
    });
  }

  // --- Layout ---

  @override
  Widget build(BuildContext context) {
    final scope = _client.scope;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _statusBar(scope),
            if (_editingHost) _connectPanel(),
            if (_client.authError != null || _refusal != null)
              _refusalBanner(_client.authError ?? _refusal!),
            Expanded(child: _terminal()),
            _chipsPanel(),
          ],
        ),
      ),
    );
  }

  Widget _statusBar(ConnectionScope scope) {
    final connected = _client.state == ConnectionState.connected;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color:
                  connected ? const Color(0xFF69F0AE) : const Color(0xFFFF5252),
            ),
          ),
          const SizedBox(width: 8),
          Text(_client.chipState.sectorName ?? 'TOS'),
          const SizedBox(width: 8),
          Text(
            scope.label,
            key: const Key('connection-state-badge'),
            style: TextStyle(
              fontSize: 10,
              letterSpacing: 0.8,
              color: TOSTheme.text.withValues(alpha: 0.75),
            ),
          ),
          const Spacer(),
          if (_client.url != null)
            Text(_client.url!.host,
                style: TextStyle(
                    fontSize: 11, color: TOSTheme.text.withValues(alpha: 0.6))),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: 'Brain host',
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            onPressed: () => setState(() => _editingHost = !_editingHost),
          ),
        ],
      ),
    );
  }

  Widget _connectPanel() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _hostController,
            key: const Key('brain-host-field'),
            decoration: const InputDecoration(
              labelText: 'Brain host',
              hintText: 'tailnet name or IP (port 7001 assumed)',
              border: OutlineInputBorder(),
            ),
            keyboardType: TextInputType.url,
            autocorrect: false,
            enableSuggestions: false,
            onSubmitted: (_) => _connectFromField(),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _tokenController,
            key: const Key('brain-token-field'),
            decoration: const InputDecoration(
              labelText: 'Auth token',
              hintText: 'only if the Brain requires one',
              border: OutlineInputBorder(),
            ),
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            onSubmitted: (_) => _connectFromField(),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  key: const Key('brain-connect-button'),
                  style:
                      FilledButton.styleFrom(minimumSize: const Size(44, 44)),
                  onPressed: _hostLoaded ? _connectFromField : null,
                  child: const Text('Connect'),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                style:
                    OutlinedButton.styleFrom(minimumSize: const Size(44, 44)),
                onPressed: () async {
                  await _client.disconnect();
                  if (mounted) setState(() {});
                },
                child: const Text('Disconnect'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _refusalBanner(String message) {
    return Container(
      key: const Key('loud-refusal-banner'),
      width: double.infinity,
      color: const Color(0xFF5C1A1A),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Text(message, style: const TextStyle(color: Color(0xFFFFCDD2))),
    );
  }

  Widget _terminal() {
    final snap = _client.snapshot;
    return LayoutBuilder(
      builder: (context, constraints) {
        _maybeResize(constraints.biggest);
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                key: const Key('terminal-pane'),
                behavior: HitTestBehavior.opaque,
                onTap: () => _inputFocus.requestFocus(),
                onVerticalDragUpdate: (details) =>
                    _queueScroll(details.delta.dy),
                child: CustomPaint(
                  painter: GridPainter(snapshot: snap, cell: _cell),
                ),
              ),
            ),
            // Soft-keyboard path: committed text is forwarded as
            // text events; the field itself holds only a sentinel.
            Positioned(
              left: 0,
              bottom: 0,
              width: 40,
              height: 24,
              child: Opacity(
                opacity: 0.01,
                child: Focus(
                  onKeyEvent: _onHardwareKey,
                  child: TextField(
                    controller: _inputController,
                    focusNode: _inputFocus,
                    autocorrect: false,
                    enableSuggestions: false,
                    keyboardType: TextInputType.multiline,
                    textInputAction: TextInputAction.newline,
                    decoration: const InputDecoration(
                        border: InputBorder.none, isDense: true),
                  ),
                ),
              ),
            ),
            if (snap != null && snap.displayOffset > 0)
              Positioned(
                right: 12,
                bottom: 12,
                child: FilledButton.tonal(
                  key: const Key('grid-scrollback-pill'),
                  style:
                      FilledButton.styleFrom(minimumSize: const Size(44, 44)),
                  onPressed: () =>
                      unawaited(_client.scroll(-snap.displayOffset)),
                  child: Text('↑ ${snap.displayOffset} · LIVE ↵'),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _chip(String label, VoidCallback onTap,
      {Key? key, bool accent = false}) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: OutlinedButton(
        key: key,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(44, 44),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          foregroundColor: accent ? const Color(0xFF00E5FF) : TOSTheme.text,
          side: BorderSide(
            color: accent ? const Color(0xFF00E5FF) : const Color(0x5900E5FF),
          ),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
        ),
        onPressed: onTap,
        child: Text(label),
      ),
    );
  }

  Widget _chipsPanel() {
    final chips = _client.chipState;
    final connected = _client.state == ConnectionState.connected;
    final entries = visibleChipEntries(
      chips.entries,
      showHidden: chips.showHidden,
      filter: chips.chipFilter,
    );
    return Container(
      key: const Key('accel-chips'),
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 52,
            child: !connected
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _client.state == ConnectionState.connecting
                          ? 'CONNECTING…'
                          : 'DISCONNECTED',
                      style: TextStyle(
                          letterSpacing: 0.8,
                          color: TOSTheme.text.withValues(alpha: 0.7)),
                    ),
                  )
                : ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final crumb in breadcrumbs(chips.cwd))
                        _chip(
                          crumb.label,
                          () {
                            final tap = crumbTapText(crumb.path);
                            unawaited(_guard(
                                _client.sendText(tap.text, submit: tap.submit),
                                tap.text));
                          },
                          key: const Key('accel-crumb'),
                        ),
                      if (chips.chipFilter != null)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Center(
                            child: Text('⌕ ${chips.chipFilter}',
                                key: const Key('accel-filter'),
                                style:
                                    const TextStyle(color: Color(0xFF00E5FF))),
                          ),
                        ),
                      for (final entry in entries)
                        _chip(
                          '${entry.isDir ? '📁' : '📄'} ${entry.name}',
                          () {
                            final tap = chipTapText(entry);
                            unawaited(_guard(
                                _client.sendText(tap.text, submit: tap.submit),
                                tap.text));
                          },
                          key: Key(entry.isDir
                              ? 'accel-chip-dir'
                              : 'accel-chip-file'),
                          accent: entry.isDir,
                        ),
                      if (chips.chipFilter != null && entries.isEmpty)
                        const Center(child: Text('no matches')),
                    ],
                  ),
          ),
          if (connected && chips.hasListing) ...[
            const SizedBox(height: 6),
            Row(
              key: const Key('accel-controls-row'),
              children: [
                for (final key in touchKeys)
                  _chip(
                    key.label,
                    () => unawaited(_guard(_client.sendKey(key.ev), key.label)),
                    key: Key('accel-key-${key.id}'),
                  ),
                const Spacer(),
                _chip(
                  '.*',
                  () => unawaited(
                      _guard(_client.setShowHidden(!chips.showHidden), '.*')),
                  key: const Key('accel-toggle-hidden'),
                  accent: chips.showHidden,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
