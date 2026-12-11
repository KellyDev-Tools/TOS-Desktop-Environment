/// Brain protocol client for the Android face.
///
/// The face is a painter of Brain-given display state and a sender
/// of raw input — nothing more (Architecture §26.3). The Brain owns
/// terminal emulation: it parses the PTY stream into a grid and
/// publishes snapshots/updates; this client draws nothing and
/// encodes nothing. It mirrors the Svelte face's connection
/// behaviour: sequential command queue, type-ahead waits for the
/// socket, exponential reconnect backoff, heartbeat watchdog,
/// resubscribe-on-reconnect (the snapshot is the whole truth —
/// there is no replay), and loud refusal (a null result the UI
/// must surface) instead of silently dropped input.
///
/// Display state and input routing are keyed by session id from
/// the start, even though the face shows one session.
///
/// Connection auth: when the user has entered a token, it is
/// presented as the first command on every connect/reconnect,
/// ahead of the command queue — queued type-ahead waits until
/// auth succeeds. A rejected token is a loud refusal
/// ([BrainClient.authError]) and stops the reconnect loop: a
/// wrong token will not fix itself, and hammering the Brain with
/// it helps no one. Explicit reconnect (Connect button, app
/// resume) retries. An empty token presents nothing, for Brains
/// that run without connection auth.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

enum ConnectionState { disconnected, connecting, connected }

/// What the connection-state badge shows: the state word, always.
enum ConnectionScope { local, remote, connecting, disconnected }

extension ConnectionScopeLabel on ConnectionScope {
  String get label => switch (this) {
        ConnectionScope.local => 'LOCAL',
        ConnectionScope.remote => 'REMOTE',
        ConnectionScope.connecting => 'CONNECTING',
        ConnectionScope.disconnected => 'DISCONNECTED',
      };
}

/// One run of consecutive cells sharing a style, as published by
/// the Brain. [fg]/[bg] are `#rrggbb`, or `fg`/`bg`/`cursor` for
/// the face's default colours.
class GridSpan {
  const GridSpan({
    required this.text,
    this.fg = 'fg',
    this.bg = 'bg',
    this.bold = false,
    this.dim = false,
    this.italic = false,
    this.underline = false,
    this.strike = false,
  });

  factory GridSpan.fromJson(Map<String, dynamic> json) => GridSpan(
        text: json['text'] as String? ?? '',
        fg: json['fg'] as String? ?? 'fg',
        bg: json['bg'] as String? ?? 'bg',
        bold: json['bold'] as bool? ?? false,
        dim: json['dim'] as bool? ?? false,
        italic: json['italic'] as bool? ?? false,
        underline: json['underline'] as bool? ?? false,
        strike: json['strike'] as bool? ?? false,
      );

  final String text;
  final String fg;
  final String bg;
  final bool bold;
  final bool dim;
  final bool italic;
  final bool underline;
  final bool strike;
}

/// The whole visible screen of one session, as published.
class GridSnapshot {
  const GridSnapshot({
    required this.cols,
    required this.rows,
    required this.seq,
    required this.displayOffset,
    required this.cursorCol,
    required this.cursorRow,
    required this.cursorVisible,
    required this.lines,
  });

  factory GridSnapshot.fromJson(Map<String, dynamic> json) => GridSnapshot(
        cols: (json['cols'] as num?)?.toInt() ?? 0,
        rows: (json['rows'] as num?)?.toInt() ?? 0,
        seq: (json['seq'] as num?)?.toInt() ?? 0,
        displayOffset: (json['display_offset'] as num?)?.toInt() ?? 0,
        cursorCol: (json['cursor_col'] as num?)?.toInt() ?? 0,
        cursorRow: (json['cursor_row'] as num?)?.toInt() ?? 0,
        cursorVisible: json['cursor_visible'] as bool? ?? false,
        lines: [
          for (final row in (json['lines'] as List? ?? const []))
            [
              for (final span in (row as List? ?? const []))
                GridSpan.fromJson((span as Map).cast<String, dynamic>()),
            ],
        ],
      );

  final int cols;
  final int rows;

  /// Monotonic counter bumped on every grid change.
  final int seq;

  /// Lines scrolled back into history (0 = live bottom).
  final int displayOffset;
  final int cursorCol;
  final int cursorRow;
  final bool cursorVisible;
  final List<List<GridSpan>> lines;

