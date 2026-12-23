part of 'art.dart';

/// 海边与旅途。上下两幅图共用纸色，书名区正好是中间的天空。
extension _Horizons on _Art {
  void _cloudBank(double x, double y, double scale, Color color) {
    canvas.save();
    canvas.translate(x, y);
    canvas.scale(scale);
    path(Path()
      ..moveTo(-50, 0)
      ..quadraticBezierTo(-45, -13, -31, -11)
      ..cubicTo(-31, -25, -14, -29, -8, -21)
      ..cubicTo(0, -44, 30, -36, 27, -15)
      ..quadraticBezierTo(45, -17, 51, 0)
      ..close(), color);
    canvas.restore();
  }

  void _gull(double x, double y, double r, Color color) {
    path(Path()
      ..moveTo(x - r, y - r * .28)
      ..quadraticBezierTo(x - r * .4, y - r * .35, x, y)
      ..quadraticBezierTo(x + r * .15, y - r * .63, x + r, y - r * .78), color, 1.9);
  }

  void _reflections(double y, Color color) {
    poly([8, y, 65, y + 1, 22, y + 3], color);
    poly([53, y + 8, 100, y + 7, 72, y + 10], color);
    line(27, y + 14, 43, y + 14, color);
  }

  void _plane() {
    path(Path()..lineTo(108, 0)..lineTo(108, 14)..quadraticBezierTo(78, 32, 56, 20)..quadraticBezierTo(22, 7, 0, 47), mid);
    _cloudBank(19, 48, .92, cream);
    _cloudBank(95, 35, .75, cream);

    wave(516, 487, 452, mid);
    _cloudBank(11, 489, 1.12, cream);
    _cloudBank(94, 517, 1.03, cream);
    wave(525, 562, 505, rich);
    wave(548, 521, 536, base);
    // 轨迹在纸面翻个圈，落到机尾。
    final route = Path()..moveTo(-5, 502)..cubicTo(73, 468, 62, 549, 21, 532)..quadraticBezierTo(2, 522, 41, 498);
    final contour = route.computeMetrics().first;
    final trail = Path();
    for (double d = 0; d < contour.length; d += 9) {
      trail.addPath(contour.extractPath(d, d + 4), Offset.zero);
    }
    path(trail, base, 1.8);
    const plane = <double>[17, 466, 89, 435, 57, 492, 44, 498, 49, 475];
    poly(plane, cream);
    poly([49, 475, 89, 435, 41, 483, 44, 498], mid);
    poly([41, 483, 57, 492, 44, 498], ink);
    poly(plane, base, 2.1);
    line(49, 475, 89, 435, base);
    line(41, 483, 89, 435, base);
    line(32, 465, 55, 455, pop, 3.2);
    star(75, 518, 6, cream);
  }

  void _lighthouse() {
    _gull(20, 46, 15, rich);
    _gull(62, 23, 12, rich);
    _gull(86, 50, 10, rich);
    star(33, 15, 5, gold);
    dot(30, 476, 26, gold);
    wave(494, 468, 484, mid);
    wave(485, 485, 511, rich);
    poly([57, 515, 64, 455, 80, 455, 87, 515], cream);
    poly([63, 467, 81, 467, 83, 479, 61, 479], pop);
    poly([60, 491, 84, 491, 86, 503, 58, 503], pop);
    rect(65, 442, 14, 13, base);
    rect(69, 446, 6, 7, gold);
    poly([59, 443, 72, 433, 85, 443], ink);
    line(60, 455, 84, 455, ink, 2.6);
    poly([0, 511, 43, 520, 61, 504, 108, 491, 108, 548, 0, 548], base);
    _reflections(526, mid);
  }

  void _sailboat() {
    dot(84, 5, 25, gold);
    _cloudBank(98, 34, .8, cream);
    _gull(21, 28, 12, base);
    _gull(49, 52, 9, rich);
    wave(496, 524, 473, light);
    wave(510, 493, 504, mid);
    line(57, 438, 57, 510, ink, 2.6);
    poly([58, 437, 77, 441, 58, 446], pop);
    path(Path()..moveTo(53, 445)..lineTo(53, 497)..lineTo(10, 497)..quadraticBezierTo(30, 460, 53, 445), rich);
    poly([53, 456, 53, 467, 22, 478, 30, 467], cream);
    poly([61, 452, 92, 499, 61, 497], pop);
    poly([11, 504, 98, 501, 83, 518, 28, 521], base);
    line(29, 510, 77, 508, cream, 2);
    wave(507, 534, 512, rich);
    wave(533, 515, 541, base);
    _reflections(531, light);
  }

