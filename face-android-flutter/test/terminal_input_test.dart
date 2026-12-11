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

  group('KeyArrivalGate', () {
    test('first arrival admitted, duplicate inside window suppressed', () {
      final gate = KeyArrivalGate();
      final t0 = DateTime(2026, 12, 10, 19, 49);
      expect(gate.admit('Enter', t0), isTrue);
      expect(
          gate.admit('Enter', t0.add(const Duration(milliseconds: 30))),
          isFalse);
      expect(
          gate.admit('Enter', t0.add(const Duration(milliseconds: 150))),
          isTrue);
    });

    test('keys are gated independently', () {
      final gate = KeyArrivalGate();
      final t0 = DateTime(2026, 12, 10, 19, 49);
      expect(gate.admit('Enter', t0), isTrue);
      expect(gate.admit('Backspace', t0), isTrue);
    });
  });
}
