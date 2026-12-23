part of 'art.dart';

/// 季节花木。枝叶、花瓣均以生长点为原点，角度从正上方顺时针计算。
extension _Botanical on _Art {
  void _plant(double x, double y, double scale, double degrees, void Function() draw) {
    canvas.save();
    canvas.translate(x, y);
    canvas.rotate(degrees * math.pi / 180);
    canvas.scale(scale);
    draw();
    canvas.restore();
  }

  void _leaf(double x, double y, double size, double angle, Color color) {
    _plant(x, y, size, angle, () {
      path(Path()..cubicTo(-11, -11, -2, -23, 0, -30)..quadraticBezierTo(13, -10, 0, 0), color);
    });
  }

  void _sakura() {
    final petal = Path()..cubicTo(-11, -3, -11, -17, -5, -20)..lineTo(-1, -17)..lineTo(2, -21)..cubicTo(14, -16, 10, -5, 0, 0);
    void bloom(double x, double y, double size, double angle, Color color) {
      _plant(x, y, size, angle, () {
        for (var i = 0; i < 5; i++) {
          path(petal, color);
          canvas.rotate(math.pi * 2 / 5);
        }
        for (var i = 0; i < 10; i++) {
          line(0, 0, 0, -8, gold, 1);
          canvas.rotate(math.pi / 5);
        }
        dot(0, 0, 3.4, gold);
      });
    }

    bloom(24, 15, 1.1, 12, mid);
    bloom(-1, 32, .79, 52, light);
    _plant(62, 33, .6, 73, () => path(petal, mid));
    wave(543, 554, 475, light);
    wave(508, 552, 510, mid);
    wave(525, 548, 529, rich);
    wave(544, 560, 537, base);
    path(Path()..moveTo(-4, 551)..quadraticBezierTo(13, 517, 88, 479)..lineTo(112, 448), base, 1.8);
    line(33, 513, 41, 478, base);
    line(56, 501, 85, 503, base);
    bloom(19, 515, 1.34, -8, mid);
    bloom(37, 493, .64, 6, light);
    bloom(73, 506, .86, -11, cream);
    bloom(100, 476, 1.18, 16, mid);
    bloom(94, 532, .53, 30, light);
    _plant(27, 454, .61, -56, () => path(petal, mid));
    _plant(77, 455, .38, 25, () => path(petal, rich));
  }

  void _snow() {
    final arm = Path()
      ..lineTo(0, -22)
      ..moveTo(-5, -18)..lineTo(0, -13)..lineTo(5, -18)
      ..moveTo(-6, -10)..lineTo(0, -6)..lineTo(6, -10)
      ..moveTo(0, -10)..lineTo(8.66, -5);
    void flake(double x, double y, double size, double angle, Color color) {
      _plant(x, y, size, angle, () {
        for (var i = 0; i < 6; i++) {
          path(arm, color, 1.65);
          canvas.rotate(math.pi / 3);
        }
      });
    }

    poly([0, 0, 108, 0, 108, 14, 0, 49], light);
    flake(84, 17, 1.13, 9, Colors.white);
    flake(16, 48, .57, 18, rich);
    wave(469, 513, 443, light);
    wave(444, 523, 513, mid);
    wave(535, 540, 473, rich);
    wave(511, 563, 539, base);
    flake(74, 478, 1.52, 13, rich);
    flake(12, 489, 1.25, -17, Colors.white);
    flake(47, 518, .66, 23, cream);
    flake(100, 512, 1.15, 28, Colors.white);
    star(26, 446, 7, pop);
    star(93, 443, 6, gold);
  }

  void _maple() {
    void maple(double x, double y, double size, double angle, Color color) {
      _plant(x, y, size, angle, () {
        line(0, -4, 0, 16, base);
        poly([-19, 5, -9, -1, -27, -11, -14, -12, -18, -27, -6, -17, 0, -38,
          6, -17, 18, -27, 14, -12, 27, -11, 9, -1, 19, 5, 5, 3, 0, 7, -5, 3], color);
        for (final dx in [-12.0, 0.0, 12.0]) {
          line(0, 0, dx, dx == 0 ? -28 : -18, cream, 1.1);
        }
      });
    }

    line(0, 8, 35, 18, base, 2);
    maple(38, 18, .91, 147, rich);
    maple(87, 33, .51, 28, gold);
    dot(27, 479, 31, gold);
    wave(510, 469, 453, light);
    wave(504, 531, 462, mid);
    wave(483, 490, 553, rich);
    wave(537, 552, 507, base);
    maple(22, 500, .7, 47, cream);
    maple(70, 485, 1.22, 14, pop);
    maple(61, 524, .57, -49, gold);
    maple(97, 511, .46, 63, base);
  }