  List<String> get rowsText =>
      [for (final row in lines) row.map((s) => s.text).join()];
}

/// A parsed `display_snapshot:` / `display_update:` frame.
class DisplayFrame {
  const DisplayFrame({
    required this.isSnapshot,
    required this.session,
    required this.snapshot,
  });

  final bool isSnapshot;
  final String session;
  final GridSnapshot snapshot;
}

/// Parse a display frame, or return null if [message] is not one.
/// The session id itself contains ':' — the JSON payload starts at
/// the first '{'.
DisplayFrame? parseDisplayFrame(String message) {
  final String kind;
  final bool isSnapshot;
  if (message.startsWith('display_snapshot:')) {
    kind = 'display_snapshot:';
    isSnapshot = true;
  } else if (message.startsWith('display_update:')) {
    kind = 'display_update:';
    isSnapshot = false;
  } else {
    return null;
  }
  final rest = message.substring(kind.length);
  final jsonStart = rest.indexOf('{');
  if (jsonStart < 2) return null; // need a session and its ':'
  try {
    final decoded = jsonDecode(rest.substring(jsonStart));
    if (decoded is! Map) return null;
    return DisplayFrame(
      isSnapshot: isSnapshot,
      session: rest.substring(0, jsonStart - 1),
      snapshot: GridSnapshot.fromJson(decoded.cast<String, dynamic>()),
    );
  } catch (_) {
    // A malformed push is ignored; the next update or a
    // resubscribe restores the truth.
    return null;
  }
}

/// The chip-relevant slice of Brain state: the active hub's
/// directory listing and dynamic-chip fields (§7.7). Everything
/// else in `get_state` belongs to surfaces this face does not
/// render, so it is not modelled.
class ChipState {
  const ChipState({
    this.sectorName,
    this.cwd = '',
    this.listingPath,
    this.entries = const [],
    this.chipFilter,
    this.showHidden = false,
  });

  final String? sectorName;
  final String cwd;
  final String? listingPath;
  final List<ChipEntry> entries;
  final String? chipFilter;
  final bool showHidden;

  bool get hasListing => listingPath != null;
}

class ChipEntry {
  const ChipEntry({required this.name, required this.isDir, this.size = 0});

  final String name;
  final bool isDir;
  final int size;
}

/// Extract the chip slice from a `get_state` / `state_delta`
/// payload. Returns null when the payload is not state JSON.
ChipState? parseChipState(String payload) {
  try {
    final decoded = jsonDecode(payload);
    if (decoded is! Map) return null;
    final state = decoded.cast<String, dynamic>();
    final sectors = state['sectors'] as List? ?? const [];
    if (sectors.isEmpty) return const ChipState();
    final sectorIndex = (state['active_sector_index'] as num?)?.toInt() ?? 0;
    if (sectorIndex < 0 || sectorIndex >= sectors.length) {
      return const ChipState();
    }
    final sector = (sectors[sectorIndex] as Map).cast<String, dynamic>();
    final hubs = sector['hubs'] as List? ?? const [];
    final hubIndex = (sector['active_hub_index'] as num?)?.toInt() ?? 0;
    if (hubIndex < 0 || hubIndex >= hubs.length) {
      return ChipState(sectorName: sector['name'] as String?);
    }
    final hub = (hubs[hubIndex] as Map).cast<String, dynamic>();
    final listing = hub['shell_listing'] as Map?;
    return ChipState(
      sectorName: sector['name'] as String?,
      cwd: (listing?['path'] as String?) ??
          (hub['current_directory'] as String? ?? ''),
      listingPath: listing?['path'] as String?,
      entries: [
        for (final e in (listing?['entries'] as List? ?? const []))
          ChipEntry(
            name: (e as Map)['name'] as String? ?? '',
            isDir: e['is_dir'] as bool? ?? false,
            size: (e['size'] as num?)?.toInt() ?? 0,
          ),
      ],
      chipFilter: hub['chip_filter'] as String?,
      showHidden: hub['chips_show_hidden'] as bool? ?? false,
    );
  } catch (_) {
    return null;
  }
}