  void _balloon() {
    _cloudBank(35, 43, 1.2, light);
    _cloudBank(82, 55, 1.05, cream);
    star(92, 15, 6, gold);
    wave(512, 500, 467, light);
    wave(496, 567, 490, mid);
    _cloudBank(98, 477, .73, cream);
    line(39, 490, 44, 502, ink);
    line(61, 490, 56, 502, ink);
    rect(43, 501, 14, 10, base);
    final silk = Path()
      ..moveTo(39, 492)
      ..cubicTo(-16, 421, 116, 421, 61, 492)
      ..close();
    path(silk, pop);
    path(Path()..moveTo(43, 492)..cubicTo(14, 421, 86, 421, 57, 492)..close(), cream);
    path(Path()..moveTo(47, 492)..cubicTo(34, 421, 66, 421, 53, 492)..close(), rich);
    line(39, 492, 61, 492, ink, 3);
    _cloudBank(0, 521, 1.03, cream);
    wave(537, 543, 486, rich);
    wave(515, 545, 532, base);
  }

  void _train() {
    path(Path()..moveTo(0, 16)..quadraticBezierTo(41, 50, 108, 15), base, 1.8);
    for (final x in [31.0, 51.0]) {
      dot(x, 24, 5, ink);
      line(x - 1, 29, x + 8, 36, ink, 2.2);
      line(x - 2, 24, x - 9, 26, gold, 2);
    }
    dot(71, 465, 26, gold);
    poly([0, 464, 18, 446, 51, 477, 80, 460, 108, 487, 108, 520, 0, 520], mid);
    line(0, 442, 108, 459, base);
    rect(18, 433, 4, 68, base);
    line(5, 442, 37, 447, base, 3);
    path(Path()..moveTo(0, 473)..lineTo(84, 473)..quadraticBezierTo(94, 473, 94, 488)..lineTo(94, 513)..lineTo(0, 513), cream);
    for (double x = 4; x < 75; x += 16) {
      rect(x, 479, 12, 13, base);
    }
    rect(80, 479, 10, 13, ink);
    rect(0, 497, 94, 8, pop);
    dot(86, 501, 3, cream);
    rect(0, 511, 108, 32, rich);
    rect(0, 512, 108, 6, ink);
    wave(524, 542, 521, base);
  }

  void _windmill() {
    _gull(78, 32, 16, base);
    _gull(45, 48, 9, rich);
    _cloudBank(10, 32, .79, light);
    wave(519, 470, 493, mid);
    poly([24, 530, 38, 473, 56, 473, 69, 530], cream);
    poly([29, 477, 47, 459, 65, 477], pop);
    rect(43, 505, 9, 18, base);
    canvas.save();
    canvas.translate(47, 474);
    canvas.rotate(.56);
    for (var i = 0; i < 4; i++) {
      line(0, 0, 0, -38, base, 3);
      poly([0, -38, 10, -38, 6, -10, 0, -10], rich);
      canvas.rotate(math.pi / 2);
    }
    canvas.restore();
    dot(47, 474, 4.5, gold);
    wave(535, 502, 521, rich);
    wave(518, 541, 527, base);
    for (double x = 4; x < 109; x += 9) {
      dot(x, 529 - x % 8, 2.7, x % 2 == 0 ? gold : cream);
    }
  }

  void _torii() {
    // 注连绳和纸垂
    path(Path()..moveTo(0, 1)..quadraticBezierTo(54, 36, 108, 1), base, 3.5);
    for (final x in [22.0, 54.0, 86.0]) {
      final y = x == 54 ? 18.0 : 13.0;
      poly([x - 5, y, x + 4, y, x, y + 10, x + 7, y + 10, x - 3, y + 29, x - 1, y + 16, x - 7, y + 16], pop);
    }
    dot(74, 462, 27, gold);
    poly([0, 492, 19, 470, 68, 502, 108, 469, 108, 535, 0, 535], mid);
    rect(0, 493, 108, 55, rich);
    poly([21, 523, 27, 457, 36, 457, 32, 523], pop);
    poly([76, 523, 72, 457, 81, 457, 87, 523], pop);
    rect(13, 471, 82, 6, pop);
    rect(50, 455, 8, 19, pop);
    rect(15, 453, 78, 7, pop);
    path(Path()
      ..moveTo(4, 441)
      ..quadraticBezierTo(54, 453, 104, 441)
      ..lineTo(96, 452)
      ..quadraticBezierTo(54, 458, 12, 452)
      ..close(), ink);
    rect(20, 513, 13, 11, base);
    rect(75, 513, 13, 11, base);
    wave(518, 531, 514, base);
    _reflections(529, mid);
    line(40, 512, 68, 512, gold, 2.5);
  }

