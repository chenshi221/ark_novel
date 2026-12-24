part of 'page_curl.dart';

/// 一张有正反两面的纸。网格坐标以书脊为原点，向外为正；回翻只镜像几何和采样位置，字仍然正向。
class _Sheet {
  _Sheet(this.size, this.t, this.tilt, this.dual, this.direction, this.bg, this.dark) {
    if (dual) {
      _spread();
    } else {
      _roll();
    }
    for (var row = 0; row < _rows; row++) {
      for (var col = 0; col < _cols; col++) {
        final a = row * _stride + col, b = a + _stride;
        _triangle(a, a + 1, b);
        _triangle(b, a + 1, b + 1);
      }
    }
  }

  final Size size;
  final double t, tilt;
  final bool dual, dark;
  final int direction;
  final Color bg;
  late final lift = math.sin(math.pi * t);
  late final softness = math.sqrt(lift);
  late final width = dual ? size.width / 2 : size.width;

  static const _cols = 26, _rows = 12, _stride = _cols + 1, _count = _stride * (_rows + 1);
  final _positions = Float32List(_count * 2);
  final _uv = Float32List(_count * 2);
  final _light = Int32List(_count);
  final _front = <int>[], _back = <int>[];
  final _ridge = <Offset>[], _edge = <Offset>[];

  void _triangle(int a, int b, int c) {
    // 以投影后的绕序判断朝向，卷边两侧共用同一排顶点，不留裁剪缝。
    final p = _positions;
    final dx = p[2 * b] - p[2 * a], dy = p[2 * b + 1] - p[2 * a + 1];
    final cross = dx * (p[2 * c + 1] - p[2 * a + 1]) - dy * (p[2 * c] - p[2 * a]);
    final indices = cross * direction > 0 ? _front : _back;
    indices..add(a)..add(b)..add(c);
  }

  double _screen(double x) => direction > 0 ? size.width - width + x : width - x;

  void _point(int row, int col, double u, double x, double y, double shade) {
    final i = row * _stride + col;
    _positions[2 * i] = _screen(x);
    _positions[2 * i + 1] = y;
    _uv[2 * i] = _screen(u);
    _uv[2 * i + 1] = size.height * row / _rows;
    final light = (255 * (1 - shade)).round().clamp(0, 255);
    _light[i] = 0xff000000 | (light * 0x010101);
    if (col == _cols) _edge.add(Offset(_screen(x), y));
  }

  /// 单页沿斜轴绕半圆柱卷起。纸面距离 s 不变，投影在两端与平面相切；把网格集中到弧面上。
  void _roll() {
    final h = size.height;
    // 起手时只有靠近手指的角翘起，弯曲随后传到另一端，落页前恢复竖直。
    final skew = tilt * softness * (1 - 0.42 * t) * math.min(width * 0.54, h * 0.46);
    final nx = 1 / math.sqrt(1 + skew * skew / (h * h));
    final ny = nx * skew / h;
    final maxArc = math.min(width * 0.24, h * 0.18) * softness;
    // 起手以触点高度为轴心，避免从页角拉起时纸尖比手指跑得快。
    final anchor = 0.5 + 0.5 * tilt * (1 - 2 * t) * (1 - 2 * t).abs();
    for (var row = 0; row <= _rows; row++) {
      final v = row / _rows;
      final axis = (width * (1 - t) + skew * (anchor - v)).clamp(0.0, width);
      final room = math.min(width - axis, axis) * nx;
      final arc = math.min(maxArc, room);
      final radius = 2 * arc / math.pi;
      _point(row, 0, 0, 0, h * v, 0);
      for (var col = 1; col < _cols; col++) {
        final angle = math.pi * ((col - 1) / (_cols - 2) - 0.5);
        final s = radius * angle;
        final u = axis + s / nx;
        final normal = math.cos(angle);
        final delta = radius * normal - arc - s;
        final x = u + nx * delta, y = h * v + ny * delta;
        if (col == _cols ~/ 2) _ridge.add(Offset(_screen(x), y));
        _point(row, col, u, x, y, softness * normal * normal * (dark ? 0.30 : 0.17));
      }
      final delta = -2 * (width - axis) * nx;
      _point(row, _cols, width, width + nx * delta, v * h + ny * delta, 0.018 * lift);
    }
  }

  /// 双页按弧长从固定中缝向外积分。页角先起，纸根后起；前后半程连续，反面自然落在对页。
  void _spread() {
    final h = size.height;
    final angle = math.acos(1 - 2 * t);
    final bend = 1.36 * lift;
    final step = width / _cols;
    for (var row = 0; row <= _rows; row++) {
      final v = row / _rows;
      final offset = v - 0.5;
      final base = angle + offset * tilt * lift * (0.44 + offset * 0.18) - bend / 2;
      double x = 0, z = 0;
      var far = Offset(width, v * h);
      for (var col = 0; col <= _cols; col++) {
        final theta = base + bend * (col - 0.5) / _cols;
        if (col > 0) {
          x += step * math.cos(theta);
          z += step * math.sin(theta);
        }
        final scale = 1 / (1 - z * lift / (width * 7 + h * 2));
        final px = x * scale;
        final py = h * (0.5 + (v - 0.5) * scale) - tilt * z * lift * 0.085;
        final normal = math.sin(theta);
        _point(row, col, col * step, px, py, normal * normal * lift * (dark ? 0.26 : 0.17));
        if (px > (far.dx - width) * direction) far = Offset(_screen(px), py);
      }
      _ridge.add(far);
    }
  }