/// Normalize what the user typed into a Brain WebSocket URL.
/// Accepts `host`, `host:port`, or a full `ws(s)://` URL. The
/// Brain's WebSocket listener is TLS-only, so plain `ws://` is
/// upgraded the same way the Svelte face migrates saved hosts.
Uri? normalizeBrainUrl(String input) {
  var text = input.trim();
  if (text.isEmpty) return null;
  if (text.startsWith('ws://')) text = 'wss://${text.substring(5)}';
  if (!text.contains('://')) text = 'wss://$text';
  final uri = Uri.tryParse(text);
  if (uri == null || uri.host.isEmpty) return null;
  if (!uri.hasPort) {
    return uri.replace(port: 7001);
  }
  return uri;
}

bool isLocalHost(String host) =>
    host == 'localhost' || host == '127.0.0.1' || host == '::1';

/// The socket surface the client needs, so tests can drive a fake.
abstract interface class BrainSocket {
  Stream<String> get messages;
  void add(String message);
  Future<void> close();
}

typedef BrainSocketConnector = Future<BrainSocket> Function(Uri url);

class _WebSocketBrainSocket implements BrainSocket {
  _WebSocketBrainSocket(WebSocket ws)
      : _ws = ws,
        _messages =
            ws.where((m) => m is String).cast<String>().asBroadcastStream();

  final WebSocket _ws;
  final Stream<String> _messages;

  @override
  Stream<String> get messages => _messages;

  @override
  void add(String message) => _ws.add(message);

  @override
  Future<void> close() => _ws.close();
}

/// Connect over the Brain's TLS WebSocket. The Brain serves a
/// self-signed certificate (generated for its bind identity), so
/// certificate validation cannot succeed the public-CA way; the
/// face accepts the certificate of the exact host the user
/// entered — the transport is expected to be a private mesh
/// (tailnet), and cert pinning remains the known follow-up the
/// Svelte face also defers.
Future<BrainSocket> connectBrainSocket(Uri url) async {
  final client = HttpClient()
    ..badCertificateCallback = (cert, host, port) => host == url.host;
  final ws = await WebSocket.connect(url.toString(), customClient: client);
  return _WebSocketBrainSocket(ws);
}

/// A raw key event in the capturer's own terms. The Brain encodes
/// it against the session's emulation state; the face never does.
class TerminalKeyEvent {
  const TerminalKeyEvent({
    required this.key,
    this.code,
    this.ctrl = false,
    this.alt = false,
    this.shift = false,
  });

  final String key;
  final String? code;
  final bool ctrl;
  final bool alt;
  final bool shift;

  Map<String, dynamic> toJson({String? session}) => {
        'key': key,
        if (code != null) 'code': code,
        'ctrl': ctrl,
        'alt': alt,
        'shift': shift,
        if (session != null) 'session': session,
      };
}

class BrainClient {
  BrainClient({
    BrainSocketConnector connector = connectBrainSocket,
    this.commandTimeout = const Duration(seconds: 5),
    this.heartbeatTimeout = const Duration(seconds: 5),
    this.reconnectBase = const Duration(seconds: 1),
    this.reconnectMax = const Duration(seconds: 30),
    Random? random,
  })  : _connector = connector,
        _random = random ?? Random();

  final BrainSocketConnector _connector;
  final Duration commandTimeout;
  final Duration heartbeatTimeout;
  final Duration reconnectBase;
  final Duration reconnectMax;
  final Random _random;

  ConnectionState _state = ConnectionState.disconnected;
  Uri? _url;
  String _authToken = '';
  String? _authError;
  bool _authFailed = false;
  BrainSocket? _socket;
  StreamSubscription<String>? _sub;
  Timer? _reconnectTimer;
  Timer? _heartbeatTimer;
  int _reconnectAttempts = 0;
  bool _hasConnectedBefore = false;
  bool _disposed = false;
  int _nextId = 0;

  /// Display state per session id; the face shows [activeSession].
  final Map<String, GridSnapshot> sessions = {};
  String? activeSession;
  ChipState chipState = const ChipState();

  final _changes = StreamController<void>.broadcast();

  /// Fires whenever anything the UI paints may have changed.
  Stream<void> get changes => _changes.stream;

  ConnectionState get state => _state;
  Uri? get url => _url;

  /// Why authentication last failed, for the loud-refusal banner.
  /// Null when auth has not failed (or has since succeeded).
  String? get authError => _authError;

  ConnectionScope get scope {
    switch (_state) {
      case ConnectionState.connecting:
        return ConnectionScope.connecting;
      case ConnectionState.disconnected:
        return ConnectionScope.disconnected;
      case ConnectionState.connected:
        return isLocalHost(_url?.host ?? '')
            ? ConnectionScope.local
            : ConnectionScope.remote;
    }
  }

