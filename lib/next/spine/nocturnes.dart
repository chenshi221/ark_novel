part of 'art.dart';

/// 深色书衣。星尘只随书号变化，前景轮廓和天体保持固定的视觉重心。
extension _Nocturnes on _Art {
  void _stardust(double top, int count) {
    for (var i = 0; i < count; i++) {
      final x = (seed + i * 47) % 106 + 1.0;
      final y = top + ((seed >> 4) + i * 17 + i * i) % 51;
      dot(x, y, i % 5 == 0 ? 1.7 : 0.95, i.isEven ? cream : light);
    }
  }

  void _ring(double x, double y, double radius, Color color, [double width = 1.35]) {
    path(Path()..addOval(Rect.fromCircle(center: Offset(x, y), radius: radius)), color, width);
  }

  void _meteor() {
    _stardust(4, 14);
    const points = [Offset(4, 47), Offset(42, 29), Offset(58, 41), Offset(71, 15), Offset(99, 10)];
    path(Path()..addPolygon(points, false), light, 1.2);
    for (final p in points) {
      dot(p.dx, p.dy, 2.6, cream);
    }
    star(81, 42, 15, gold);
    wave(435, 501, 432, Color.lerp(paper, rich, .46)!);
    _stardust(435, 14);
    wave(502, 426, 509, rich);
    wave(495, 545, 474, Color.lerp(mid, pop, .48)!);
    dot(60, 487, 29, Color.lerp(cream, gold, .4)!);
    poly([24, 458, 96, 432, 61, 451], light);
    dot(24, 458, 3, cream);
    star(102, 447, 6, cream);
    poly([0, 516, 21, 485, 36, 497, 51, 502, 61, 510, 95, 474, 108, 479, 108, 538, 0, 538], Color.lerp(paper, rich, .55)!);
    poly([0, 484, 34, 514, 54, 511, 82, 522, 108, 494, 108, 546, 0, 546], base);
    for (final x in const <double>[6, 14, 24, 29, 32, 60, 65, 71, 84, 91, 98, 105]) {
      dot(x, 525 - x % 5, 1.1, gold);
    }
    poly([0, 533, 108, 534, 108, 538, 0, 536], mid);
    poly([26, 542, 75, 542, 16, 545], light);
    poly([66, 548, 93, 548, 57, 550], mid);
  }

  void _castle() {
    _stardust(6, 10);
    poly([29, 21, 43, 31, 54, 14, 65, 31, 79, 21, 73, 43, 35, 43], gold);
    line(36, 48, 72, 48, gold, 2.5);
    star(54, 34, 6, paper);
    star(15, 39, 6, cream);
    star(94, 13, 8, cream);
    dot(69, 478, 34, gold);
    wave(477, 515, 460, mid);
    wave(469, 533, 487, rich);
    void tower(double x, double y, double w) {
      rect(x - w / 2, y, w, 522 - y, base);
      poly([x - w * .7, y + 1, x, y - w * 1.65, x + w * .7, y + 1], base);
      rect(x - 1.3, y + 5, 2.6, 6, cream);
    }
    tower(19, 487, 12);
    tower(81, 493, 13);
    tower(46, 472, 17);
    tower(62, 484, 9);
    line(46, 446, 46, 434, base);
    poly([46, 434, 61, 437, 46, 441], pop);
    wave(506, 488, 510, base);
    for (var i = 0; i < 19; i++) {
      rect((i * 29) % 101 + 2.0, 508.0 + i * 7 % 19, 2.1, 3, i.isEven ? cream : gold);
    }
    line(16, 534, 89, 534, mid, 2);
    line(48, 540, 69, 540, gold);
    line(25, 545, 57, 545, mid);
  }

  void _pine(double x, double y, double scale, Color color) {
    canvas.save();
    canvas.translate(x, y);
    canvas.scale(scale);
    poly([0, -77, -9, -51, -5, -53, -14, -29, -8, -32, -20, -7, -3, -10, -3, 1, 3, 1, 3, -9, 19, -5, 9, -32, 15, -27, 6, -54, 11, -51], color);
    canvas.restore();
  }

  void _forest() {
    _stardust(4, 16);
    for (final (x, y) in const [(14.0, 42.0), (39.0, 21.0), (88.0, 34.0)]) {
      line(x, 0, x, y, light, 1);
      star(x, y, 9, gold);
    }
    _stardust(435, 17);
    dot(57, 465, 25, cream);
    poly([0, 473, 18, 459, 47, 494, 68, 472, 86, 481, 108, 466, 108, 540, 0, 540], mid);
    for (var i = 0; i < 9; i++) {
      _pine(14.0 * i, 524, .45 + ((seed + i * 7) % 8) * .045, rich);
    }
    wave(495, 560, 489, base);
    _pine(6, 525, 1.16, base);
    _pine(28, 529, .77, base);
    _pine(77, 532, .63, base);
    _pine(100, 524, 1.03, base);
    _stardust(498, 13);
    star(55, 515, 6, gold);
  }

