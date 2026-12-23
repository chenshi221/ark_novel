import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'design.dart';

part 'botanical.dart';
part 'horizons.dart';
part 'nocturnes.dart';
part 'still_life.dart';

/// 图稿统一按 108 × 640 排版，顶部和卷标上方各留一块画布，不让图案穿过竖排字。
class SpineArt extends CustomPainter {
  const SpineArt(this.design, {required this.unread, required this.indicator});

  final SpineDesign design;
  final bool unread;
  final Color indicator;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 108, size.height / 640);
    final art = _Art(canvas, design);
    art.rect(0, 0, 108, 640, art.paper);
    art.rect(0, 539, 108, 101, art.base);
    canvas.save();
    canvas.clipPath(Path()
      ..addRect(const Rect.fromLTWH(0, 0, 108, 63))
      ..addRect(const Rect.fromLTWH(0, 432, 108, 120)));
    art.paint();
    canvas.restore();
    if (unread) {
      art.dot(54, 564, 6.7, art.cream);
      art.dot(54, 564, 4.8, indicator);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(SpineArt old) => old.design != design || old.unread != unread || old.indicator != indicator;
}

class _Art {
  _Art(this.canvas, this.design);
  final Canvas canvas;
  final SpineDesign design;
  final _brush = Paint();
  int get seed => design.seed;
  late final paper = design.paper;
  late final light = design.tone(.72, .82);
  late final mid = design.tone(.65, .64);
  late final rich = design.tone(.62, .45);
  late final base = design.base;
  late final ink = design.ink;
  late final pop = design.hue > 320 || design.hue < 35 ? const Color(0xffffbd77) : const Color(0xfffa8592);
  final cream = const Color(0xfffff8ed);
  final gold = const Color(0xffffcb83);

  Paint _pen(Color color, [double stroke = 0]) => _brush
    ..color = color
    ..style = stroke == 0 ? PaintingStyle.fill : PaintingStyle.stroke
    ..strokeWidth = stroke
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round;

  void rect(double x, double y, double w, double h, Color c) => canvas.drawRect(Rect.fromLTWH(x, y, w, h), _pen(c));
  void dot(double x, double y, double radius, Color c) => canvas.drawCircle(Offset(x, y), radius, _pen(c));
  void line(double x1, double y1, double x2, double y2, Color c, [double width = 1.5]) => canvas.drawLine(Offset(x1, y1), Offset(x2, y2), _pen(c, width));
  void path(Path p, Color c, [double stroke = 0]) => canvas.drawPath(p, _pen(c, stroke));

  void poly(List<double> xy, Color c, [double stroke = 0]) {
    final p = Path()..moveTo(xy[0], xy[1]);
    for (var i = 2; i < xy.length; i += 2) {
      p.lineTo(xy[i], xy[i + 1]);
    }
    path(p..close(), c, stroke);
  }

  void star(double x, double y, double r, Color c) {
    final p = Path()
      ..moveTo(x, y - r)
      ..quadraticBezierTo(x + r * .1, y - r * .12, x + r * .83, y)
      ..quadraticBezierTo(x + r * .1, y + r * .12, x, y + r)
      ..quadraticBezierTo(x - r * .1, y + r * .12, x - r * .83, y)
      ..quadraticBezierTo(x - r * .1, y - r * .12, x, y - r);
    path(p, c);
  }

  void wave(double left, double control, double right, Color c) {
    path(Path()..moveTo(0, left)..quadraticBezierTo(54, control, 108, right)..lineTo(108, 552)..lineTo(0, 552), c);
  }

  void paint() {
    switch (design.motif) {
      case SpineMotif.sakura: _sakura();
      case SpineMotif.snow: _snow();
      case SpineMotif.maple: _maple();
      case SpineMotif.sunflower: _sunflower();
      case SpineMotif.wisteria: _wisteria();
      case SpineMotif.bamboo: _bamboo();
      case SpineMotif.poppies: _poppies();
      case SpineMotif.lotus: _lotus();
      case SpineMotif.butterfly: _butterfly();
      case SpineMotif.ginkgo: _ginkgo();
      case SpineMotif.plane: _plane();
      case SpineMotif.lighthouse: _lighthouse();
      case SpineMotif.sailboat: _sailboat();
      case SpineMotif.balloon: _balloon();
      case SpineMotif.train: _train();
      case SpineMotif.windmill: _windmill();
      case SpineMotif.torii: _torii();
      case SpineMotif.bridge: _bridge();
      case SpineMotif.island: _island();
      case SpineMotif.koi: _koi();
      case SpineMotif.meteor: _meteor();
      case SpineMotif.castle: _castle();
      case SpineMotif.forest: _forest();
      case SpineMotif.magic: _magic();
      case SpineMotif.saturn: _saturn();
      case SpineMotif.city: _city();
      case SpineMotif.lanterns: _lanterns();
      case SpineMotif.fireworks: _fireworks();
      case SpineMotif.aurora: _aurora();
      case SpineMotif.observatory: _observatory();
      case SpineMotif.library: _library();
      case SpineMotif.letter: _letter();
      case SpineMotif.melody: _melody();
      case SpineMotif.cafe: _cafe();
      case SpineMotif.clock: _clock();
      case SpineMotif.umbrella: _umbrella();
    }
  }
}