  GridSnapshot? get snapshot =>
      activeSession == null ? null : sessions[activeSession];

  void _emit() {
    if (!_changes.isClosed) _changes.add(null);
  }

  /// Point the face at [url] and connect, presenting [token] as
  /// the connection auth token (empty = present nothing).
  /// Changing the target drops the old connection and its session
  /// state: snapshots from another Brain are not this Brain's
  /// truth.
  Future<void> connect(Uri url, {String token = ''}) async {
    if (_url != url) {
      sessions.clear();
      activeSession = null;
      chipState = const ChipState();
      _hasConnectedBefore = false;
      _reconnectAttempts = 0;
    }
    _url = url;
    _authToken = token.trim();
    _authError = null;
    _authFailed = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _open();
  }

  Future<void> _open() async {
    final url = _url;
    if (url == null || _disposed) return;
    if (_state == ConnectionState.connecting) return;
    await _teardownSocket();
    _state = ConnectionState.connecting;
    _emit();
    final BrainSocket socket;
    try {
      socket = await _connector(url);
    } catch (_) {
      _state = ConnectionState.disconnected;
      _emit();
      _scheduleReconnect();
      return;
    }
    if (_disposed || _url != url) {
      await socket.close();
      return;
    }
    _socket = socket;
    _sub = socket.messages.listen(
      _onMessage,
      onDone: _onSocketClosed,
      onError: (_) => _onSocketClosed(),
    );
    // Auth first, ahead of the queue: type-ahead waiters are not
    // released and the state does not flip to connected until
    // the Brain accepts the token. The badge reads CONNECTING
    // meanwhile, which is the truth.
    if (_authToken.isNotEmpty) {
      final ok = await _authenticate(socket);
      if (!ok) {
        // _authenticate has set authError; stay disconnected and
        // do not schedule reconnect — a wrong token will not fix
        // itself. Connect/resume retries explicitly. (The socket
        // closing under a rejected auth may already have armed
        // the reconnect timer via _onSocketClosed; disarm it.)
        _authFailed = true;
        _reconnectTimer?.cancel();
        _reconnectTimer = null;
        _state = ConnectionState.disconnected;
        await _teardownSocket();
        _emit();
        return;
      }
      if (_disposed || _url != url || _socket != socket) return;
    }
    _authError = null;
    _state = ConnectionState.connected;
    _reconnectAttempts = 0;
    final reconnected = _hasConnectedBefore;
    _hasConnectedBefore = true;
    _resetHeartbeat();
    _releaseOpenWaiters();
    _emit();
    // The snapshot is the whole truth, first connect and reconnect
    // alike; chip state likewise starts from a full get_state.
    unawaited(_syncAfterConnect(resync: reconnected));
  }

  /// Present the auth token as the first command on [socket].
  /// Runs outside the sequential queue — nothing else may go
  /// first — and answers whether the Brain accepted it.
  Future<bool> _authenticate(BrainSocket socket) async {
    final id = '${_nextId++}';
    final completer = Completer<String?>();
    late StreamSubscription<String> sub;
    sub = socket.messages.listen(
      (message) {
        if (message.startsWith('res:$id:')) {
          sub.cancel();
          if (!completer.isCompleted) {
            completer.complete(message.substring(id.length + 5));
          }
        }
      },
      onDone: () {
        if (!completer.isCompleted) completer.complete(null);
      },
      onError: (_) {
        if (!completer.isCompleted) completer.complete(null);
      },
    );
    socket.add('cmd:$id:auth:$_authToken');
    final res = await completer.future.timeout(commandTimeout, onTimeout: () {
      sub.cancel();
      return null;
    });
    if (res != null && !res.startsWith('ERROR')) return true;
    _authError = res == null
        ? 'Brain did not answer authentication — check the host and token'
        : 'Brain rejected the auth token — check it matches the Brain\'s configured token';
    return false;
  }

  /// A stream command came back refused for auth reasons (the
  /// Brain requires a token and this face presented none, or the
  /// token stopped being accepted). Surface it loudly and stop:
  /// no reconnect loop against a Brain that will keep refusing.
  void _failAuth(String response) {
    if (_authFailed) return;
    _authFailed = true;
    _authError = response.contains('authentication required')
        ? 'Brain requires an auth token — enter it in the connection settings'
        : 'Brain rejected the auth token — check it matches the Brain\'s configured token';
    _state = ConnectionState.disconnected;
    _heartbeatTimer?.cancel();
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    unawaited(_teardownSocket());
    _emit();
  }

