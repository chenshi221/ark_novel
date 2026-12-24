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
  double _dragBase = 0, _dragDistance = 0, _furthest = 0, _anchor = 0.84;
  _Bend _bend = _Bend.flat, _startBend = _Bend.flat;
  bool _caught = false;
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
      if (!widget.cover) {
        _bend = _from == 0 ? _automaticBend(_anchor) : _startBend.release(_t, _anim.value);
      }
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
      _auto(nextDirection, _anchor);
    } else {
      _queued = 0;
    }
  }

  void _animateTo(double target, {double? speed}) {
    _anim.stop();
    _from = _t;
    _startBend = _bend;
    _to = target;
    final delta = target - _t;
    if (AppMotion.reduce(context) || delta.abs() < 0.0001) {
      _settle(target == 1);
      return;
    }
    final duration = _queued == 0
        ? PageMotion.duration(delta.abs(), curl: !widget.cover, speed: speed ?? 0)
        : Duration(milliseconds: (90 + delta.abs() * 85).round());
    _curve = speed == null ? (widget.cover ? PageMotion.glide : PageMotion.turn) : PageMotion.release(delta, speed, duration, curl: !widget.cover);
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
    // 点击、键盘翻页没有拖动轨迹。中部点击也保留少量起角，避免整条外沿齐动。
    _anchor = anchor < 0.5 ? math.min(anchor, 0.34) : math.max(anchor, 0.66);
    _bend = _Bend.flat;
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

  // 正翻拖的是页角（两页宽）。单页回翻抓住的是从左边进来的卷边（一屏宽）。
  double get _travel => _size.width * (widget.dual || widget.cover || _dir < 0 ? 1 : 2);

  double get _sheetWidth => widget.dual ? _size.width / 2 : _size.width;

  _Bend _automaticBend(double anchor) {
    // 窄长屏上的同一斜率会让另一端扫过更远的距离，按纸张宽高比收住起角。
    final reach = math.min(0.48, 0.56 * _sheetWidth / _size.height);
    return _Bend.automatic(_t, anchor, reach);
  }

  void _onDragStart(DragStartDetails d) {
    widget.onUserDragStart?.call();
    _anim.stop();
    _queued = 0;
    _start = d.localPosition;
    _caught = _dir != 0;
    _dragBase = _caught ? _t : 0;
    _dragDistance = _furthest = 0;
    if (!_caught) _anchor = (_start.dy / _size.height).clamp(0.0, 1.0);
    _startBend = _caught ? _bend : _Bend(0, 0, _anchor);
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
    _dragDistance = -_dir * delta.dx;
    if (widget.cover) {
      _t = (_dragBase + _dragDistance / _travel).clamp(0.0, 1.0);
    } else {
      _furthest = math.max(_furthest, _dragDistance);
      final width = _sheetWidth;
      final height = _size.height;
      // 从正文起手时平滑接近纸边，避免识别手势的第一帧就把整段空白折起来。
      // 再次接住时保留原抓点，只累加这次位移。
      final inset = (_dir > 0 ? _size.width - _start.dx : _start.dx).clamp(0.0, width * 0.22);
      final catchUp = _caught ? 0.0 : Curves.easeOut.transform((_dragDistance / (width * 0.12 + 2 * inset)).clamp(0.0, 1.0));
      final gap = math.min(_anchor, 1 - _anchor) * height;
      final corner = 1 - Curves.easeInOut.transform(((gap / math.min(width, height) - 0.08) / 0.28).clamp(0.0, 1.0));
      final offsetY = (_anchor < 0.5 ? -gap : gap) * corner * catchUp;
      _t = (_dragBase + (_dragDistance + inset * catchUp) / _travel).clamp(0.0, 1.0);
      // 在长边中部抓纸时，小幅纵向移动不应把卷边推到屏幕另一端。
      // 抓住页角时则从一开始就完整响应两个方向的位移。
      final side = (2 * _t * width / height).clamp(0.0, 1.0);
      final follow = _caught || (!widget.dual && _dir < 0) ? 1.0 : ui.lerpDouble(side, 1.0, corner)!;
      final rise = _startBend.rise + (offsetY - delta.dy * follow) / width;
      final blend = _caught ? (delta.distance / (width * 0.35)).clamp(0.0, 1.0) : 1.0;
      final contact = (_startBend.contact + delta.dy / height).clamp(0.0, 1.0);
      _bend = _Bend(rise, ui.lerpDouble(_startBend.roundness, _Bend.roll(_t), blend)!, contact);
    }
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
    final moved = widget.cover ? (_t - _dragBase) * _travel : _dragDistance;
    final threshold = SwipePagePhysics.commitDistance(_size.width);
    final pulledBack = !widget.cover && _furthest - moved > threshold && moved < _furthest * 0.5;
    final bool complete;
    if (speed.abs() >= SwipePagePhysics.flingVelocity) {
      complete = speed > 0;
    } else if (pulledBack) {
      complete = false;
    } else {
      complete = moved.abs() >= threshold ? moved > 0 : _t >= 0.5;
    }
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
          _bend = _automaticBend(widget.debugCorner);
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
              // 单页回翻时，当前页静止在下层，上一张纸从左侧展开。
              final returning = !widget.dual && _dir < 0;
              final sheet = _Sheet(_size, _t, _bend, widget.dual, _dir, bg, dark);
              final front = returning ? next : current;
              Widget side(bool back) => SnapshotWidget(
                key: ValueKey((sig, back || returning ? _index + _dir : _index, back)),
                controller: _snapshots,
                painter: _SheetPainter(sheet, back),
                child: back ? next : front,
              );
              return Stack(fit: StackFit.expand, children: [returning ? current : next, side(false), if (widget.dual) side(true)]);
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
