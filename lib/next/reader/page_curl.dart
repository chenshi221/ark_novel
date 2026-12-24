import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show DragStartBehavior, PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PaintingContextCallback;

import '../motion.dart';
import 'page_physics.dart';

part 'page_sheet.dart';

/// 外部（点击翻页、朗读等）驱动翻页用。
class PageCurlController {
  Object? _owner;
  void Function(int, double)? _turn;
  ValueChanged<int>? _goTo;

  void next({double anchor = 0.84}) => _turn?.call(1, anchor);

  void prev({double anchor = 0.84}) => _turn?.call(-1, anchor);

  /// 跳到第 [page] 页（相邻页带翻页动画）。
  void goTo(int page) => _goTo?.call(page);
}

/// 单页从外沿卷起，双页绕中缝翻动。正反方向共用同一套手势和纸面几何。
class PageCurl extends StatefulWidget {
  const PageCurl({super.key, this.debugT, this.debugDir = 1, this.debugCorner = 1, this.cover = false, this.dual = false, required this.pageCount, this.firstIndex = 0, required this.pageBuilder, required this.initialIndex, required this.background, this.pageBackground, this.cacheKey, this.cacheInvalidator, this.controller, this.onIndexChanged, this.onReachStart, this.onReachEnd, this.onUserDragStart});

  /// 仅用于 tool/curl_demo.dart 目测：把折叠状态固定在进度 [debugT]（方向 [debugDir]，折角在高度的 [debugCorner] 处）
  final double? debugT;
  final int debugDir;
  final double debugCorner;

  /// 覆盖翻页：往后翻时当前页水平滑出、露出下一页，不卷页。
  final bool cover;

  /// 宽屏双页：以屏幕正中竖轴（左右两页之间的书脊）为轴翻页。
  final bool dual;

  /// 页码范围是 [firstIndex] 到 [pageCount] - 1：跨章时 -1 是上一章的那一屏
  final int pageCount;
  final int firstIndex;

  /// [live] 为 true 表示这是静止时显示的那一页（可以选字）；翻页动画中同一页会被画几次，此时为 false。
  final Widget Function(BuildContext context, int index, bool live) pageBuilder;
  final int initialIndex;
  final Color background;

  /// 可选自定义页面背景层（纸张纹理 / 自定义背景图）；为 null 时使用纯色 [background]。
  final Widget? pageBackground;

  /// 翻页动画期间页面缓存的失效签名（字体、主题、正文排版等变化时更新）。
  final Object? cacheKey;

  /// 翻页动画期间的外部缓存失效通知（如页脚时间/电量每分钟刷新）。
  final ValueListenable<Object?>? cacheInvalidator;
  final PageCurlController? controller;
  final ValueChanged<int>? onIndexChanged;
  final VoidCallback? onReachStart;
  final VoidCallback? onReachEnd;
  final VoidCallback? onUserDragStart;

  @override
  State<PageCurl> createState() => _PageCurlState();
}