  void _sunflower() {
    void sun(double x, double y, double size) {
      _plant(x, y, size, 0, () {
        final petal = Path()..moveTo(0, -11)..quadraticBezierTo(-11, -24, 1, -36)..quadraticBezierTo(9, -22, 0, -11);
        for (var i = 0; i < 16; i++) {
          path(petal, i.isEven ? gold : const Color(0xFFFFB43C));
          canvas.rotate(math.pi / 8);
        }
        dot(0, 0, 16, base);
        for (var i = 0; i < 12; i++) {
          dot(0, -11, 1.35, gold);
          canvas.rotate(math.pi / 6);
        }
      });
    }

    sun(82, 4, 1.2);
    _leaf(49, 8, 1.2, -132, mid);
    wave(499, 464, 494, light);
    wave(534, 490, 488, mid);
    line(33, 477, 44, 548, base, 3);
    line(87, 500, 81, 544, base, 2);
    _leaf(42, 522, 1.12, -57, rich);
    _leaf(43, 524, 1.1, 52, base);
    _leaf(81, 533, .9, 61, rich);
    sun(87, 494, .72);
    sun(33, 476, 1.13);
    wave(514, 526, 547, rich);
    wave(543, 547, 526, base);
  }

  void _wisteria() {
    void tassel(double x, double y, double size) {
      _plant(x, y, size, 0, () {
        line(0, 0, 0, 58, rich, 1);
        for (var i = 0; i < 8; i++) {
          final k = 1.0 - i / 12;
          final color = i < 2 ? rich : (i < 6 ? mid : light);
          _leaf(0, 5.0 + i * 7, .64 * k, i.isEven ? 135 : -135, color);
          _leaf(0, 5.0 + i * 7, .58 * k, i.isEven ? -155 : 155, color);
        }
        dot(0, 60, 2.5, mid);
      });
    }

    tassel(11, -3, .65);
    tassel(31, -5, 1);
    tassel(53, -2, .54);
    _leaf(52, 0, .96, 138, rich);
    wave(525, 465, 491, light);
    wave(507, 536, 499, mid);
    wave(509, 562, 529, rich);
    wave(544, 538, 522, base);
    path(Path()..moveTo(-2, 435)..quadraticBezierTo(46, 480, 112, 437), base, 2);
    for (final x in [4.0, 26.0, 49.0, 74.0, 99.0]) {
      final y = 437.0 + (108 - x) * x / 145;
      tassel(x, y, x == 49 ? 1.24 : (x == 4 || x == 99 ? .72 : .95));
    }
    _leaf(41, 453, .99, -63, rich);
    _leaf(81, 450, .79, 64, mid);
  }

  void _bamboo() {
    void spray(double x, double y, double angle, Color color) {
      _plant(x, y, 1, angle, () {
        line(0, 0, 23, -9, color);
        _leaf(4, -2, .92, 126, color);
        _leaf(11, -4, .8, 45, color);
        _leaf(21, -8, 1.12, 113, color);
        _leaf(21, -8, .89, 70, color);
      });
    }

    spray(7, 0, 21, rich);
    spray(55, 0, 47, mid);
    dot(79, 473, 25, gold);
    wave(478, 544, 487, light);
    wave(542, 491, 481, mid);
    for (final x in [7.0, 28.0, 101.0]) {
      _plant(x, 537, 1, x == 7 ? 9 : -8, () {
        for (var j = 0; j < 3; j++) {
          final y = -33.0 * j;
          rect(-4, y - 32, 8, 31, x == 28 ? base : rich);
          rect(-5, y - 32, 10, 2, mid);
        }
      });
    }
    spray(15, 471, -2, base);
    spray(89, 471, 194, rich);
    spray(22, 503, -9, rich);
    wave(519, 555, 515, base);
  }

  void _poppies() {
    void bloom(double x, double y, double size, double tilt, Color color) {
      _plant(x, y, size, tilt, () {
        path(Path()..moveTo(-20, -9)..quadraticBezierTo(-12, -28, 0, -20)..quadraticBezierTo(19, -30, 22, -8)..lineTo(0, 7), mid);
        dot(0, -7, 8, ink);
        path(Path()..moveTo(-27, -14)..quadraticBezierTo(-15, -19, 0, -3)..quadraticBezierTo(18, -20, 26, -11)
          ..cubicTo(17, 17, -16, 21, -27, -14), color);
      });
    }

    path(Path()..moveTo(80, -1)..quadraticBezierTo(81, 23, 65, 40), rich, 2);
    bloom(66, 37, .87, -153, pop);
    _leaf(78, 13, 1.09, -104, mid);
    wave(459, 544, 495, light);
    wave(492, 535, 478, mid);
    path(Path()..moveTo(27, 536)..quadraticBezierTo(7, 487, 29, 461)..moveTo(69, 538)..quadraticBezierTo(101, 487, 74, 470), base, 2);
    path(Path()..moveTo(60, 541)..quadraticBezierTo(60, 511, 46, 492), base, 1.8);
    _leaf(85, 499, 1.01, 28, rich);
    _leaf(19, 507, .7, -41, rich);
    bloom(30, 461, .92, 22, rich);
    bloom(74, 470, 1.15, -16, pop);
    bloom(46, 492, .69, -30, cream);
    wave(511, 541, 508, rich);
    wave(530, 558, 522, base);
  }

