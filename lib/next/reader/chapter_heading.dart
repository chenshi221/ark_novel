import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../settings.dart';

const titlePresets = [
  ('默认', '沿用当前主题的章首装饰'),
  ('静页余白', '小序号与章名居中，下方留一道细线'),
  ('墨痕双界', '上下两条墨线夹住标题'),
  ('左锋题签', '左侧竖线衬出章号和章名'),
  ('中央章徽', '圆角章徽置于章名上方'),
  ('巨幅序标', '用大号细字突出章号'),
  ('远山淡线', '淡线从章号两侧向外隐去'),
  ('章名题首', '章名在上，章号在下方落款'),
  ('四角取景', '四个折角框住章号与章名'),
];

final _prefix = RegExp(
  r'^\s*(第[0-9０-９零〇一二三四五六七八九十百千万萬亿億两兩壹贰貳弐叁參肆伍陆陸柒捌玖拾佰仟廿卅]+[章话話卷]|序章|终章|終章|prologue)\s+([\s\S]+?)\s*$',
  caseSensitive: false,
);

(String, String) splitChapterTitle(String title) {
  final match = _prefix.firstMatch(title);
  if (match == null || match[2]!.trim().isEmpty) return ('', title);
  return (match[1]!, match[2]!.trim());
}

TextStyle headingStyle(TextStyle body) => body.copyWith(fontSize: (body.fontSize ?? 18) * 1.35, fontWeight: FontWeight.w700, height: 1.4);

/// 文本的可用宽度、内边距和段间距只定义一次，测量和展示共用。
class _Heading {
  _Heading(String title, this.body, this.width, this.options)
      : parts = options.style == 0 ? ('', title) : splitChapterTitle(title);

  final TextStyle body;
  final double width;
  final TitleOptions options;
  final (String, String) parts;
  int get id => options.style;
  double get em => body.fontSize ?? 18;
  bool get centered => options.align == 2 || (options.align == 0 && const {1, 2, 4, 6, 8}.contains(id));
  bool get numbered => parts.$1.isNotEmpty;
  String get number => id == 7 ? '— ${parts.$1}' : parts.$1;
  double get top => em * (body.height ?? 1) * options.top;
  double get bottom => em * options.bottom;
  double get gap => numbered ? em * 0.24 : 0;
  EdgeInsets get inset => switch (id) {
    1 => EdgeInsets.only(bottom: em * .55),
    2 || 8 => EdgeInsets.symmetric(horizontal: em * .65, vertical: em * .55),
    3 => EdgeInsets.only(left: em * .75),
    _ => EdgeInsets.zero,
  };
  double get innerWidth => math.max(0, width - inset.horizontal);
  double get wing => math.min(em * 2, innerWidth * .18);
  double get badgeX => math.min(em * .55, innerWidth * .12);
  double get badgeY => em * .12;
  double get numberWidth => innerWidth - (id == 6 ? wing * 2 : id == 4 ? badgeX * 2 : 0);
  TextStyle get nameStyle => headingStyle(body).copyWith(letterSpacing: id == 6 ? (body.letterSpacing ?? 0) + em * .14 : body.letterSpacing);
  TextStyle get numberStyle => body.copyWith(fontSize: em * (id == 5 ? 1.95 : .8), height: 1.25, fontWeight: id == 5 ? FontWeight.w300 : FontWeight.w600);

  double _measure(String text, TextStyle style, double maxWidth) {
    if (!maxWidth.isFinite || maxWidth <= 0) return 0;
    final painter = TextPainter(text: TextSpan(text: text, style: style), textDirection: TextDirection.ltr)..layout(maxWidth: maxWidth);
    final result = painter.height;
    painter.dispose();
    return result;
  }

  double get height => innerWidth <= 0 ? 0 : top + inset.vertical + _measure(parts.$2, nameStyle, innerWidth) + gap + bottom +
      (numbered ? _measure(number, numberStyle, numberWidth) + (id == 4 ? badgeY * 2 : 0) : 0);
}

double headingHeight(String title, TextStyle body, double width, {TitleOptions options = defaultTitleOptions}) =>
    !width.isFinite || width <= 0 || title.trim().isEmpty ? 0 : _Heading(title, body, width, options).height;

