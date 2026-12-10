part of '../reader_body.dart';

class _FramePainter extends CustomPainter {
  const _FramePainter(this.style, this.color, this.pad, this.safe);

  final int style;
  final Color color;
  final EdgeInsets pad, safe;

  @override
  void paint(Canvas canvas, Size size) {
    // 上下线放在页眉页脚与正文之间。把所有笔画裁在安全区与正文之外，
    // 即使窗口边距容不下两条线，也不会把竖线挤进文字。
    final body = pad.deflateRect(Offset.zero & size);
    final clip = safe.deflateRect(Offset.zero & size);
    if (clip.isEmpty || body.isEmpty) return;
    final sideInset = math.min(10.0, math.min(pad.left, pad.right) / 2);
    final rect = Rect.fromLTRB(sideInset, body.top - 7, size.width - sideInset, body.bottom + 7);
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = style == 3 ? 2 : 1;
    canvas.save();
    canvas.clipRect(clip);
    canvas.clipPath(Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(clip.expandToInclude(body))
      ..addRect(body));
    canvas.drawRect(rect, pen);
    if (style >= 2) canvas.drawRect(rect.deflate(math.min(3.0, sideInset / 2)), pen..strokeWidth = 0.8);
    canvas.restore();
  }

  @override
  bool hitTest(Offset position) => false;

  @override
  bool shouldRepaint(_FramePainter old) => old.style != style || old.color != color || old.pad != pad || old.safe != safe;
}

/// 保留原来的 Text、选择区域和命中检测，仅在同一段文字下方绘制信纸线。
class _RuledText extends SingleChildRenderObjectWidget {
  const _RuledText({required this.style, required this.color, required super.child});

  final int style;
  final Color color;

  @override
  _RenderRuledText createRenderObject(BuildContext context) => _RenderRuledText(style, color);

  @override
  void updateRenderObject(BuildContext context, _RenderRuledText renderObject) => renderObject.update(style, color);
}

class _RenderRuledText extends RenderProxyBox {
  _RenderRuledText(this.style, this.color);
  int style;
  Color color;
  Path? _lines;
  InlineSpan? _measuredSpan;

  void update(int nextStyle, Color nextColor) {
    if (style == nextStyle && color == nextColor) return;
    if (style != nextStyle) _lines = null;
    style = nextStyle;
    color = nextColor;
    markNeedsPaint();
  }

  @override
  void performLayout() {
    super.performLayout();
    _lines = null;
  }

  RenderParagraph? _paragraph(RenderObject node) {
    if (node is RenderParagraph) return node;
    RenderParagraph? result;
    node.visitChildren((child) => result ??= _paragraph(child));
    return result;
  }

  Path _measure(RenderParagraph paragraph) {
    final path = Path();
    final length = paragraph.text.toPlainText(includeSemanticsLabels: false).length;
    final boxes = paragraph.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: length), boxHeightStyle: BoxHeightStyle.strut);
    // 混排文字同一行可能返回多个框，共用同一条线。段间距已由外层 Padding 处理。
    final width = constraints.maxWidth;
    for (final bottom in boxes.map((b) => b.bottom).toSet()) {
      final y = bottom - 0.5;
      if (y < 0 || y > size.height) continue;
      if (style == 1) {
        path.moveTo(0, y);
        path.lineTo(width, y);
      } else {
        final dash = style == 2 ? 5.0 : 0.2;
        for (double x = 0; x < width; x += dash + 3) {
          path.moveTo(x, y);
          path.lineTo(math.min(width, x + dash), y);
        }
      }
    }
    return path;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (style != 0 && constraints.hasBoundedWidth && child != null) {
      final paragraph = _paragraph(child!);
      if (paragraph != null) {
        if (_lines == null || !identical(_measuredSpan, paragraph.text)) {
          _measuredSpan = paragraph.text;
          _lines = _measure(paragraph);
        }
        final pen = Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8
          ..strokeCap = style == 3 ? StrokeCap.round : StrokeCap.butt;
        final canvas = context.canvas;
        canvas.save();
        canvas.translate(offset.dx, offset.dy);
        canvas.drawPath(_lines!, pen);
        canvas.restore();
      }
    }
    super.paint(context, offset);
  }
}
