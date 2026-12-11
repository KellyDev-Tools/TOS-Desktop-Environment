import 'dart:async';
import 'dart:convert';

import 'package:face_android_flutter/main.dart';
import 'package:face_android_flutter/src/brain_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  void answerLast(String payload) {
    final cmd = sent.lastWhere((m) => m.startsWith('cmd:'));
    _controller.add('res:${cmd.split(':')[1]}:$payload');
  }

  List<String> get commands => [
        for (final m in sent)
          if (m.startsWith('cmd:')) m.substring(m.indexOf(':', 4) + 1),
      ];
}

String get stateJson => jsonEncode({
      'version': 1,
      'active_sector_index': 0,
      'sectors': [
        {
          'name': 'Main',
          'active_hub_index': 0,
          'hubs': [
            {
              'current_directory': '/home/tim',
              'shell_listing': {
                'path': '/home/tim',
                'entries': [
                  {'name': 'src', 'is_dir': true, 'size': 0},
                  {'name': 'README.md', 'is_dir': false, 'size': 1},
                ],
              },
              'chip_filter': null,
              'chips_show_hidden': false,
            }
          ],
        }
      ],
    });

String get snapshotFrame => 'display_snapshot:hub:1:${jsonEncode({
          'cols': 40,
          'rows': 2,
          'seq': 1,
          'display_offset': 0,
          'cursor_col': 0,
          'cursor_row': 0,
          'cursor_visible': true,
          'lines': [
            [
              {'text': 'hello', 'fg': 'fg', 'bg': 'bg'}
            ],
            [
              {'text': '', 'fg': 'fg', 'bg': 'bg'}
            ],
          ],
        })}';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('no saved host: connect form and DISCONNECTED badge',
      (tester) async {
    final client = BrainClient(connector: (_) async => FakeSocket());
    await tester.pumpWidget(TOSFaceApp(client: client, initialHost: ''));
    await tester.pump();
    expect(find.byKey(const Key('brain-host-field')), findsOneWidget);
    expect(find.byKey(const Key('brain-token-field')), findsOneWidget);
    expect(find.byKey(const Key('brain-connect-button')), findsOneWidget);
    expect(find.text('DISCONNECTED'), findsWidgets);
    await client.dispose();
  });

  testWidgets('auth refusal: banner shows and setup reopens for the fix',
      (tester) async {
    final socket = FakeSocket();
    final client = BrainClient(connector: (_) async => socket);
    await tester.pumpWidget(TOSFaceApp(
        client: client, initialHost: 'brain.tailnet', initialToken: 'wrong'));
    await tester.pump();
    await tester.pump();
    expect(socket.commands, ['auth:wrong']);
    socket.answerLast('ERROR: authentication failed — token rejected');
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('loud-refusal-banner')), findsOneWidget);
    expect(find.textContaining('rejected the auth token'), findsOneWidget);
    expect(find.byKey(const Key('brain-token-field')), findsOneWidget);
    await client.dispose();
  });

  testWidgets('connected: REMOTE badge, chips render, dir chip types cd',
      (tester) async {
    final socket = FakeSocket();
    final client = BrainClient(connector: (_) async => socket);
    await tester
        .pumpWidget(TOSFaceApp(client: client, initialHost: 'brain.tailnet'));
    await tester.pump();
    await tester.pump();
    socket.answerLast(stateJson);
    await tester.pump();
    await tester.pump();
    socket.answerLast(snapshotFrame);
    await tester.pump();
    await tester.pump();

    expect(find.text('REMOTE'), findsOneWidget);
    expect(find.byKey(const Key('terminal-pane')), findsOneWidget);
    expect(find.text('📁 src'), findsOneWidget);
    expect(find.text('📄 README.md'), findsOneWidget);
    expect(find.byKey(const Key('accel-controls-row')), findsOneWidget);
    expect(find.byKey(const Key('accel-toggle-hidden')), findsOneWidget);

    await tester.tap(find.text('📁 src'));
    await tester.pump();
    expect(socket.commands.last,
        'terminal_text:{"text":"cd \'src\'","submit":true,"session":"hub:1"}');
    socket.answerLast('OK');
    await tester.pump();
    expect(find.byKey(const Key('loud-refusal-banner')), findsNothing);
    await client.dispose();
  });
}
// ignore: avoid_print