  void _bridge() {
    _cloudBank(71, 25, 1.28, mid);
    _cloudBank(17, 33, .92, light);
    for (double x = 14; x < 110; x += 17) {
      line(x, 37, x - 9, 53 + x % 9, rich);
    }
    const skyline = [476.0, 491.0, 484.0, 497.0, 471.0, 479.0, 493.0, 457.0, 475.0, 481.0, 469.0];
    for (var i = 0; i < skyline.length; i++) {
      final x = i * 10.0, y = skyline[i];
      rect(x, y, 11, 520 - y, light);
      for (double t = y + 5; t < 494; t += 8) {
        rect(x + 3, t, 4, 3, cream);
      }
    }
    rect(0, 510, 108, 35, mid);
    for (final x in [19.0, 89.0]) {
      rect(x - 3, 442, 6, 80, base);
      dot(x, 440, 2.8, pop);
    }
    // 吊索与抛物线共用同一条缆绳曲线。
    for (double x = 26; x < 89; x += 7) {
      final t = (x - 19) / 70;
      line(x, 446 + 180 * t * (1 - t), x, 501, rich);
    }
    path(Path()..moveTo(-3, 486)..lineTo(19, 446)..quadraticBezierTo(54, 536, 89, 446)..lineTo(111, 486), base, 2.7);
    rect(0, 501, 108, 7, ink);
    line(0, 501, 108, 501, gold, 2);
    wave(516, 535, 513, base);
    _reflections(528, light);
  }

  void _island() {
    _cloudBank(80, 40, .96, light);
    _gull(34, 27, 14, base);
    _gull(55, 52, 8, rich);
    dot(82, 470, 26, gold);
    rect(0, 478, 108, 69, mid);
    _reflections(482, cream);
    path(Path()..moveTo(1, 513)..quadraticBezierTo(44, 485, 96, 513), cream);
    path(Path()..moveTo(32, 502)..quadraticBezierTo(32, 469, 43, 457), ink, 4.5);
    const tips = [(6.0, 454.0), (20.0, 478.0), (32.0, 435.0), (67.0, 436.0), (78.0, 457.0), (62.0, 479.0)];
    for (final (x, y) in tips) {
      final mx = (x + 43) / 2, my = (y + 457) / 2;
      path(Path()
        ..moveTo(42, 458)
        ..quadraticBezierTo(mx, my - 19, x, y)
        ..quadraticBezierTo(mx, my - 3, 42, 458), base);
    }
    dot(40, 460, 4, pop);
    dot(47, 459, 3.2, pop);
    wave(521, 532, 500, rich);
    wave(542, 515, 531, base);
    line(17, 537, 43, 537, mid, 2.2);
  }

  void _koi() {
    void ripple(double x, double y, double r, Color color) {
      for (final scale in [.6, 1.0]) {
        path(Path()..addOval(Rect.fromCenter(center: Offset(x, y), width: r * scale, height: r * scale * .55)), color, 1.7);
      }
    }

    void fish(double x, double y, double angle, Color body, Color tail) {
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(angle);
      poly([9, 14, 21, 31, 10, 27, 4, 37], tail);
      poly([-6, -8, -18, 6, -3, 3, 17, -4, 7, -12], tail);
      path(Path()
        ..moveTo(10, 23)
        ..cubicTo(8, 8, -21, -4, -6, -26)
        ..cubicTo(2, -37, 13, -20, 9, -6)
        ..quadraticBezierTo(7, 0, 10, 23), body);
      dot(-2, -19, 5, tail);
      dot(3, -5, 4, tail);
      dot(5, -23, 1.45, ink);
      canvas.restore();
    }

    ripple(34, 18, 62, mid);
    ripple(88, 43, 36, rich);
    dot(36, 10, 4, rich);
    wave(449, 478, 435, light);
    wave(493, 453, 468, mid);
    wave(478, 541, 485, rich);
    wave(513, 545, 520, base);
    ripple(9, 497, 35, paper);
    ripple(94, 529, 57, mid);
    fish(38, 474, .85, cream, pop);
    fish(73, 500, math.pi + .58, gold, cream);
  }
}
