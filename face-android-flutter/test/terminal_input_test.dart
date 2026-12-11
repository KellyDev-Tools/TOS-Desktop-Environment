import 'package:face_android_flutter/src/terminal_input.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('diffSentinelInput', () {
    test('unchanged sentinel captures nothing', () {
      expect(diffSentinelInput(inputSentinel), isEmpty);
    });

    test('growth is typed text', () {
      final captured = diffSentinelInput('${inputSentinel}ls -la');
      expect(captured.single.text, 'ls -la');
      expect(captured.single.key, isNull);
    });

    test('deleting the sentinel is Backspace', () {
      final captured = diffSentinelInput('');
      expect(captured.single.key?.key, 'Backspace');
    });

    test('newline splits into text and Enter', () {
      final captured = diffSentinelInput('${inputSentinel}ls\npwd\n');
      expect(captured.map((c) => c.text ?? c.key!.key),
          ['ls', 'Enter', 'pwd', 'Enter']);
    });

    test('replaced sentinel is typed as-is', () {
      final captured = diffSentinelInput('hello');
      expect(captured.single.text, 'hello');
    });
  });
}
