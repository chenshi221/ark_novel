import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'design.dart';

const _verticalPunct = <String, String>{
  '（': '︵',
  '）': '︶',
  '(': '︵',
  ')': '︶',
  '「': '﹁',
  '」': '﹂',
  '『': '﹃',
  '』': '﹄',
  '《': '︽',
  '》': '︾',
  '【': '︻',
  '】': '︼',
  '—': '︱',
  '―': '︱',
  '－': '︱',
  '-': '︱',
  '～': '︴',
  '~': '︴',
  '…': '⋮',
};

final _latin = RegExp(r'^[A-Za-z0-9._:+!?]+$');

/// 每列由上到下，列从右到左。英文单词横转，不拆组合字符。超长标题保留三列再省略。
List<List<String>> spineTitleColumns(String title) {
  final units = <String>[];
  final word = StringBuffer();
  void flush() {
    if (word.isNotEmpty) units.add(word.toString());
    word.clear();
  }

  for (final char in title.characters) {
    if (_latin.hasMatch(char)) {
      word.write(char);
    } else {
      flush();
      if (char.trim().isNotEmpty) units.add(_verticalPunct[char] ?? char);
    }
    if (units.length > 39) break;
  }
  flush();
  if (units.length > 39) {
    units.length = 39;
    units.last = '⋮';
  }
  final n = units.length;
  if (n <= 11) return [units];
  if (n <= 26) {
    // 在「的」「与」等自然断点让出左列，较短的部分可以用更大的字。
    var split = (n + 1) ~/ 2;
    for (var end = split; end <= math.min(13, split + 2); end++) {
      if ('的与與和后後在是了'.contains(units[end - 1])) {
        split = end;
        break;
      }
    }
    return [units.take(split).toList(), units.sublist(split)];
  }
  final split = (n + 2) ~/ 3;
  return [units.sublist(0, split), units.sublist(split, split * 2), units.sublist(split * 2)];
}

/// 文字在书脊自己的坐标内排版。按实际使用的字形测量英文，避免过长的词挤到作者区。
class SpineLettering extends CustomPainter {
  const SpineLettering(this.title, this.design, this.style, this.scaler);

  final String title;
  final SpineDesign design;
  final TextStyle style;
  final TextScaler scaler;

  @override
  void paint(Canvas canvas, Size size) {
    final columns = spineTitleColumns(title);
    final lanes = columns.length;
    final pitch = size.width / (lanes == 1 ? 1 : lanes == 2 ? 2.75 : 3.5);
    final ink = design.ink, accent = design.accent;
    final unit = math.min(size.width / 108, size.height / 320);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (var column = 0; column < lanes; column++) {
      final line = columns[column];
      if (line.isEmpty) continue;
      final x = size.width / 2 + ((lanes - 1) / 2 - column) * pitch;
      // 预留英数字串的真实长度。整列过高只等比收小这一列。
      final maxFont = switch (lanes) { 1 => 41.0, 2 => column == 0 ? 29.0 : 34.0, _ => 24.0 };
      final natural = math.min(unit * maxFont, size.height / (line.length * 1.1));
      final font = math.min(scaler.scale(natural), math.min(pitch * .93, 48 * unit));
      final gap = line.length == 1 ? 0.0 : ((size.height - line.length * font) / (line.length - 1)).clamp(font * .075, font * .3);
      final glyphs = <({TextPainter painter, bool rotate, double height})>[];
      var height = 0.0;
      for (final word in line) {
        final rotate = _latin.hasMatch(word);
        final color = (lanes == 1 || column == lanes - 1) && glyphs.length < 2 ? accent : ink;
        final glyph = TextPainter(
          text: TextSpan(text: word, style: style.copyWith(color: color, fontSize: rotate ? font * .91 : font, height: 1)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: rotate ? '…' : null,
        )..layout(maxWidth: rotate ? size.height * .78 : double.infinity);
        final advance = math.max(font, rotate ? glyph.width : glyph.height);
        glyphs.add((painter: glyph, rotate: rotate, height: advance));
        height += advance + gap;
      }
      height -= gap;
      canvas.save();
      canvas.translate(x, size.height / 2);
      canvas.scale(math.min(1.0, size.height / height));
      var y = -height / 2;
      for (final g in glyphs) {
        canvas.save();
        canvas.translate(0, y + g.height / 2);
        if (g.rotate) canvas.rotate(math.pi / 2);
        g.painter.paint(canvas, Offset(-g.painter.width / 2, -g.painter.height / 2));
        g.painter.dispose();
        canvas.restore();
        y += g.height + gap;
      }
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(SpineLettering old) => old.title != title || old.design != design || old.style != style || old.scaler != scaler;
}
