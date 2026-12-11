/// Capturing raw input for the terminal surface.
///
/// Soft keyboards report committed text, not key events, and a
/// backspace on an empty field reports nothing at all. The face
/// therefore keeps a sentinel character in its hidden field and
/// diffs each change against it: growth is typed text, shrinkage
/// is Backspace, a newline is Enter. Everything is forwarded
/// uninterpreted — text as text, keys as key events — for the
/// Brain to encode (Architecture §26.3).
library;

import 'brain_client.dart';

/// The character the hidden input field always returns to.
const String inputSentinel = ' ';

/// One unit of captured input: either literal [text] or a [key].
class CapturedInput {
  const CapturedInput.text(this.text) : key = null;
  const CapturedInput.key(this.key) : text = null;

  final String? text;
  final TerminalKeyEvent? key;
}

/// Diff a hidden-field change against the sentinel.
List<CapturedInput> diffSentinelInput(String newValue) {
  if (newValue == inputSentinel) return const [];
  if (newValue.length < inputSentinel.length) {
    // The sentinel itself was deleted: one Backspace per missing
    // character (the field holds exactly one, so this is one).
    return const [
      CapturedInput.key(TerminalKeyEvent(key: 'Backspace', code: 'Backspace')),
    ];
  }
  if (!newValue.startsWith(inputSentinel)) {
    // Autocorrect replaced the sentinel; treat the whole value
    // as typed text rather than guessing an edit script.
    return _textWithEnters(newValue);
  }
  return _textWithEnters(newValue.substring(inputSentinel.length));
}

List<CapturedInput> _textWithEnters(String text) {
  final out = <CapturedInput>[];
  final parts = text.split('\n');
  for (var i = 0; i < parts.length; i++) {
    if (parts[i].isNotEmpty) out.add(CapturedInput.text(parts[i]));
    if (i < parts.length - 1) {
      out.add(const CapturedInput.key(
          TerminalKeyEvent(key: 'Enter', code: 'Enter')));
    }
  }
  return out;
}

/// Soft keyboards disagree on how Enter and Backspace arrive:
/// some commit them as text (a newline, a sentinel deletion —
/// seen by the field diff), some deliver them only as key
/// events, some do both. Both paths stay live; this gate lets
/// the first arrival of a key through and suppresses the
/// duplicate from the other path. (On the maintainer's Pixel,
/// Enter arrives only as a key event; dropping it there, on
/// the assumption the diff would carry it, ate every Enter.)
class KeyArrivalGate {
  KeyArrivalGate({this.window = const Duration(milliseconds: 100)});

  final Duration window;
  final Map<String, DateTime> _lastAdmitted = {};

  bool admit(String key, DateTime now) {
    final last = _lastAdmitted[key];
    if (last != null && now.difference(last) < window) return false;
    _lastAdmitted[key] = now;
    return true;
  }
}

/// Web `KeyboardEvent.key` names for the named keys the Brain's
/// encoder understands, keyed by Flutter's logical key label.
/// The event vocabulary is the capturer's own terms; the Brain
/// is the one place that vocabulary is understood.
const Map<String, String> namedKeyNames = {
  'Enter': 'Enter',
  'Tab': 'Tab',
  'Escape': 'Escape',
  'Backspace': 'Backspace',
  'Delete': 'Delete',
  'Insert': 'Insert',
  'Home': 'Home',
  'End': 'End',
  'Page Up': 'PageUp',
  'Page Down': 'PageDown',
  'Arrow Up': 'ArrowUp',
  'Arrow Down': 'ArrowDown',
  'Arrow Left': 'ArrowLeft',
  'Arrow Right': 'ArrowRight',
};
