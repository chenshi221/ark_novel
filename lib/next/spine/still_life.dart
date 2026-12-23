part of 'art.dart';

/// 日常物件。相同的色板在封面换色时也能保留剪影和层次。
extension _StillLife on _Art {
  void _library() {
    poly([16, 0, 16, 57, 30, 45, 44, 57, 44, 0], rich);
    star(30, 25, 10, cream);
    star(76, 37, 9, mid);
    wave(501, 425, 460, light);
    rect(0, 521, 108, 31, base);
    for (var i = 0; i < 7; i++) {
      final h = 44.0 + ((seed >> i) + i * 13) % 32;
      final c = [rich, base, mid, pop, ink][i % 5];
      canvas.save();
      canvas.translate(i * 15.5 + 1, 521);
      if (i == 4) canvas.rotate(-.19);
      rect(0, -h, 13, h, c);
      rect(1, 5 - h, 11, 2, gold);
      rect(2, -8, 9, 2, cream);
      if (i.isEven) star(6, 18 - h, 4, cream);
      canvas.restore();
    }
    rect(0, 524, 108, 2, gold);
    star(21, 444, 8, mid);
  }

  void _letter() {
    for (var i = -1; i < 8; i++) {
      final x = i * 18.0;
      poly([x, 0, x + 11, 0, x + 1, 14, x - 10, 14], i.isEven ? rich : light);
    }
    path(Path()..addOval(const Rect.fromLTWH(63, -8, 46, 46)), mid, 2);
    for (final y in [25.0, 32.0, 39.0]) {
      path(Path()..moveTo(12, y)..cubicTo(32, y - 9, 51, y + 10, 89, y - 1), mid, 2);
    }
    wave(440, 519, 453, light);
    wave(463, 507, 534, mid);
    wave(517, 548, 488, base);
    canvas.save();
    canvas.translate(54, 486);
    canvas.rotate(-.21);
    rect(-40, -24, 80, 53, cream);
    poly([-40, 29, 0, -4, 40, 29], const Color(0xfff9dabc));
    path(Path()..moveTo(-40, -24)..lineTo(0, 6)..lineTo(40, -24), rich, 2);
    dot(0, 5, 10, base);
    star(0, 5, 7, gold);
    canvas.restore();
    star(25, 448, 8, gold);
  }

  void _melody() {
    void note(double x, double y, Color color) {
      dot(x, y, 6, color);
      line(x + 5, y, x + 5, y - 26, color, 2.5);
      poly([x + 5, y - 26, x + 16, y - 17, x + 5, y - 19], color);
    }
    for (var i = 0; i < 5; i++) {
      final y = 16.0 + 6 * i;
      path(Path()..moveTo(0, y)..cubicTo(27, y + 26, 88, y - 26, 108, y), mid, 1.2);
    }
    note(32, 44, base);
    note(73, 30, rich);
    wave(437, 515, 451, light);
    note(69, 466, rich);
    star(26, 456, 9, pop);
    canvas.save();
    canvas.translate(0, 486);
    canvas.rotate(-.115);
    rect(-2, -5, 119, 91, base);
    for (var i = 0; i < 9; i++) {
      rect(13.0 * i, 0, 11.5, 51, cream);
      if (i != 3 && i != 7) rect(13.0 * i - 4, 0, 7, 32, base);
    }
    canvas.restore();
  }

  void _cafe() {
    for (var i = 0; i < 3; i++) {
      final x = 17.0 + i * 33;
      final y = 18.0 + (i == 1 ? 19 : 0);
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(i == 1 ? .75 : -.6);
      path(Path()..addOval(const Rect.fromLTWH(-10, -15, 20, 30)), i == 1 ? rich : mid);
      path(Path()..moveTo(0, -15)..cubicTo(8, -6, -8, 6, 0, 15), paper, 2);
      canvas.restore();
    }
    wave(501, 403, 487, light);
    wave(518, 535, 480, rich);
    for (final x in [35.0, 52.0]) {
      path(Path()..moveTo(x, 463)..cubicTo(x + 16, 448, x - 10, 453, x + 5, 435), mid, 3);
    }
    path(Path()..addOval(const Rect.fromLTWH(66, 480, 27, 24)), cream, 6);
    path(Path()..moveTo(16, 474)..lineTo(80, 474)..quadraticBezierTo(80, 523, 48, 523)..quadraticBezierTo(16, 523, 16, 474), cream);
    path(Path()..addOval(const Rect.fromLTWH(16, 467, 64, 14)), cream);
    path(Path()..addOval(const Rect.fromLTWH(20, 470, 56, 9)), base);
    star(48, 499, 12, rich);
    wave(522, 555, 521, base);
    line(13, 523, 93, 523, cream, 4);
  }

  void _clock() {
    for (final x in [18.0, 51.0, 92.0]) {
      final y = x == 51 ? 48.0 : 26.0;
      line(x, 0, x, y, mid);
      star(x, y, 11, gold);
    }
    wave(465, 553, 442, rich);
    wave(527, 542, 495, base);
    dot(54, 488, 46, gold);
    dot(54, 488, 42, paper);
    for (var i = 0; i < 12; i++) {
      final a = i * math.pi / 6;
      dot(54 + 35 * math.cos(a), 488 + 35 * math.sin(a), i % 3 == 0 ? 3 : 1.6, cream);
    }
    line(54, 488, 36, 477, gold, 4);
    line(54, 488, 70, 464, cream, 3);
    dot(54, 488, 4, pop);
    star(94, 442, 9, cream);
  }

  void _umbrella() {
    for (var i = 0; i < 13; i++) {
      final x = (i * 29 + seed) % 109 + 1.0;
      final y = 3.0 + (i * 13) % 44;
      line(x, y, x - 6, y + 13, i.isEven ? rich : mid, 2);
      line(x, y + 430, x - 6, y + 443, mid, 2);
    }
    wave(499, 511, 469, light);
    wave(507, 539, 517, rich);
    wave(530, 553, 512, base);
    canvas.save();
    canvas.translate(54, 478);
    canvas.rotate(.24);
    path(Path()..moveTo(0, -42)..lineTo(0, 26)..cubicTo(0, 42, 20, 42, 17, 28), ink, 3);
    final canopy = Path()..moveTo(-45, 0)..cubicTo(-39, -48, 39, -48, 45, 0);
    for (final x in [30.0, 0.0, -30.0]) {
      canopy.quadraticBezierTo(x, -11, x - 15, 0);
    }
    path(canopy, const Color(0xffe46957));
    path(Path()..moveTo(-15, 0)..quadraticBezierTo(-14, -32, 0, -36)..quadraticBezierTo(14, -32, 15, 0)..quadraticBezierTo(0, -11, -15, 0), gold);
    canvas.restore();
  }
}
