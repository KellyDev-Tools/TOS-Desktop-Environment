import 'dart:async';
import 'dart:convert';

import 'package:face_android_flutter/src/brain_client.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeSocket implements BrainSocket {
  final _controller = StreamController<String>.broadcast();
  final List<String> sent = [];

  @override
  Stream<String> get messages => _controller.stream;

  @override
  void add(String message) => sent.add(message);

  @override
  Future<void> close() async {
    if (!_controller.isClosed) await _controller.close();
  }

  void push(String message) => _controller.add(message);

  /// Answer the most recent `cmd:<id>:…` with [payload].
  void answerLast(String payload) {
    final cmd = sent.lastWhere((m) => m.startsWith('cmd:'));
    final id = cmd.split(':')[1];
    push('res:$id:$payload');
  }

  List<String> get commands => [
        for (final m in sent)
          if (m.startsWith('cmd:')) m.substring(m.indexOf(':', 4) + 1),
      ];
}

String snapshotFrame(String session, List<String> lines, int seq,
    {bool update = false}) {
  final json = jsonEncode({
    'cols': 80,
    'rows': lines.length,
    'seq': seq,
    'display_offset': 0,
    'cursor_col': 0,
    'cursor_row': 0,
    'cursor_visible': true,
    'lines': [
      for (final line in lines)
        [
          {'text': line, 'fg': 'fg', 'bg': 'bg'}
        ]
    ],
  });
  return '${update ? 'display_update' : 'display_snapshot'}:$session:$json';
}

String stateJson({String cwd = '/home/tim', String? filter}) => jsonEncode({
      'version': 7,
      'active_sector_index': 0,
      'sectors': [
        {
          'name': 'Main',
          'active_hub_index': 0,
          'hubs': [
            {
              'current_directory': cwd,
              'shell_listing': {
                'path': cwd,
                'entries': [
                  {'name': 'src', 'is_dir': true, 'size': 0},
                  {'name': '.hidden', 'is_dir': false, 'size': 3},
                  {'name': 'README.md', 'is_dir': false, 'size': 10},
                ],
              },
              'chip_filter': filter,
              'chips_show_hidden': false,
            }
          ],
        }
      ],
    });

/// A client wired to a queue of fake sockets, one per connect.
class Rig {
  Rig() {
    client = BrainClient(
      connector: (url) async {
        final socket = FakeSocket();
        sockets.add(socket);
        return socket;
      },
      commandTimeout: const Duration(milliseconds: 300),
      heartbeatTimeout: const Duration(milliseconds: 400),
      reconnectBase: const Duration(milliseconds: 50),
      reconnectMax: const Duration(milliseconds: 200),
    );
  }

  late final BrainClient client;
  final List<FakeSocket> sockets = [];

  FakeSocket get socket => sockets.last;

  Future<void> connect() async {
    await client.connect(Uri.parse('wss://brain.tailnet:7001'));
    // get_state: then display_subscribe:
    await pump();
    socket.answerLast(stateJson());
    await pump();
    socket.answerLast(snapshotFrame('hub:1', ['hello'], 1));
    await pump();
  }

  Future<void> pump() => Future<void>.delayed(Duration.zero);
}

