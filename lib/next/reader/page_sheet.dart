part of 'page_curl.dart';

/// 纸角向页内抬起的距离（以单张纸宽为单位），以及卷曲半径的变化量。
/// 位移与弧度分开控制，同样的翻页进度可以从上角、下角或整条侧边翻起。
class _Bend {
  const _Bend(this.rise, this.roundness, this.contact);
  static const flat = _Bend(0, 0, 0.5);
  final double rise, roundness, contact;

  static double roll(double t) => math.sqrt(math.sin(math.pi * t).clamp(0.0, 1.0));

  factory _Bend.automatic(double t, double anchor, double reach) {
    // 起翻时先提起页角，越过书脊后逐渐放平，半径在行程中段最大。
    final phase = t + 0.52 * t * (1 - t);
    final tilt = (anchor * 2 - 1).clamp(-1.0, 1.0);
    return _Bend(reach * tilt * math.sin(math.pi * phase), roll(t), anchor);
  }

  // 松手后从抓住的角度归位。横拖不会突然斜起，斜拖也不会在中途翻到对角。
  _Bend release(double t, double time) => _Bend(
    rise * (1 - Curves.easeInOut.transform(time)),
    ui.lerpDouble(roundness, roll(t), Curves.easeOut.transform(time))!,
    contact,
  );
}

/// 在纸张自身的平面内计算卷曲，最后一步才转换到屏幕坐标。
/// 双页的原点是中缝，单页的原点是左边界。单页回翻沿同一条纸路反向展开。
class _Sheet {
  _Sheet(this.size, double progress, _Bend bend, this.dual, int dir, this.bg, this.dark)
      : direction = dual ? dir : 1 {
    if (!dual && dir < 0) {
      _unroll(progress, bend);
    } else {
      _roll(2 * width * progress, bend.rise * width, bend.roundness);
    }
  }

  final Size size;
  final bool dual, dark;
  final int direction;
  final Color bg;
  late final width = dual ? size.width / 2 : size.width;

  // 沿折线切出平行窄带。平整区只需纸角，圆弧两面共用弧顶的一对顶点。
  static const _segments = 32, _capacity = (_segments + 1 + 4) * 2;
  final _positions = Float32List(_capacity * 2);
  final _uv = Float32List(_capacity * 2);
  final _light = Int32List(_capacity);
  int _count = 0, _split = 0;
  late final double _radius;

  double _screen(double x) => direction > 0 ? size.width - width + x : width - x;

  void _point(double u, double v, double dx, double dy, double light) {
    final i = _count++;
    _positions[2 * i] = _screen(u + dx);
    _positions[2 * i + 1] = v + dy;
    _uv[2 * i] = _screen(u);
    _uv[2 * i + 1] = v;
    _light[i] = 0xff000000 | ((255 * light).round().clamp(0, 255) * 0x010101);
  }

  // 弧面在两端都要给平直部分留出余量，不能跨过书脊。
  static const _fill = 0.94;
  double get _limit => math.min(width * (dual ? 0.49 : 0.235), size.height * 0.36);

  void _roll(double dx, double dy, double roundness) {
    final h = size.height;
    // 纸角到装订端点的距离不能超过页宽。接近极限时渐进增加阻力，
    // 边界内的普通拖动则保留完整的二维位移。
    final reach = math.min(h, math.sqrt(math.max(0.0, dx * (2 * width - dx))));
    if (reach < 0.001 || dy.abs() < 0.0001) {
      dy = 0;
    } else if (dy.abs() > 0.75 * reach) {
      final excess = dy.abs() / reach - 0.75;
      dy = dy.sign * reach * (0.75 + excess / (1 + 4 * excess));
    }
    final distance = math.sqrt(dx * dx + dy * dy);
    final nx = distance == 0 ? 1.0 : dx / distance, ny = distance == 0 ? 0.0 : dy / distance;
    final center = distance / 2;
    final room = math.max(0.0, math.min(center, width * nx - center));
    _mesh(nx, ny, center, math.min(room * _fill, roundness * _limit), roundness);
  }

  // 单页回翻时纸尖尚在屏外，手指实际牵住的是卷边。令弧顶经过触点，
  // 由弧顶的投影距离 ridge = center + arc - radius 反求卷曲中心。
  void _unroll(double t, _Bend bend) {
    final lead = -t * (1 - t) * width * bend.rise / (0.22 + bend.rise.abs());
    final slope = lead / size.height;
    final nx = 1 / math.sqrt(1 + slope * slope), ny = slope * nx;
    final across = width * nx;
    final y = size.height * (ny >= 0 ? 1 - bend.contact : bend.contact);
    final ridge = (across * (1 - t) + ny.abs() * y).clamp(0.0, across);
    const k = 1 - 2 / math.pi;
    final room = math.min(ridge / (1 + _fill * k), (across - ridge) / (1 - _fill * k));
    final arc = math.min(room * _fill, bend.roundness * _limit);
    _mesh(nx, ny, ridge - k * arc, arc, bend.roundness);
  }