  Future<void> _syncAfterConnect({required bool resync}) async {
    final state = await sendCommand('get_state:');
    if (state != null) {
      final parsed = parseChipState(state);
      if (parsed != null) {
        chipState = parsed;
        _emit();
      }
    }
    await subscribe(activeSession);
  }

  /// Subscribe to a session's display state (null = primary).
  /// The answering snapshot resets that session's baseline.
  Future<bool> subscribe(String? session) async {
    final res = await sendCommand('display_subscribe:${session ?? ''}');
    if (res == null) return false;
    final frame = parseDisplayFrame(res);
    if (frame == null) return false;
    _applyFrame(frame);
    return true;
  }

  void _onMessage(String message) {
    if (message == 'heartbeat') {
      _resetHeartbeat();
      return;
    }
    if (message.startsWith('state_delta:')) {
      _resetHeartbeat();
      final parsed = parseChipState(message.substring(12));
      if (parsed != null) {
        chipState = parsed;
        _emit();
      }
      return;
    }
    final frame = parseDisplayFrame(message);
    if (frame != null) {
      _applyFrame(frame);
      return;
    }
    // res:<id>:… replies are consumed by the command queue's
    // listeners on the same stream; anything else is not ours.
  }

  bool _resyncPending = false;

  void _applyFrame(DisplayFrame frame) {
    if (frame.isSnapshot) {
      // A snapshot is an explicit resync: it always lands and
      // resets the baseline — after a Brain restart the session
      // id and sequence start over, and the snapshot is the only
      // thing that can say so.
      sessions[frame.session] = frame.snapshot;
      activeSession ??= frame.session;
      if (frame.session == activeSession) _resyncPending = false;
      _emit();
      return;
    }
    // Updates belong to a known session, in sequence. Stale
    // out-of-order updates are ignored; a sequence gap means
    // frames were coalesced or lost, so resync from a snapshot
    // (guarded so a burst of gaps asks once).
    final current = sessions[frame.session];
    if (current == null) return;
    if (frame.snapshot.seq < current.seq) return;
    final gap = frame.snapshot.seq > current.seq + 1;
    sessions[frame.session] = frame.snapshot;
    _emit();
    if (gap && !_resyncPending) {
      _resyncPending = true;
      unawaited(subscribe(frame.session).then((_) {
        _resyncPending = false;
      }));
    }
  }