void main() {
  group('frame parsing', () {
    test('display frame with colon-bearing session id', () {
      final frame = parseDisplayFrame(snapshotFrame('hub:42', ['a', 'b'], 9));
      expect(frame, isNotNull);
      expect(frame!.session, 'hub:42');
      expect(frame.isSnapshot, isTrue);
      expect(frame.snapshot.seq, 9);
      expect(frame.snapshot.rowsText, ['a', 'b']);
    });

    test('non-display and malformed frames are ignored', () {
      expect(parseDisplayFrame('heartbeat'), isNull);
      expect(parseDisplayFrame('display_update:x:{nope'), isNull);
      expect(parseDisplayFrame('display_update::{}'), isNull);
    });

    test('chip state extraction', () {
      final chips = parseChipState(stateJson(filter: 're'));
      expect(chips!.sectorName, 'Main');
      expect(chips.cwd, '/home/tim');
      expect(chips.entries.map((e) => e.name), ['src', '.hidden', 'README.md']);
      expect(chips.chipFilter, 're');
      expect(chips.showHidden, isFalse);
      expect(parseChipState('NO_CHANGE'), isNull);
    });

    test('url normalization', () {
      expect(normalizeBrainUrl('tkserver')?.toString(), 'wss://tkserver:7001');
      expect(normalizeBrainUrl('100.64.0.2:7001')?.toString(),
          'wss://100.64.0.2:7001');
      expect(
          normalizeBrainUrl('ws://host:7001')?.toString(), 'wss://host:7001');
      expect(normalizeBrainUrl('  '), isNull);
    });
  });

  group('connection lifecycle', () {
    test('first connect: REMOTE badge, state + snapshot land', () async {
      final rig = Rig();
      expect(rig.client.scope, ConnectionScope.disconnected);
      await rig.connect();
      expect(rig.client.state, ConnectionState.connected);
      expect(rig.client.scope, ConnectionScope.remote);
      expect(rig.client.snapshot?.rowsText, ['hello']);
      expect(rig.client.chipState.cwd, '/home/tim');
      expect(rig.socket.commands, ['get_state:', 'display_subscribe:']);
      await rig.client.dispose();
    });

    test('localhost target badges LOCAL', () async {
      final rig = Rig();
      await rig.client.connect(Uri.parse('wss://127.0.0.1:7001'));
      await rig.pump();
      rig.socket.answerLast(stateJson());
      await rig.pump();
      rig.socket.answerLast(snapshotFrame('s', ['x'], 1));
      await rig.pump();
      expect(rig.client.scope, ConnectionScope.local);
      await rig.client.dispose();
    });

    test('updates apply in sequence; stale and foreign are ignored', () async {
      final rig = Rig();
      await rig.connect();
      rig.socket.push(snapshotFrame('hub:1', ['two'], 2, update: true));
      await rig.pump();
      expect(rig.client.snapshot?.rowsText, ['two']);
      rig.socket.push(snapshotFrame('hub:1', ['stale'], 1, update: true));
      rig.socket.push(snapshotFrame('other:9', ['foreign'], 5, update: true));
      await rig.pump();
      expect(rig.client.snapshot?.rowsText, ['two']);
      expect(rig.client.sessions.containsKey('other:9'), isFalse);
      await rig.client.dispose();
    });

    test('sequence gap resyncs from a snapshot', () async {
      final rig = Rig();
      await rig.connect();
      rig.socket.push(snapshotFrame('hub:1', ['jumped'], 10, update: true));
      await rig.pump();
      // A resubscribe for the session went out.
      expect(rig.socket.commands.last, 'display_subscribe:hub:1');
      rig.socket.answerLast(snapshotFrame('hub:1', ['truth'], 10));
      await rig.pump();
      expect(rig.client.snapshot?.rowsText, ['truth']);
      await rig.client.dispose();
    });

    test('abnormal close reconnects with backoff and resyncs', () async {
      final rig = Rig();
      await rig.connect();
      await rig.socket.close();
      await rig.pump();
      expect(rig.client.scope, ConnectionScope.disconnected);
      // Backoff (50ms base, jittered) then a fresh socket.
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(rig.sockets.length, 2);
      await rig.pump();
      rig.socket.answerLast(stateJson());
      await rig.pump();
      // Resubscribe names the known session.
      expect(rig.socket.commands.last, 'display_subscribe:hub:1');
      rig.socket.answerLast(snapshotFrame('hub:1', ['back'], 1));
      await rig.pump();
      expect(rig.client.snapshot?.rowsText, ['back']);
      await rig.client.dispose();
    });

    test('heartbeat stall disconnects without backoff; wake recovers',
        () async {
      final rig = Rig();
      await rig.connect();
      // No heartbeat/state_delta for >400ms: watchdog fires.
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(rig.client.state, ConnectionState.disconnected);
      final countAfterStall = rig.sockets.length;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(rig.sockets.length, countAfterStall,
          reason: 'stall must not start the backoff loop');
      rig.client.wake();
      await rig.pump();
      expect(rig.sockets.length, countAfterStall + 1);
      await rig.client.dispose();
    });

    test('input while disconnected is refused loudly, not dropped', () async {
      final rig = Rig();
      // Never connected: the command waits out its bound, then null.
      final ok = await rig.client.sendText('ls', submit: true);
      expect(ok, isFalse);
      await rig.client.dispose();
    });

    test('type-ahead during connect is delivered once open', () async {
      final rig = Rig();
      final connecting =
          rig.client.connect(Uri.parse('wss://brain.tailnet:7001'));
      final sent = rig.client.sendText('ls', submit: true);
      await connecting;
      await rig.pump();
      // The type-ahead was queued first and is delivered first.
      expect(rig.socket.commands.first, startsWith('terminal_text:'));
      rig.socket.answerLast('OK');
      expect(await sent, isTrue);
      await rig.pump();
      rig.socket.answerLast(stateJson());
      await rig.pump();
      rig.socket.answerLast(snapshotFrame('hub:1', ['x'], 1));
      await rig.pump();
      expect(rig.client.snapshot?.rowsText, ['x']);
      await rig.client.dispose();
    });

    test('auth token is presented first, ahead of queued type-ahead',
        () async {
      final rig = Rig();
      final connecting = rig.client
          .connect(Uri.parse('wss://brain.tailnet:7001'), token: 's3cret');
      final sent = rig.client.sendText('ls', submit: true);
      await rig.pump();
      await rig.pump();
      // Auth jumps the queue; nothing else has been sent and the
      // badge truthfully reads connecting until it succeeds.
      expect(rig.socket.commands, ['auth:s3cret']);
      expect(rig.client.state, ConnectionState.connecting);
      rig.socket.answerLast('OK');
      await connecting;
      await rig.pump();
      expect(rig.client.state, ConnectionState.connected);
      expect(rig.client.authError, isNull);
      // Queued type-ahead now flows.
      expect(rig.socket.commands[1], startsWith('terminal_text:'));
      rig.socket.answerLast('OK');
      expect(await sent, isTrue);
      await rig.pump();
      rig.socket.answerLast(stateJson());
      await rig.pump();
      rig.socket.answerLast(snapshotFrame('hub:1', ['x'], 1));
      await rig.pump();
      await rig.client.dispose();
    });

    test('rejected token is a loud refusal and stops the reconnect loop',
        () async {
      final rig = Rig();
      final connecting = rig.client
          .connect(Uri.parse('wss://brain.tailnet:7001'), token: 'wrong');
      await rig.pump();
      await rig.pump();
      rig.socket
          .answerLast('ERROR: authentication failed — token rejected');
      await connecting;
      await rig.pump();
      expect(rig.client.state, ConnectionState.disconnected);
      expect(rig.client.authError, contains('rejected the auth token'));
      // No hammering: well past the reconnect base, still one socket.
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(rig.sockets.length, 1);
      await rig.client.dispose();
    });

    test('auth-required refusal without a token surfaces loudly', () async {
      final rig = Rig();
      final connecting =
          rig.client.connect(Uri.parse('wss://brain.tailnet:7001'));
      await connecting;
      await rig.pump();
      // No token configured on the face: nothing presented, the
      // Brain refuses get_state, and that refusal is surfaced.
      expect(rig.socket.commands, ['get_state:']);
      rig.socket.answerLast(
          'ERROR: authentication required — present auth:<token>');
      await rig.pump();
      await rig.pump();
      expect(rig.client.authError, contains('requires an auth token'));
      expect(rig.client.state, ConnectionState.disconnected);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(rig.sockets.length, 1,
          reason: 'no reconnect loop against a refusing Brain');
      await rig.client.dispose();
    });

    test('key/text payloads are session-keyed and uninterpreted', () async {
      final rig = Rig();
      await rig.connect();
      final keyFuture = rig.client
          .sendKey(const TerminalKeyEvent(key: 'ArrowUp', code: 'ArrowUp'));
      await rig.pump();
      expect(
        rig.socket.commands.last,
        'terminal_key:{"key":"ArrowUp","code":"ArrowUp","ctrl":false,'
        '"alt":false,"shift":false,"session":"hub:1"}',
      );
      rig.socket.answerLast('OK');
      expect(await keyFuture, isTrue);

      final textFuture = rig.client.sendText("cd 'a b'", submit: true);
      await rig.pump();
      expect(
        rig.socket.commands.last,
        'terminal_text:{"text":"cd \'a b\'","submit":true,"session":"hub:1"}',
      );
      rig.socket.answerLast('ERROR: Unknown session');
      expect(await textFuture, isFalse,
          reason: 'Brain refusal surfaces as failure');
      await rig.client.dispose();
    });
  });
}