Widget chapterHeading(String title, TextStyle body, double width, {double? height, (Color, Widget Function(double))? accent, TitleOptions options = defaultTitleOptions}) {
  if (!width.isFinite || width <= 0 || (height != null && (!height.isFinite || height <= 0)) || title.trim().isEmpty) return const SizedBox.shrink();
  final h = _Heading(title, body, width, options);
  if (h.innerWidth <= 0) return const SizedBox.shrink();
  final ink = accent?.$1 ?? body.color ?? Colors.black;
  final align = h.centered ? Alignment.center : Alignment.centerLeft;
  Widget label(String text, TextStyle style) => RichText(
    text: TextSpan(text: text, style: style), textDirection: TextDirection.ltr, textAlign: h.centered ? TextAlign.center : TextAlign.left,
  );
  Widget number() {
    if (h.id == 4) {
      return DecoratedBox(
        decoration: BoxDecoration(color: ink, borderRadius: BorderRadius.circular(h.em)),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: h.badgeX, vertical: h.badgeY),
          child: Builder(builder: (context) => label(h.number, h.numberStyle.copyWith(color: Theme.of(context).colorScheme.surface))),
        ),
      );
    }
    final text = label(h.number, h.numberStyle.copyWith(color: ink));
    if (h.id != 6) return text;
    Widget wing(bool left) => SizedBox(width: h.wing, height: 1, child: DecoratedBox(decoration: BoxDecoration(
      gradient: LinearGradient(colors: left ? [ink.withAlpha(0), ink] : [ink, ink.withAlpha(0)]),
    )));
    return Row(mainAxisSize: MainAxisSize.min, children: [wing(true), Flexible(child: text), wing(false)]);
  }

  final name = h.id == 0
      ? Text(title, style: h.nameStyle.copyWith(color: accent?.$1), textAlign: h.centered ? TextAlign.center : TextAlign.left, textScaler: TextScaler.noScaling)
      : label(h.parts.$2, h.nameStyle);
  Widget fit(Widget content, double reserved) => SizedBox(
    width: width, height: reserved, child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment(align.x, -1), child: content),
  );
  if (options == defaultTitleOptions) {
    return fit(SizedBox(
      width: width,
      child: Align(alignment: Alignment.topLeft, child: accent == null ? name : Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [name, SizedBox(height: h.em * .35), accent.$2(math.min(width * .45, 160))],
      )),
    ), height ?? h.height);
  }
  Widget? themeRule;
  if (h.id == 0 && accent != null && h.bottom > 0) {
    final rule = Padding(
      padding: EdgeInsets.only(top: math.min(h.em * .35, h.bottom)),
      child: OverflowBox(
        alignment: Alignment(align.x, -1), minWidth: 0, minHeight: 0, maxHeight: double.infinity,
        child: accent.$2(math.min(width * .45, 160)),
      ),
    );
    themeRule = options.bottom == defaultTitleOptions.bottom ? rule : ClipRect(child: rule);
  }
  final content = SizedBox(width: width, child: Padding(
    padding: EdgeInsets.only(top: h.top),
    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      CustomPaint(
        painter: _HeadingLines(h.id, ink),
        child: Padding(padding: h.inset, child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: h.centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
          children: [
            if (h.numbered && h.id != 7) ...[number(), SizedBox(height: h.gap)],
            name,
            if (h.numbered && h.id == 7) ...[SizedBox(height: h.gap), number()],
          ],
        )),
      ),
      SizedBox(height: h.bottom, child: themeRule),
    ]),
  ));
  return height == null ? content : fit(content, height);
}

class _HeadingLines extends CustomPainter {
  const _HeadingLines(this.id, this.color);
  final int id;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()..color = color;
    final w = size.width, h = size.height;
    if (id == 1 || id == 2) canvas.drawLine(Offset(0, h - .5), Offset(w, h - .5), p..strokeWidth = 1);
    if (id == 2) canvas.drawLine(const Offset(0, .5), Offset(w, .5), p);
    if (id == 3) canvas.drawLine(const Offset(1.5, 0), Offset(1.5, h), p..strokeWidth = 3);
    if (id == 8) {
      final length = math.min(12.0, math.min(w, h) / 3);
      for (final x in [-1, 1]) {
        for (final y in [-1, 1]) {
          final corner = Offset(x == 1 ? .5 : w - .5, y == 1 ? .5 : h - .5);
          canvas.drawLine(corner, corner + Offset(x * length, 0), p..strokeWidth = 1);
          canvas.drawLine(corner, corner + Offset(0, y * length), p);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_HeadingLines old) => old.id != id || old.color != color;
}