  void _resetHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer(heartbeatTimeout, () {
      // Heartbeat stall: the socket may be half-open. Disconnect
      // plainly — recovery waits for a wake trigger (app resume,
      // network return, or the user), it does not start the
      // backoff loop against a Brain that may be mid-restart.
      unawaited(disconnect());
    });
  }

  void _onSocketClosed() {
    if (_state == ConnectionState.disconnected) return;
    _state = ConnectionState.disconnected;
    _heartbeatTimer?.cancel();
    _emit();
    // After an auth failure the socket closing is expected; the
    // reconnect loop stays stopped until an explicit retry.
    if (!_authFailed) _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_disposed || _url == null || _reconnectTimer != null) return;
    // Exponential backoff with jitter: 1s, 2s, 4s, … capped.
    final backoffMs = min(
      reconnectBase.inMilliseconds * (1 << min(_reconnectAttempts, 10)),
      reconnectMax.inMilliseconds,
    );
    _reconnectAttempts += 1;
    final delay = Duration(
        milliseconds: (backoffMs * (0.8 + _random.nextDouble() * 0.4)).round());
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      unawaited(_open());
    });
  }

  /// Wake trigger: sleep/wake and network returns often leave a
  /// half-open socket and a pending backoff timer. Retry now
  /// instead of waiting the backoff out.
  void wake() {
    if (_state != ConnectionState.disconnected || _url == null) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempts = 0;
    // App resume is an explicit-ish retry: the Brain's token may
    // have been fixed since the refusal. Bounded by lifecycle
    // events, so this is not a hammer loop.
    _authFailed = false;
    unawaited(_open());
  }

  Future<void> _teardownSocket() async {
    // Not awaited: a stalled close handshake must not block
    // reconnect or disconnect. The socket is dropped either way.
    unawaited(_sub?.cancel() ?? Future.value());
    _sub = null;
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      unawaited(socket.close().catchError((_) {}));
    }
  }

  /// Disconnect and stay disconnected (no reconnect timer).
  Future<void> disconnect() async {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _heartbeatTimer?.cancel();
    _state = ConnectionState.disconnected;
    await _teardownSocket();
    _emit();
  }

  // --- Command dispatch ---

  Future<void> _queue = Future.value();
  final List<Completer<BrainSocket?>> _openWaiters = [];

  Future<BrainSocket?> _waitForOpen() {
    final socket = _socket;
    if (_state == ConnectionState.connected && socket != null) {
      return Future.value(socket);
    }
    // Auth refused: commands fail loudly at once instead of each
    // burning a connect timeout behind the refusal.
    if (_authFailed) return Future.value(null);
    final completer = Completer<BrainSocket?>();
    _openWaiters.add(completer);
    Timer(commandTimeout, () {
      _openWaiters.remove(completer);
      if (!completer.isCompleted) completer.complete(null);
    });
    return completer.future;
  }

  void _releaseOpenWaiters() {
    final waiters = List.of(_openWaiters);
    _openWaiters.clear();
    for (final w in waiters) {
      if (!w.isCompleted) w.complete(_socket);
    }
  }

  /// Send one command and return the Brain's response payload, or
  /// null when it could not be delivered/answered. Null is the
  /// loud refusal: callers that typed on the user's behalf must
  /// surface it, never swallow it.
  ///
  /// Commands run through a sequential queue, and a command
  /// offered while the socket is still connecting waits for it
  /// (bounded by [commandTimeout]): input typed at a face that is
  /// still connecting is type-ahead, not noise to discard.
  Future<String?> sendCommand(String command) {
    final result = _queue.then((_) => _runCommand(command));
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<String?> _runCommand(String command) async {
    final socket = await _waitForOpen();
    if (socket == null) return null;
    final id = '${_nextId++}';
    final completer = Completer<String?>();
    late StreamSubscription<String> sub;
    sub = socket.messages.listen((message) {
      if (message.startsWith('res:$id:')) {
        sub.cancel();
        if (!completer.isCompleted) {
          completer.complete(message.substring(id.length + 5));
        }
      }
    });
    socket.add('cmd:$id:$command');
    final res = await completer.future.timeout(commandTimeout, onTimeout: () {
      sub.cancel();
      return null;
    });
    if (res != null && res.startsWith('ERROR: authentication')) {
      _failAuth(res);
    }
    return res;
  }

  // --- Terminal input (uninterpreted; the Brain encodes) ---

  Future<bool> sendKey(TerminalKeyEvent ev, {String? session}) async {
    final res = await sendCommand(
      'terminal_key:${jsonEncode(ev.toJson(session: session ?? activeSession))}',
    );
    return res != null && !res.startsWith('ERROR');
  }

  /// Type text exactly as if the user typed it, byte for byte.
  /// With [submit], the Brain sends Enter in the same handling.
  Future<bool> sendText(String text,
      {bool submit = false, String? session}) async {
    final res = await sendCommand(
      'terminal_text:${jsonEncode({
            'text': text,
            if (submit) 'submit': true,
            if ((session ?? activeSession) != null)
              'session': session ?? activeSession,
          })}',
    );
    return res != null && !res.startsWith('ERROR');
  }

  Future<bool> resize(int rows, int cols) async {
    final res = await sendCommand('terminal_resize:$rows;$cols');
    return res != null && !res.startsWith('ERROR');
  }

  /// Move the display window into scrollback (positive = older).
  Future<bool> scroll(int deltaLines, {String? session}) async {
    final res = await sendCommand(
        'display_scroll:${session ?? activeSession ?? ''};$deltaLines');
    if (res == null) return false;
    final frame = parseDisplayFrame(res);
    if (frame != null) _applyFrame(frame);
    return frame != null;
  }

  Future<bool> setShowHidden(bool show) async {
    final res = await sendCommand('chips_set_show_hidden:$show');
    return res != null && !res.startsWith('ERROR');
  }

  Future<void> dispose() async {
    _disposed = true;
    await disconnect();
    // Not awaited: close() completes only once every listener
    // has taken the done event, and a listener may outlive us.
    unawaited(_changes.close());
  }
}