  void _magic() {
    _stardust(5, 10);
    path(Path()..moveTo(7, 0)..quadraticBezierTo(34, 61, 108, 9), gold, 1.5);
    path(Path()..moveTo(40, 0)..quadraticBezierTo(63, 49, 108, 55), gold, 1.2);
    star(52, 33, 12, gold);
    star(92, 50, 6, cream);
    wave(445, 524, 467, rich);
    wave(471, 539, 450, base);
    dot(54, 486, 43, paper);
    _ring(54, 486, 43, gold);
    _ring(54, 486, 36, gold, 1);
    for (var i = 0; i < 12; i++) {
      final angle = math.pi * i / 6;
      dot(54 + 39.5 * math.cos(angle), 486 + 39.5 * math.sin(angle), 1.5, gold);
    }
    dot(54, 486, 25, gold);
    dot(64, 477, 23, paper);
    star(64, 480, 12, cream);
    star(21, 518, 8, cream);
    _stardust(439, 7);
  }

  void _saturn() {
    _stardust(6, 15);
    path(Path()..moveTo(0, 55)..quadraticBezierTo(72, 55, 92, 0), light, 1.2);
    dot(33, 51, 6, gold);
    dot(72, 28, 10, mid);
    star(21, 20, 9, cream);
    wave(501, 534, 483, rich);
    wave(533, 510, 527, base);
    _stardust(436, 18);
    canvas.save();
    canvas.translate(54, 485);
    canvas.rotate(-.42);
    const orbit = Rect.fromLTWH(-55, -12, 110, 24);
    path(Path()..addOval(orbit), cream, 4.6);
    final planet = Path()..addOval(const Rect.fromLTWH(-33, -33, 66, 66));
    path(planet, mid);
    canvas.save();
    canvas.clipPath(planet);
    rect(-34, -32, 68, 9, light);
    rect(-34, -18, 68, 6, gold);
    rect(-34, -9, 68, 2, gold);
    rect(-34, 4, 68, 24, rich);
    canvas.restore();
    path(Path()..addArc(orbit, 0, math.pi), cream, 4.6);
    path(Path()..addArc(orbit.inflate(6), 0, math.pi), gold, 1.5);
    canvas.restore();
    star(93, 439, 6, gold);
    star(16, 526, 9, gold);
  }

  void _city() {
    path(Path()..moveTo(0, 6)..quadraticBezierTo(55, 57, 108, 19), light, 1.4);
    path(Path()..moveTo(0, 47)..quadraticBezierTo(46, 39, 108, 5), mid, 1.4);
    for (final (x, y) in const [(23.0, 24.0), (78.0, 34.0)]) {
      line(x, y, x, y + 12, light);
      rect(x - 4, y + 11, 8, 5, gold);
      dot(x, y + 18, 3.5, cream);
    }
    _stardust(435, 10);
    dot(29, 462, 18, gold);
    wave(476, 499, 463, mid);
    for (var i = 0; i < 10; i++) {
      rect(11.0 * i, 462.0 + (seed + i * 11) % 29, 12, 64, rich);
    }
    line(64, 437, 64, 501, cream, 2);
    dot(64, 438, 2.4, pop);
    rect(60, 451, 8, 20, base);
    const towers = [(0.0, 493.0, 19.0), (21.0, 475.0, 16.0), (39.0, 498.0, 14.0), (54.0, 462.0, 20.0), (76.0, 484.0, 13.0), (90.0, 469.0, 18.0)];
    for (final (x, y, w) in towers) {
      rect(x, y, w, 533 - y, base);
      for (var j = 0; j < 10 && y + j * 6 < 514; j++) {
        if (j % 4 != 1) rect(x + 3, y + j * 6 + 4, 3, 3, j.isEven ? gold : light);
        if (j.isEven) rect(x + w - 6, y + j * 6 + 4, 3, 3, mid);
      }
    }
    rect(0, 518, 108, 34, base);
    for (final x in const [6.0, 24.0, 61.0, 80.0, 94.0]) {
      line(x, 528, x + 8, 528, pop, 2);
      line(x - 3, 535, x + 4, 535, mid, 2);
      line(x, 541, x + 3, 541, light);
    }
  }