  /// 软阴影沿纸边逐行展开，不做全屏模糊。抬起时变宽，两端收回到透明。
  void _shadow(Canvas canvas, List<Offset> edge, double extent, double opacity) {
    if (lift < 0.001) return;
    final points = <Offset>[];
    final colors = <Color>[];
    final alpha = softness * opacity * (dark ? 1.4 : 1);
    final dx = extent * direction * (0.25 + 0.75 * lift);
    // 渐变在页角沿竖直方向一同衰减，避免阴影在页面内部留下水平切口。
    void pair(Offset p, double fade) {
      points.add(p);
      points.add(p.translate(dx, 0));
      colors.add(Colors.black.withValues(alpha: alpha * fade));
      colors.add(Colors.transparent);
    }
    pair(edge.first.translate(0, -dx.abs()), 0);
    for (final p in edge) {
      pair(p, 1);
    }
    pair(edge.last.translate(0, dx.abs()), 0);
    final strip = ui.Vertices(ui.VertexMode.triangleStrip, points, colors: colors);
    canvas.drawVertices(strip, BlendMode.dst, Paint());
    strip.dispose();
  }

  void _draw(Canvas canvas, ui.Image image, double ratio, {required bool back}) {
    final indices = back ? _back : _front;
    if (indices.isEmpty) return;
    final uv = Float32List(_uv.length);
    for (var i = 0; i < uv.length; i += 2) {
      // 双页正面与反面分别取两屏中相对的半页，单页纸背透出淡淡的反字。
      uv[i] = (back && dual ? size.width - _uv[i] : _uv[i]) * ratio;
      uv[i + 1] = _uv[i + 1] * ratio;
    }
    final translucent = back && !dual;
    final colors = translucent ? Int32List(_count) : _light;
    if (translucent) {
      final paper = Color.lerp(bg, dark ? Colors.white : const Color(0xFFFFF9ED), dark ? 0.06 : 0.13)!;
      final alpha = (0.93 * 255).round() << 24;
      for (var i = 0; i < _count; i++) {
        final light = _light[i] & 255;
        colors[i] = alpha | ((paper.r * light).round() << 16) | ((paper.g * light).round() << 8) | (paper.b * light).round();
      }
    }
    final vertices = ui.Vertices.raw(ui.VertexMode.triangles, _positions, textureCoordinates: uv, colors: colors, indices: Uint16List.fromList(indices));
    final shader = ui.ImageShader(image, TileMode.clamp, TileMode.clamp, Matrix4.identity().storage, filterQuality: FilterQuality.low);
    canvas.drawVertices(vertices, translucent ? BlendMode.dstOver : BlendMode.modulate, Paint()..shader = shader);
    shader.dispose();
    vertices.dispose();
  }

  void paint(Canvas canvas, ui.Image image, double ratio, bool back) {
    if (!back) {
      if (dual) {
        final fixed = Rect.fromLTWH(direction > 0 ? 0 : width, 0, width, size.height);
        canvas.drawImageRect(image, Rect.fromLTWH(fixed.left * ratio, 0, width * ratio, size.height * ratio), fixed, Paint());
        _shadow(canvas, _edge, -width * 0.16, 0.16);
        final band = math.min(width * 0.12, 65.0);
        canvas.drawRect(Rect.fromLTWH(width - band, 0, band * 2, size.height), Paint()
          ..shader = ui.Gradient.linear(Offset(width - band, 0), Offset(width + band, 0),
              [Colors.transparent, Colors.black.withValues(alpha: 0.15 * lift), Colors.transparent], const [0, 0.5, 1]));
      }
      _shadow(canvas, _ridge, width * 0.115, 0.16);
      _draw(canvas, image, ratio, back: false);
    }
    if (back || !dual) {
      if (!dual) _shadow(canvas, _edge, -width * 0.072, 0.15);
      _draw(canvas, image, ratio, back: true);
      final outline = Path()..addPolygon(_edge, false);
      canvas.drawPath(outline, Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9
        ..color = Colors.white.withValues(alpha: (dark ? 0.15 : 0.72) * lift));
    }
  }
}

/// 只在翻页期间缓存纸面。换页、状态更新或退出动画后由 SnapshotWidget 释放纹理。
class _SheetPainter extends SnapshotPainter {
  _SheetPainter(this.sheet, this.back);
  final _Sheet sheet;
  final bool back;

  @override
  void paintSnapshot(PaintingContext context, Offset offset, Size size, ui.Image image, Size sourceSize, double pixelRatio) {
    final canvas = context.canvas;
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    sheet.paint(canvas, image, pixelRatio, back);
    canvas.restore();
  }

  @override
  void paint(PaintingContext context, Offset offset, Size size, PaintingContextCallback painter) => painter(context, offset);

  @override
  bool shouldRepaint(_SheetPainter oldPainter) => sheet != oldPainter.sheet || back != oldPainter.back;
}