class _PageCurlState extends State<PageCurl> with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(vsync: this)..addListener(_tick);
  // 动画帧驱动下沉至内层 ValueListenableBuilder，避免拖动/动画每帧重建外层 LayoutBuilder 与手势容器
  final _frameTick = ValueNotifier<int>(0);
  late int _index = widget.initialIndex.clamp(widget.firstIndex, math.max(widget.firstIndex, widget.pageCount - 1));

  /// _index 只在页面落定时改变。_t 始终从当前页的 0 走向目标页的 1。
  int _dir = 0;

  final _snapshots = SnapshotController(allowSnapshotting: true);
  int _queued = 0;
  double _t = 0;
  double _from = 0, _to = 0;
  Curve _curve = PageMotion.turn;
  Size _size = Size.zero;

  // 翻页动画期间（_dir != 0）按 (index, sig) 缓存 RepaintBoundary 子树，避免每帧重复构建 2~3 份完整页面
  final _animPages = <(int, Object?), Widget>{};
  Object? _animSig;
  int _invalidations = 0;

  // 拖动状态
  Offset _start = Offset.zero;
  double _dragBase = 0, _startTilt = 0, _tilt = 0;
  bool _dragging = false;
  int _edgeDirection = 0; // 没有相邻页时，松手仍拖向章外才换章

  void _bindController(PageCurlController? controller) {
    controller
      ?.._owner = this
      .._turn = _auto
      .._goTo = _jump;
  }

  void _unbindController(PageCurlController? controller) {
    if (controller == null || !identical(controller._owner, this)) return;
    controller
      .._owner = null
      .._turn = null
      .._goTo = null;
  }

  void _onCacheInvalidate() {
    _invalidations++;
    _animPages.clear();
    if (_dir != 0) _frameTick.value++;
  }

  @override
  void initState() {
    super.initState();
    _bindController(widget.controller);
    widget.cacheInvalidator?.addListener(_onCacheInvalidate);
  }

  @override
  void didUpdateWidget(PageCurl old) {
    super.didUpdateWidget(old);
    if (widget.controller != old.controller) {
      _unbindController(old.controller);
      _bindController(widget.controller);
    }
    if (widget.cacheInvalidator != old.cacheInvalidator) {
      old.cacheInvalidator?.removeListener(_onCacheInvalidate);
      widget.cacheInvalidator?.addListener(_onCacheInvalidate);
      _onCacheInvalidate();
    }
    if (widget.cacheKey != old.cacheKey ||
        widget.background != old.background ||
        widget.dual != old.dual ||
        widget.cover != old.cover ||
        widget.pageCount != old.pageCount ||
        widget.firstIndex != old.firstIndex) {
      _animPages.clear();
    }
    _index = _index.clamp(widget.firstIndex, math.max(widget.firstIndex, widget.pageCount - 1));
    if (_dir != 0 && (!_canTurn(_dir) || widget.cover != old.cover || widget.dual != old.dual)) {
      _anim.stop();
      _dir = _queued = 0;
      _dragging = false;
    }
  }

  @override
  void dispose() {
    _unbindController(widget.controller);
    widget.cacheInvalidator?.removeListener(_onCacheInvalidate);
    _animPages.clear();
    _snapshots.dispose();
    _frameTick.dispose();
    _anim.dispose();
    super.dispose();
  }

  bool _canTurn(int dir) => dir > 0 ? _index < widget.pageCount - 1 : _index > widget.firstIndex;

  void _tick() {
    if (_anim.isCompleted) {
      _settle(_to == 1);
    } else {
      _t = _from + (_to - _from) * _curve.transform(_anim.value);
      _frameTick.value++;
    }
  }

  void _settle(bool turned) {
    final dir = _dir;
    _animPages.clear();
    setState(() {
      if (turned) _index += dir;
      _dir = 0;
      _t = 0;
    });
    if (turned) widget.onIndexChanged?.call(_index);
    final nextDirection = turned ? dir : -dir;
    if (_queued > 0 && _canTurn(nextDirection)) {
      _queued--;
      _auto(nextDirection, (_tilt + 1) / 2);
    } else {
      _queued = 0;
    }
  }

  void _animateTo(double target, {double? speed}) {
    _anim.stop();
    _from = _t;
    _to = target;
    final delta = target - _t;
    if (AppMotion.reduce(context) || delta.abs() < 0.0001) {
      _settle(target == 1);
      return;
    }
    final duration = _queued == 0
        ? PageMotion.duration(delta.abs(), curl: !widget.cover, speed: speed ?? 0)
        : Duration(milliseconds: (90 + delta.abs() * 85).round());
    _curve = speed == null ? (widget.cover ? PageMotion.glide : PageMotion.turn) : PageMotion.release(delta, speed, duration);
    _anim.duration = duration;
    _anim.forward(from: 0);
  }

  void _auto(int dir, double anchor) {
    if (_size.isEmpty || _dragging) return;
    if (_dir != 0) {
      // 连点按顺序落页，反向先抵消尚未执行的翻页，再把当前纸张拉回。
      final goingOut = _to == 1;
      if (dir != (goingOut ? _dir : -_dir)) {
        if (_queued > 0) {
          _queued--;
        } else {
          _animateTo(1 - _to);
        }
      } else {
        final target = _index + dir * (_queued + (goingOut ? 2 : 1));
        if (target < widget.firstIndex || target >= widget.pageCount) return;
        _queued++;
        if (_queued == 1) _animateTo(_to, speed: goingOut ? 2.5 : -2.5);
      }
      return;
    }
    if (!_canTurn(dir)) {
      if (dir > 0) return widget.onReachEnd?.call();
      return widget.onReachStart?.call();
    }
    _dir = dir;
    _tilt = (anchor * 2 - 1).clamp(-1.0, 1.0);
    _t = 0;
    setState(() {});
    _animateTo(1);
  }

  void _jump(int page) {
    final target = page.clamp(0, math.max(0, widget.pageCount - 1)).toInt();
    _queued = 0;
    if (_dir != 0 && (target == _index || target == _index + _dir)) {
      _dragging = false;
      _animateTo(target == _index ? 0 : 1);
      return;
    }
    _anim.stop();
    _dir = 0;
    _dragging = false;
    if (target == _index + 1) return _auto(1, 0.84);
    if (target == _index - 1) return _auto(-1, 0.84);
    if (target == _index) return;
    setState(() => _index = target);
    widget.onIndexChanged?.call(_index);
  }

  // 单页卷起后，外沿相对折弯处要多走一倍路程。双页从一侧翻到另一侧正好走一屏。
  double get _travel => _size.width * (widget.dual || widget.cover ? 1 : 2);

  void _onDragStart(DragStartDetails d) {
    widget.onUserDragStart?.call();
    _anim.stop();
    _queued = 0;
    _start = d.localPosition;
    _dragBase = _dir == 0 ? 0 : _t;
    _startTilt = _dir == 0 ? (_start.dy / _size.height * 2 - 1).clamp(-1.0, 1.0) : _tilt;
    _dragging = true;
    _edgeDirection = 0;
  }

  void _onDragUpdate(DragUpdateDetails d) {
    if (!_dragging || _size.isEmpty) return;
    final delta = d.localPosition - _start;
    final starting = _dir == 0;
    if (starting) {
      _edgeDirection = 0;
      if (delta.dx == 0) return;
      final dir = delta.dx < 0 ? 1 : -1;
      if (!_canTurn(dir)) {
        if (delta.dx.abs() >= SwipePagePhysics.commitDistance(_size.width)) _edgeDirection = dir;
        return;
      }
      _dir = dir;
    }
    _t = (_dragBase - _dir * delta.dx / _travel).clamp(0.0, 1.0);
    _tilt = (_startTilt - 2.4 * delta.dy / _size.height).clamp(-1.0, 1.0);
    if (starting) {
      setState(() {});
    } else {
      _frameTick.value++;
    }
  }

  void _onDragEnd(DragEndDetails d) {
    if (!_dragging) return;
    _dragging = false;
    if (_dir == 0) {
      if (_edgeDirection > 0) widget.onReachEnd?.call();
      if (_edgeDirection < 0) widget.onReachStart?.call();
      return;
    }
    final speed = -_dir * d.velocity.pixelsPerSecond.dx;
    final moved = (_t - _dragBase) * _travel;
    final complete = speed.abs() >= SwipePagePhysics.flingVelocity
        ? speed > 0
        : moved.abs() >= SwipePagePhysics.commitDistance(_size.width) ? moved > 0 : _t >= 0.5;
    _animateTo(complete ? 1 : 0, speed: speed / _travel);
  }

  void _onDragCancel() {
    if (!_dragging) return;
    _dragging = false;
    if (_dir != 0) _animateTo(0);
  }

  Widget _cover(Widget current, Widget next, bool dark) {
    final forward = _dir == 1;
    final exposed = forward ? _t : 1 - _t;
    final width = _size.width;
    final lift = math.sin(math.pi * exposed);
    return Stack(fit: StackFit.expand, children: [
      forward ? next : current,
      Transform.translate(offset: Offset(-width * exposed, 0), child: forward ? current : next),
      Positioned(
        left: width * (1 - exposed), top: 0, bottom: 0, width: 8 + 19 * lift,
        child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(
          colors: [
            Colors.black.withValues(alpha: (dark ? 0.32 : 0.17) * lift),
            Colors.black.withValues(alpha: (dark ? 0.09 : 0.045) * lift),
            Colors.transparent,
          ],
          stops: const [0, 0.38, 1],
        ))),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        _size = box.biggest;
        if (_size.isEmpty) return const SizedBox.shrink();
        if (widget.debugT != null) {
          _dir = widget.debugDir;
          _t = widget.debugT!.clamp(0.0, 1.0);
          _tilt = widget.debugCorner * 2 - 1;
        }
        final bg = widget.background;
        final bgLayer = widget.pageBackground;
        final dark = ThemeData.estimateBrightnessForColor(bg) == Brightness.dark;
        Widget withBg(Widget child) => bgLayer == null
            ? ColoredBox(color: bg, child: SizedBox.expand(child: child))
            : Stack(fit: StackFit.expand, children: [bgLayer, child]);

        Widget body;
        if (_dir == 0 || widget.pageCount == 0 || AppMotion.reduce(context)) {
          _animPages.clear();
          body = widget.pageCount == 0 ? (bgLayer ?? ColoredBox(color: bg)) : withBg(widget.pageBuilder(context, _index, true));
        } else {
          body = ValueListenableBuilder<int>(
            valueListenable: _frameTick,
            builder: (context, _, _) {
              final sig = Object.hash(widget.cacheKey, bg, _size, widget.dual, widget.cover, _invalidations);
              if (sig != _animSig) {
                _animSig = sig;
                _animPages.clear();
              }
              Widget cachedPage(int i) => _animPages.putIfAbsent(
                (i, sig),
                () => RepaintBoundary(child: withBg(widget.pageBuilder(context, i, false))),
              );
              final current = cachedPage(_index);
              final next = cachedPage(_index + _dir);
              if (widget.cover) return _cover(current, next, dark);
              final sheet = _Sheet(_size, _t, _tilt, widget.dual, _dir, bg, dark);
              Widget side(bool back) => SnapshotWidget(
                key: ValueKey((sig, back ? _index + _dir : _index, back)),
                controller: _snapshots,
                painter: _SheetPainter(sheet, back),
                child: back ? next : current,
              );
              return Stack(fit: StackFit.expand, children: [next, side(false), if (widget.dual) side(true)]);
            },
          );
        }
        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          supportedDevices: const {PointerDeviceKind.touch, PointerDeviceKind.trackpad, PointerDeviceKind.stylus, PointerDeviceKind.invertedStylus},
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: _onDragStart,
          onHorizontalDragUpdate: _onDragUpdate,
          onHorizontalDragEnd: _onDragEnd,
          onHorizontalDragCancel: _onDragCancel,
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerCancel: (_) => _onDragCancel(),
            child: ClipRect(child: body),
          ),
        );
      },
    );
  }
}