  void _lanterns() {
    void lantern(double x, double y, double scale, double angle) {
      canvas.save();
      canvas.translate(x, y);
      canvas.scale(scale);
      canvas.rotate(angle);
      final body = Path()
        ..moveTo(-10, 17)
        ..quadraticBezierTo(-18, -6, -12, -15)
        ..quadraticBezierTo(0, -21, 12, -15)
        ..quadraticBezierTo(18, -6, 10, 17)
        ..close();
      path(body, pop);
      poly([-7, -16, 7, -16, 5, 16, -5, 16], gold);
      dot(0, 10, 5, cream);
      line(-10, 17, 10, 17, gold, 2.5);
      canvas.restore();
    }
    _stardust(4, 11);
    lantern(26, 19, .72, .24);
    lantern(72, 41, .43, -.17);
    star(90, 11, 6, gold);
    wave(456, 544, 462, rich);
    wave(478, 576, 488, base);
    _stardust(438, 22);
    lantern(18, 480, .41, .12);
    lantern(52, 467, 1.16, -.12);
    lantern(89, 446, .54, .2);
    lantern(81, 503, .69, .24);
    lantern(31, 510, .34, -.2);
    for (var i = 0; i < 16; i++) {
      final x = i * 17.0 % 108;
      final y = 525.0 + 10 * math.sin(x * .032);
      line(x, y, x + 3, y - 1, i.isEven ? gold : mid, 2);
    }
  }

  void _fireworks() {
    void burst(double x, double y, double r, Color color) {
      for (var i = 0; i < 18; i++) {
        final angle = math.pi * i / 9;
        final size = i.isEven ? r : r * .68;
        final dx = size * math.cos(angle), dy = size * math.sin(angle);
        line(x + .19 * dx, y + .19 * dy, x + .78 * dx, y + .78 * dy, color, 2);
        dot(x + dx, y + dy, 1.5, i.isEven ? cream : color);
      }
      dot(x, y, 3, cream);
    }
    burst(24, 14, 31, mid);
    burst(88, 39, 20, gold);
    wave(522, 465, 513, rich);
    burst(40, 472, 39, gold);
    burst(91, 488, 25, light);
    burst(11, 508, 19, pop);
    line(40, 516, 40, 539, gold);
    line(87, 513, 83, 538, light);
    wave(516, 547, 513, base);
    for (var i = 0; i < 8; i++) {
      dot(i * 14.0 + 5, 525 + 10 * math.sin(i * .45), 2.7, i.isEven ? pop : cream);
    }
  }

  void _aurora() {
    final mint = Color.lerp(light, const Color(0xFF70FFD7), .78)!;
    void ribbon(double y) {
      final glow = Path()
        ..moveTo(-3, y)
        ..cubicTo(26, y + 42, 50, y - 24, 112, y + 32)
        ..cubicTo(52, y + 5, 31, y + 63, -3, y + 15)
        ..close();
      path(glow.shift(const Offset(0, -7)), rich);
      path(glow, mid);
      path(Path()..moveTo(-3, y + 5)..cubicTo(32, y + 52, 43, y - 8, 112, y + 32), mint, 5);
    }
    ribbon(4);
    star(78, 44, 10, cream);
    star(34, 16, 6, cream);
    ribbon(445);
    _stardust(436, 18);
    poly([0, 505, 24, 474, 52, 502, 74, 469, 108, 503, 108, 539, 0, 539], light);
    poly([0, 511, 14, 491, 18, 495, 23, 484, 38, 499, 45, 496, 52, 502, 65, 485, 70, 492, 74, 481, 80, 490, 84, 488, 108, 505, 108, 539, 0, 539], rich);
    poly([0, 492, 44, 523, 71, 512, 86, 515, 108, 497, 108, 546, 0, 546], base);
    line(28, 532, 68, 532, mint, 2);
    line(58, 538, 85, 538, mid, 2);
    line(35, 544, 55, 544, light);
  }

  void _observatory() {
    _stardust(5, 10);
    for (final r in const <double>[20, 33, 48]) {
      _ring(42, -1, r, mid);
    }
    dot(60, 27, 4, gold);
    star(24, 43, 9, cream);
    star(87, 16, 10, gold);
    _stardust(440, 16);
    star(90, 444, 12, gold);
    star(21, 454, 6, light);
    wave(464, 534, 465, rich);
    wave(508, 476, 510, mid);
    wave(537, 498, 537, base);
    for (final x in const <double>[25, 48, 72]) {
      line(48, 483, x, 522, base, 4);
    }
    dot(48, 483, 6, base);
    canvas.save();
    canvas.translate(48, 477);
    canvas.rotate(-.52);
    rect(-35, -4, 42, 8, base);
    rect(-18, -9, 53, 18, cream);
    rect(-20, -10, 7, 20, base);
    rect(30, -12, 9, 24, base);
    rect(24, -9, 4, 18, gold);
    line(-6, -12, 10, -12, base, 4);
    canvas.restore();
  }
}
