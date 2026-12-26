import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../motion.dart';

/// 点击/按键翻动有起步和减速，拖动松手则从已有速度接着走。
abstract final class PageMotion {
  static const glide = Cubic(0.24, 0.08, 0.24, 1);
  static const turn = Cubic(0.29, 0.06, 0.55, 1);

  static Duration duration(double distance, {bool curl = false, double speed = 0}) {
    final base = curl ? 410 : 275;
    final ms = base * (0.3 + 0.7 * distance.clamp(0.0, 1.0)) / (1 + speed.abs() * 0.14);
    return Duration(milliseconds: ms.round().clamp(90, base));
  }

  // 三次曲线在起点的斜率为 y1 / x1。限制首段斜率，快速甩动也不会越过终点。
  static Curve release(double distance, double speed, Duration duration, {bool curl = false}) {
    final slope = speed * duration.inMilliseconds / 1000 / distance;
    if (curl) return Cubic(0.3, (0.3 * slope).clamp(0.0, 0.94), 0.54, 1);
    return Cubic(0.28, (0.28 * slope).clamp(0.06, 0.88), 0.32, 1);
  }
}

/// 左右滑动翻页的手感：手指拖过一小段（[commitDistance]）松手就翻到下一页，只碰了一下就弹回原页；
/// 甩一下（速度够快）按甩的方向翻。
///
/// Flutter 自带的 PageScrollPhysics 要拖过半屏才翻页，平板上半屏很长，翻起来很沉。
/// 这里按"这次拖动是从哪一页开始的"（[origin]）算：一次最多翻一页，不会因为拖得远一下子翻过两页。
/// 用的时候 PageView 要关掉 pageSnapping，否则外面那层 PageScrollPhysics 会盖掉这里的判断。
class SwipePagePhysics extends ScrollPhysics {
  const SwipePagePhysics({required this.origin, super.parent});

  /// 这次拖动开始时在第几页（可以是小数：上一次翻页动画还没停稳时又按下）；null 时按离得最近的一页算
  final double? Function() origin;

  /// 拖过多远算"要翻页"：屏宽的 8%，限制在 24～56 像素之间
  static double commitDistance(double viewport) => (viewport * 0.08).clamp(24.0, 56.0);

  /// 松手时速度超过这个（像素 / 秒）就算甩，按方向翻页
  static const flingVelocity = 320.0;

  @override
  SwipePagePhysics applyTo(ScrollPhysics? ancestor) => SwipePagePhysics(origin: origin, parent: buildParent(ancestor));

  /// 松手后要停到的那一页
  static int targetPage({required double current, required double? from, required double velocity, required double viewport}) {
    if (from == null || viewport <= 0 || !viewport.isFinite) return current.round();
    final moved = (current - from) * viewport;
    // 动画中途重新起拖，取该方向相邻的整页，避免先四舍五入再加一而跳过一页。
    int adjacent(double direction) => direction > 0 ? math.max(from.floor() + 1, current.round()) : math.min(from.ceil() - 1, current.round());
    // 一次拖了超过一整页（极少见）：停在离得最近的一页
    if (moved.abs() >= viewport) return current.round();
    if (velocity.abs() >= flingVelocity) {
      // 甩的方向和拖的方向相反：手指往回带了一下，回到原页
      if (moved != 0 && moved.sign != velocity.sign) return from.round();
      return adjacent(velocity);
    }
    if (moved.abs() >= commitDistance(viewport)) return adjacent(moved);
    return from.round();
  }

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    final viewport = position.viewportDimension;
    // 已经顶到头（第一页往前、最后一页往后）：交给外层的 Clamping 处理，翻章逻辑靠它发的 overscroll
    if (viewport <= 0 ||
        (velocity <= 0 && position.pixels <= position.minScrollExtent) ||
        (velocity >= 0 && position.pixels >= position.maxScrollExtent)) {
      return super.createBallisticSimulation(position, velocity);
    }
    final page = targetPage(current: position.pixels / viewport, from: origin(), velocity: velocity, viewport: viewport);
    final target = (page * viewport).clamp(position.minScrollExtent, position.maxScrollExtent);
    final tolerance = toleranceFor(position);
    if ((target - position.pixels).abs() < tolerance.distance) return null;
    // 临界阻尼。限制靠近落点时的初速，避免快甩越过目标又弹回。
    final spring = AppMotion.smoothSpring;
    final maxSpeed = (target - position.pixels).abs() * spring.damping / (2 * spring.mass);
    return ScrollSpringSimulation(spring, position.pixels, target, velocity.clamp(-maxSpeed, maxSpeed), tolerance: tolerance);
  }
}
