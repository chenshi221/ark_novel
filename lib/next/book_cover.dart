import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 两面同时可见时，装订边留直且不描线，圆角和边框只沿书的外轮廓走。
enum BookJoin {
  none,
  left,
  right;

  BorderRadius corners(double radius) => BorderRadius.horizontal(
    left: this == left ? Radius.zero : Radius.circular(radius),
    right: this == right ? Radius.zero : Radius.circular(radius),
  );

  Border outline(Color color, double width) {
    final side = BorderSide(color: color, width: width);
    return Border(top: side, bottom: side, left: this == left ? BorderSide.none : side, right: this == right ? BorderSide.none : side);
  }
}

/// 只给展示中的书装帧。裁剪、缓存和原图查看仍使用原始图片。
class BookCoverFrame extends StatelessWidget {
  const BookCoverFrame({super.key, required this.child, this.shadowOpacity, this.join = BookJoin.none});

  static const corner = 3.0;
  static const radius = BorderRadius.all(Radius.circular(corner));
  static const binding = _Binding(BookJoin.none);

  final Widget child;
  final BookJoin join;

  /// 抽书、切书时单独淡入阴影，静态书身和阴影分别缓存。普通列表不增加图层。
  final double? shadowOpacity;

  @override
  Widget build(BuildContext context) {
    final corners = join.corners(corner);
    final shadow = _Shadow(Theme.of(context).brightness == Brightness.dark, corners);
    final face = ClipRRect(
      borderRadius: corners,
      child: CustomPaint(foregroundPainter: join == BookJoin.none ? binding : _Binding(join), child: child),
    );
    final opacity = shadowOpacity;
    if (opacity == null) return CustomPaint(painter: shadow, child: face);
    return Stack(
      fit: StackFit.expand,
      children: [
        Opacity(opacity: opacity, child: RepaintBoundary(child: CustomPaint(painter: shadow))),
        RepaintBoundary(child: face),
      ],
    );
  }
}

/// 以实际显示宽度控制压槽与纸页边，缩略图解码的网格封面也能保留大图细节。
class _Binding extends CustomPainter {
  const _Binding(this.join);

  final BookJoin join;

  static const _fold = LinearGradient(
    colors: [Color(0x53000000), Color(0x24FFFFFF), Colors.transparent, Color(0x2A000000), Color(0x29FFFFFF), Colors.transparent],
    stops: [0, 0.19, 0.42, 0.55, 0.65, 1],
  );
  static const _paper = LinearGradient(
    colors: [Color(0x60000000), Color(0xFFFBF7EE), Color(0xFFD8D1C3), Color(0xFFF4EFE5), Color(0x75000000)],
    stops: [0, 0.22, 0.5, 0.74, 1],
  );

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final w = size.width;
    final h = size.height;
    final fold = Rect.fromLTWH(0, 0, math.min(13, w * .09), h);
    final paint = Paint()..shader = _fold.createShader(fold);
    canvas.drawRect(fold, paint);
    if (w < 72) {
      // 小图上细密的纸页线会混成灰边，留一条暖白切口。
      paint
        ..shader = null
        ..color = const Color(0xBCFFF8E9);
      canvas.drawRect(Rect.fromLTWH(w * .972, 0, w * .028, h), paint);
    } else {
      final inset = math.min(1.0, h * .01);
      final paper = Rect.fromLTRB(w - math.min(3.5, w * .024), inset, w, h - inset);
      canvas.drawRect(paper, paint..shader = _paper.createShader(paper));
    }
    join.outline(const Color(0x29000000), .5).paint(canvas, Offset.zero & size, borderRadius: join.corners(BookCoverFrame.corner));
  }

  @override
  bool shouldRepaint(_Binding oldDelegate) => join != oldDelegate.join;
}

class _Shadow extends CustomPainter {
  const _Shadow(this.dark, this.corners);

  final bool dark;
  final BorderRadius corners;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = corners.toRRect(Offset.zero & size);
    final scale = math.min(1.0, size.width / 210);
    void layer(double alpha, double blur, double spread, double dy) {
      final paint = BoxShadow(color: Colors.black.withValues(alpha: alpha), blurRadius: blur * scale).toPaint();
      canvas.drawRRect(rect.deflate(spread * scale).shift(Offset(0, dy * scale)), paint);
    }

    if (size.width >= 72) layer(dark ? .26 : .13, 6, 1, 3);
    layer(dark ? .36 : .18, 20, 4, 10);
  }

  @override
  bool shouldRepaint(_Shadow oldDelegate) => dark != oldDelegate.dark || corners != oldDelegate.corners;
}
