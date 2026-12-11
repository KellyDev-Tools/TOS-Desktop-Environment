/// Painting Brain-given grid state (Architecture §26.3).
///
/// The Brain owns the emulation and publishes rows of styled
/// spans; this painter draws the cells it is given — attributes,
/// colours, cursor — and interprets nothing.
library;

import 'package:flutter/material.dart';

import 'brain_client.dart';

const double terminalFontSize = 13;
const String terminalFontFamily = 'monospace';

/// Measured cell size for the terminal font, mirroring the
/// Svelte painter (cell height = font size × 1.31, rounded up).
Size measureCell() {
  final painter = TextPainter(
    text: const TextSpan(
      text: 'MMMMMMMMMM',
      style:
          TextStyle(fontFamily: terminalFontFamily, fontSize: terminalFontSize),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  return Size(
    (painter.width / 10).clamp(1, double.infinity),
    (terminalFontSize * 1.31).ceilToDouble(),
  );
}

/// Cell width of a character: East Asian wide characters take
/// two cells in the Brain's grid, the rest take one.
int charCells(String ch) {
  final c = ch.runes.first;
  if ((c >= 0x1100 && c <= 0x115f) ||
      (c >= 0x2e80 && c <= 0xa4cf) ||
      (c >= 0xac00 && c <= 0xd7a3) ||
      (c >= 0xf900 && c <= 0xfaff) ||
      (c >= 0xfe30 && c <= 0xfe4f) ||
      (c >= 0xff00 && c <= 0xff60) ||
      (c >= 0xffe0 && c <= 0xffe6) ||
      c >= 0x20000) {
    return 2;
  }
  return 1;
}

class GridColors {
  const GridColors({
    this.fg = const Color(0xFFE0F7FA),
    this.bg = const Color(0xFF0B1622),
    this.cursor = const Color(0xFF00E5FF),
  });

  final Color fg;
  final Color bg;
  final Color cursor;

  Color resolve(String token) {
    switch (token) {
      case 'fg':
        return fg;
      case 'bg':
        return bg;
      case 'cursor':
        return cursor;
    }
    if (token.startsWith('#') && token.length == 7) {
      final value = int.tryParse(token.substring(1), radix: 16);
      if (value != null) return Color(0xFF000000 | value);
    }
    return fg;
  }
}

class GridPainter extends CustomPainter {
  GridPainter({
    required this.snapshot,
    required this.cell,
    this.colors = const GridColors(),
  });

  final GridSnapshot? snapshot;
  final Size cell;
  final GridColors colors;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = colors.bg);
    final snap = snapshot;
    if (snap == null) return;

    // Fit the Brain's grid cleanly into the drawable area: 1:1
    // measured cells when they fit, scaled down uniformly if
    // another face sized the session wider/taller than this
    // viewport.
    final scaleX = snap.cols > 0
        ? (size.width / (snap.cols * cell.width)).clamp(0.0, 1.0)
        : 1.0;
    final scaleY = snap.rows > 0
        ? (size.height / (snap.rows * cell.height)).clamp(0.0, 1.0)
        : 1.0;
    final scale = scaleX < scaleY ? scaleX : scaleY;
    final cellW = cell.width * scale;
    final cellH = cell.height * scale;
    final fontSize = (terminalFontSize * scale).clamp(8.0, terminalFontSize);

    TextStyle styleFor(GridSpan span, Color color) => TextStyle(
          fontFamily: terminalFontFamily,
          fontSize: fontSize,
          color: span.dim ? color.withValues(alpha: 0.6) : color,
          fontWeight: span.bold ? FontWeight.bold : FontWeight.normal,
          fontStyle: span.italic ? FontStyle.italic : FontStyle.normal,
        );

    void drawChar(String ch, double x, double y, TextStyle style) {
      final painter = TextPainter(
        text: TextSpan(text: ch, style: style),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(canvas, Offset(x, y + 2 * scale));
    }

    for (var row = 0; row < snap.lines.length; row++) {
      final y = row * cellH;
      var col = 0;
      for (final span in snap.lines[row]) {
        final chars = span.text.runes.map(String.fromCharCode).toList();
        final widthCells = chars.fold(0, (n, c) => n + charCells(c));
        if (span.bg != 'bg') {
          canvas.drawRect(
            Rect.fromLTWH(col * cellW, y, widthCells * cellW, cellH),
            Paint()..color = colors.resolve(span.bg),
          );
        }
        final style = styleFor(span, colors.resolve(span.fg));
        var x = col * cellW;
        for (final ch in chars) {
          if (ch != ' ') drawChar(ch, x, y, style);
          x += charCells(ch) * cellW;
        }
        if (span.underline) {
          canvas.drawRect(
            Rect.fromLTWH(col * cellW, y + cellH - 2, widthCells * cellW, 1),
            Paint()..color = colors.resolve(span.fg),
          );
        }
        if (span.strike) {
          canvas.drawRect(
            Rect.fromLTWH(col * cellW, y + cellH / 2, widthCells * cellW, 1),
            Paint()..color = colors.resolve(span.fg),
          );
        }
        col += widthCells;
      }
    }

    if (snap.cursorVisible && snap.displayOffset == 0) {
      final cx = snap.cursorCol * cellW;
      final cy = snap.cursorRow * cellH;
      canvas.drawRect(
        Rect.fromLTWH(cx, cy, cellW, cellH),
        Paint()..color = colors.cursor.withValues(alpha: 0.85),
      );
      // Redraw the cell's character in the background colour.
      if (snap.cursorRow < snap.lines.length) {
        var col = 0;
        for (final span in snap.lines[snap.cursorRow]) {
          for (final rune in span.text.runes) {
            final ch = String.fromCharCode(rune);
            if (col == snap.cursorCol && ch != ' ') {
              drawChar(ch, cx, cy, styleFor(span, colors.bg));
            }
            col += charCells(ch);
          }
        }
      }
    }
  }

  @override
  bool shouldRepaint(GridPainter old) =>
      old.snapshot != snapshot || old.cell != cell || old.colors != colors;
}