  void _lotus() {
    void flower(double x, double y, double size) {
      _plant(x, y, size, 0, () {
        final petal = Path()..quadraticBezierTo(-22, -16, 0, -45)..quadraticBezierTo(22, -16, 0, 0);
        for (final a in [-73, 73, -43, 43, 0]) {
          _plant(0, 0, 1, a.toDouble(), () => path(petal, a.abs() == 43 ? light : mid));
        }
        dot(0, -12, 6, gold);
        for (final a in [-58.0, 58.0]) {
          _plant(0, 0, .78, a, () => path(petal, cream));
        }
      });
    }

    flower(39, 42, .82);
    line(8, 46, 86, 46, mid);
    line(21, 53, 65, 53, rich);
    wave(469, 486, 453, light);
    wave(489, 466, 485, mid);
    wave(512, 476, 493, rich);
    path(Path()..addOval(const Rect.fromLTWH(4, 482, 100, 24)), cream, 1.3);
    path(Path()..addOval(const Rect.fromLTWH(25, 489, 58, 10)), cream, 1.3);
    flower(54, 495, 1.25);
    _leaf(69, 517, .61, 89, light);
    _leaf(27, 527, .54, -59, cream);
    wave(513, 543, 526, base);
  }

  void _butterfly() {
    void wings(double x, double y, double size, double angle) {
      _plant(x, y, size, angle, () {
        for (var i = 0; i < 2; i++) {
          line(0, -10, 8, -24, base, 1.3);
          path(Path()..moveTo(0, 4)..cubicTo(23, -3, 35, 11, 17, 25)..quadraticBezierTo(6, 29, 0, 4), rich);
          path(Path()..lineTo(0, 6)..cubicTo(26, 13, 44, -9, 38, -33)..quadraticBezierTo(10, -29, 0, 0), base);
          path(Path()..moveTo(2, 4)..quadraticBezierTo(14, -20, 30, -22)..quadraticBezierTo(27, 3, 2, 4), mid);
          dot(15, 16, 4.5, gold);
          dot(31, -7, 2.5, cream);
          canvas.scale(-1, 1);
        }
        line(0, -11, 0, 19, ink, 4);
      });
    }

    wings(72, 27, .71, -19);
    star(19, 34, 7, gold);
    wave(512, 467, 488, light);
    wave(544, 509, 493, mid);
    wave(498, 563, 514, rich);
    wave(515, 561, 521, base);
    path(Path()..moveTo(3, 537)..cubicTo(74, 489, 52, 564, 34, 535)..quadraticBezierTo(24, 518, 51, 484), cream, 1.8);
    wings(51, 475, 1.02, 22);
    star(20, 444, 7, pop);
    star(81, 513, 8, cream);
  }

  void _ginkgo() {
    void fan(double x, double y, double size, double angle, Color color) {
      _plant(x, y, size, angle, () {
        path(Path()..moveTo(-3, 20)..quadraticBezierTo(4, 9, 0, 0), base, 1.6);
        path(Path()..quadraticBezierTo(-8, -16, -32, -17)..quadraticBezierTo(-21, -45, -2, -40)
          ..lineTo(0, -29)..lineTo(3, -41)..quadraticBezierTo(27, -42, 33, -15)..quadraticBezierTo(15, -18, 0, 0), color);
        for (final dx in [-22.0, -12.0, 12.0, 22.0]) {
          path(Path()..quadraticBezierTo(dx / 4, -15, dx, dx.abs() == 22 ? -23 : -33), cream, 1.3);
        }
      });
    }

    fan(29, 14, .86, 154, gold);
    fan(83, 42, .53, 17, rich);
    wave(459, 527, 483, light);
    wave(491, 540, 453, mid);
    wave(539, 492, 516, rich);
    fan(69, 485, 1.09, -24, gold);
    fan(27, 492, .64, 164, pop);
    fan(67, 530, .72, 54, cream);
    wave(535, 553, 522, base);
  }
}