  void _mesh(double nx, double ny, double center, double arc, double roundness) {
    // q 是原纸面上的点沿拉动方向到页角的距离。弯曲区以位移中点为中心，
    // 两端与平纸相切。反面平直区的投影位移为 2(q - center)，q=0 正好落在抓点。
    final h = size.height;
    final across = width * nx, along = h * ny.abs();
    _radius = 2 * arc / math.pi;
    final cuts = <double>[0, across, along, across + along];
    for (var i = 0; i <= _segments; i++) {
      cuts.add(center + arc * (2 * i / _segments - 1));
    }
    cuts.sort();
    double? previous;
    for (final q in cuts) {
      if (previous == q) continue;
      previous = q;
      final s = center + arc - q;
      double shift = 0, shade = 0;
      if (q == center) _split = _count;
      if (s >= 2 * arc) {
        shift = 2 * (q - center);
        shade = 0.026 * roundness;
      } else if (s > 0) {
        final angle = s / _radius;
        final slope = math.sin(angle);
        shift = _radius * slope - s;
        shade = (dark ? 0.30 : 0.19) * slope * slope + (q < center ? 0.026 * roundness : 0);
      }

      // 直线 nx * (width - u) + |ny| * v = q 与矩形的两个交点。
      // 插入四个纸角对应的切线，斜着拉时也不会截短纸边。
      final near = q <= across ? 0.0 : ((q - across) / ny.abs()).clamp(0.0, h);
      final far = q >= along ? h : (q / ny.abs()).clamp(0.0, h);
      for (final v in [near, far]) {
        final u = (width - (q - ny.abs() * v) / nx).clamp(0.0, width);
        _point(u, ny >= 0 ? h - v : v, nx * shift, ny * shift, 1 - shade);
      }
    }
  }

  // 从弧顶一端沿外沿走到纸尖，再返回另一端。填充时闭合为整个纸背，描边时只画纸边。
  Path _outline() {
    final edge = Path()..moveTo(_positions[2 * _split], _positions[2 * _split + 1]);
    for (int i = _split - 2; i >= 0; i -= 2) {
      edge.lineTo(_positions[2 * i], _positions[2 * i + 1]);
    }
    for (int i = 1; i <= _split + 1; i += 2) {
      edge.lineTo(_positions[2 * i], _positions[2 * i + 1]);
    }
    return edge;
  }

  // 只模糊纸背轮廓的蒙版。整圈投影一次完成，避免凹边上的阴影条相交发黑。
  void _shadow(Canvas canvas, Path edge, double lift) {
    final spread = math.min(_radius * 0.26, 22.0);
    canvas.save();
    canvas.translate(-direction * spread * 0.24, spread * 0.30);
    canvas.drawPath(edge, Paint()
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, spread)
      ..color = Colors.black.withValues(alpha: (dark ? 0.44 : 0.27) * lift));
    canvas.restore();
  }

  void _draw(Canvas canvas, ui.Image image, double ratio, {required bool back}) {
    final first = back ? 0 : _split, end = back ? _split + 2 : _count;
    if (end - first < 4) return;
    final uv = Float32List((end - first) * 2);
    for (var i = first; i < end; i++) {
      // 双页背面取目标屏的另一半，沿中缝反采样。单页的纸背透出反向淡字。
      uv[2 * (i - first)] = (back && dual ? size.width - _uv[2 * i] : _uv[2 * i]) * ratio;
      uv[2 * (i - first) + 1] = _uv[2 * i + 1] * ratio;
    }
    final translucent = back && !dual;
    final colors = translucent ? Int32List(end - first) : Int32List.sublistView(_light, first, end);
    if (translucent) {
      final paper = Color.lerp(bg, dark ? Colors.white : const Color(0xFFFFF9ED), dark ? 0.06 : 0.13)!;
      final alpha = (0.91 * 255).round() << 24;
      for (var i = 0; i < colors.length; i++) {
        final light = _light[i] & 255;
        colors[i] = alpha | ((paper.r * light).round() << 16) | ((paper.g * light).round() << 8) | (paper.b * light).round();
      }
    }
    final vertices = ui.Vertices.raw(ui.VertexMode.triangleStrip, Float32List.sublistView(_positions, first * 2, end * 2),
        textureCoordinates: uv, colors: colors);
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
      }
      _draw(canvas, image, ratio, back: false);
    }
    if (back || !dual) {
      final lift = (_radius / 18).clamp(0.0, 1.0);
      final edge = lift > 0.001 ? _outline() : null;
      if (edge != null) _shadow(canvas, edge, lift);
      _draw(canvas, image, ratio, back: true);
      if (edge != null) {
        canvas.drawPath(edge, Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.85
          ..color = Colors.white.withValues(alpha: (dark ? 0.15 : 0.74) * lift));
      }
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
