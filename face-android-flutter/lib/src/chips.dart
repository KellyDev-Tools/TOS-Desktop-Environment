/// Accelerator-chip logic (Architecture §7.7): pure functions
/// over the Brain-held listing, mirroring the Svelte strip.
///
/// Chips are a touch-friendly overlay accelerator — access plus
/// reduced typing. They derive from context the Brain already
/// holds (the hub's directory listing); terminal output is never
/// read to produce them. Tapping a chip types into the terminal:
/// a directory chip runs `cd`, a file chip inserts the name, a
/// breadcrumb chip cds to that ancestor.
library;

import 'brain_client.dart';

/// The entries actually shown: dotfiles out unless the panel's
/// switch says otherwise; while a fragment is being typed
/// (the Brain-published chip filter), matches only — prefix
/// matches first, then substring matches. The listing arrives
/// dirs-first and filtering preserves that order inside each
/// class.
List<ChipEntry> visibleChipEntries(
  List<ChipEntry> entries, {
  required bool showHidden,
  String? filter,
}) {
  var visible = entries;
  if (!showHidden) {
    visible = visible.where((e) => !e.name.startsWith('.')).toList();
  }
  final frag = filter?.toLowerCase() ?? '';
  if (frag.isNotEmpty) {
    final prefix =
        visible.where((e) => e.name.toLowerCase().startsWith(frag)).toList();
    final within = visible
        .where((e) =>
            !e.name.toLowerCase().startsWith(frag) &&
            e.name.toLowerCase().contains(frag))
        .toList();
    visible = [...prefix, ...within];
  }
  return visible;
}

/// Breadcrumb segments for the current directory: `/`, then each
/// ancestor with its full path.
List<({String label, String path})> breadcrumbs(String cwd) {
  if (cwd.isEmpty) return const [];
  final out = <({String label, String path})>[(label: '/', path: '/')];
  var acc = '';
  for (final part in cwd.split('/').where((p) => p.isNotEmpty)) {
    acc += '/$part';
    out.add((label: part, path: acc));
  }
  return out;
}

/// Single-quote a string for safe typing into a POSIX shell.
String shellQuote(String text) => "'${text.replaceAll("'", "'\\''")}'";

/// What tapping a chip types. Directory and breadcrumb chips
/// submit a `cd`; a file chip inserts the quoted name plus a
/// trailing space, unsubmitted, so the user keeps typing.
({String text, bool submit}) chipTapText(ChipEntry entry) {
  if (entry.isDir) {
    return (text: 'cd ${shellQuote(entry.name)}', submit: true);
  }
  return (text: '${shellQuote(entry.name)} ', submit: false);
}

({String text, bool submit}) crumbTapText(String path) =>
    (text: 'cd ${shellQuote(path)}', submit: true);

/// The controls row's touch keys. They send raw key events; the
/// Brain encodes them against the terminal's mode (an arrow key
/// does not have a fixed byte sequence — it depends on
/// cursor-key mode).
const List<({String id, String label, TerminalKeyEvent ev})> touchKeys = [
  (id: 'tab', label: 'Tab', ev: TerminalKeyEvent(key: 'Tab', code: 'Tab')),
  (
    id: 'esc',
    label: 'Esc',
    ev: TerminalKeyEvent(key: 'Escape', code: 'Escape')
  ),
  (id: 'up', label: '↑', ev: TerminalKeyEvent(key: 'ArrowUp', code: 'ArrowUp')),
  (
    id: 'down',
    label: '↓',
    ev: TerminalKeyEvent(key: 'ArrowDown', code: 'ArrowDown')
  ),
  (
    id: 'ctrlc',
    label: '^C',
    ev: TerminalKeyEvent(key: 'c', code: 'KeyC', ctrl: true)
  ),
  (id: 'enter', label: '↵', ev: TerminalKeyEvent(key: 'Enter', code: 'Enter')),
];
