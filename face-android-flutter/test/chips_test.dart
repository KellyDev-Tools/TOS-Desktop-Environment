import 'package:face_android_flutter/src/brain_client.dart';
import 'package:face_android_flutter/src/chips.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const entries = [
    ChipEntry(name: 'src', isDir: true),
    ChipEntry(name: 'scripts', isDir: true),
    ChipEntry(name: '.git', isDir: true),
    ChipEntry(name: 'README.md', isDir: false),
    ChipEntry(name: 'notes.txt', isDir: false),
  ];

  group('visibleChipEntries', () {
    test('dotfiles hidden by default', () {
      final visible =
          visibleChipEntries(entries, showHidden: false, filter: null);
      expect(visible.map((e) => e.name),
          ['src', 'scripts', 'README.md', 'notes.txt']);
    });

    test('dotfiles shown when the panel switch is on', () {
      final visible =
          visibleChipEntries(entries, showHidden: true, filter: null);
      expect(visible.map((e) => e.name), contains('.git'));
    });

    test('filter: prefix matches first, then substring, case-insensitive',
        () {
      final visible =
          visibleChipEntries(entries, showHidden: false, filter: 'S');
      // Prefix: src, scripts. Substring: notes.txt (…s). README.md: no s.
      expect(visible.map((e) => e.name), ['src', 'scripts', 'notes.txt']);
    });

    test('filter with no matches yields empty', () {
      expect(visibleChipEntries(entries, showHidden: true, filter: 'zzz'),
          isEmpty);
    });
  });

  group('breadcrumbs', () {
    test('ancestors with full paths', () {
      expect(breadcrumbs('/home/tim/tos'), [
        (label: '/', path: '/'),
        (label: 'home', path: '/home'),
        (label: 'tim', path: '/home/tim'),
        (label: 'tos', path: '/home/tim/tos'),
      ]);
    });

    test('root and empty', () {
      expect(breadcrumbs('/'), [(label: '/', path: '/')]);
      expect(breadcrumbs(''), isEmpty);
    });
  });

  group('tap text', () {
    test('directory chip cds and submits', () {
      final tap = chipTapText(const ChipEntry(name: 'my dir', isDir: true));
      expect(tap.text, "cd 'my dir'");
      expect(tap.submit, isTrue);
    });

    test('file chip inserts quoted name unsubmitted', () {
      final tap = chipTapText(const ChipEntry(name: "it's.txt", isDir: false));
      expect(tap.text, r"'it'\''s.txt' ");
      expect(tap.submit, isFalse);
    });

    test('breadcrumb cds to the ancestor', () {
      expect(crumbTapText('/home/tim').text, "cd '/home/tim'");
    });
  });
}
