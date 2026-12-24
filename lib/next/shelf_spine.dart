import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kPrimaryButton, LongPressGestureRecognizer, TapGestureRecognizer, PointerDeviceKind, PointerHoverEvent, PointerScrollEvent, PointerScrollInertiaCancelEvent, PointerSignalEvent;
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart' show HardwareKeyboard, HapticFeedback, KeyDownEvent, KeyEvent, KeyRepeatEvent, KeyUpEvent, LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'env.dart';
import 'library.dart';
import 'motion.dart';
import 'pages/cover_picker_page.dart' show kCoverAspect;
import 'pages/volumes_page.dart' show volumeHeroShuttle;
import 'shelf_3d.dart';
import 'spine/jacket.dart';
import 'text.dart';
import 'volumes.dart' show volumeChangeForProvider;
import 'widgets.dart';

/// 书脊书架的几何布局与 3D 翻出模型。
///
/// 未选中的书紧凑竖插在架子上（书脊朝外），当前选中的书向前抽出、微倾并旋转 90° 展示完整封面，
/// 相邻书脊按翻转中两本书的投影边界让位。
abstract final class ShelfSpineLayout {
  // 触屏的翻书键和操作按钮均保留至少 48px 的点击范围。
  static double get arrowSize => isDesktop ? 32 : kMinInteractiveDimension;
  static double actionHeight(double textScale) => math.max(36 * textScale, isDesktop ? 36.0 : kMinInteractiveDimension);

  static double infoHeight(double textScale, {bool single = false}) {
    final navigation = single ? 0.0 : arrowSize + 4;
    return navigation + (26 + 18) * textScale + 2 + 12 + actionHeight(textScale) + 4;
  }

  /// 按书高动态预留上下安全呼吸区：覆盖 3D 透视拉近、微倾角旋转包围盒、悬停上抽与底部阴影，防止关闭顶部横幅后封面顶角越界。
  static double stagePad(double h) => math.max(68.0, h * 0.22);

  /// 由可用宽高推导单本书的高度 [h]、封面宽 [d]、书脊宽 [ws] 与紧凑书脊间距 [gap]。
  static ({double h, double d, double ws, double gap}) metrics(double width, double availStageHeight) {
    final maxByHeight = math.min(availStageHeight - 68.0, availStageHeight / 1.22).clamp(160.0, 380.0);
    // 封面宽不超过屏宽 56%，保证手机竖屏左右至少各露两根书脊
    final maxByWidth = (width * 0.56) / kCoverAspect;
    final h = math.min(maxByHeight, maxByWidth).clamp(160.0, 380.0);
    final d = h * kCoverAspect;
    final ws = (h * 0.172).clamp(38.0, 64.0);
    // 书脊紧凑排列（2.5~4px 缝隙），贴近实体排满一架的视觉密度
    final gap = (h * 0.009).clamp(2.5, 4.5);
    return (h: h, d: d, ws: ws, gap: gap);
  }

  static double stageHeight(double h) => h + stagePad(h);

  /// $C^2$ 连续的平滑阶跃函数：$r \in (-1, 1)$ 时为 $(r + \sin(\pi r)/\pi)/2$，否则 $\pm 0.5$。
  static double smoothStepB(double r) {
    if (r.abs() < 1.0) return (r + math.sin(math.pi * r) / math.pi) / 2.0;
    return r.sign * 0.5;
  }

  /// 展开度 `o ∈ [0, 1]`：`1` 表示当前抽出的封面，`0` 表示竖插书脊，滑动经过时平滑半开合。
  static double openness(double r) {
    final t = (1.0 - r.abs()).clamp(0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
  }

  /// 相对中心偏移 [r] 的透视参考位置，用于计算角度和预裁剪。实际排布按投影宽度确定。
  static double centerX(double r, double ws, double d, double gap, {double reveal = 1}) =>
      r * (ws + gap) + (d - ws + 2.0 * gap + 12.0) * smoothStepB(r) * math.sin(reveal * math.pi / 2);

  /// 计算相对位置 [r] 处书盒的 3D 姿态与双面受光压暗系数。
  static ({double x, double o, double rotY, double rotZ, double z, double dy, double spineShade, double coverShade}) pose(
    double r,
    double h,
    double ws,
    double d,
    double gap, {
    double reveal = 1,
    double lift = 0,
    double tiltY = 0,
    bool reduceMotion = false,
  }) {
    final o = openness(r) * reveal;
    final rotY = (math.pi / 2) * o + (reduceMotion ? 0.0 : tiltY * o);
    final rotZ = reduceMotion ? 0.0 : -0.024 * o; // 抽出时逆时针微倾约 1.4°
    // z_world 负方向朝向观察者：竖插时书脊落在 z=0，抽出后封面向观察者推近 0.14H
    final z = (1.0 - o) * (d / 2) + o * (ws / 2) - (reduceMotion ? 0.0 : o * 0.14 * h);
    // 中央展开封面严格垂直居中，仅侧面书脊悬停时轻轻上抽，避免顶部越界
    final dy = reduceMotion ? 0.0 : -(lift * 0.042 * h);
    return (
      x: centerX(r, ws, d, gap, reveal: reveal),
      o: o,
      rotY: rotY,
      rotZ: rotZ,
      z: z,
      dy: dy,
      spineShade: (o * 0.40) * (1.0 - lift * 0.35),
      coverShade: (1.0 - o) * 0.34,
    );
  }

  /// 计算当前视口内可见的书籍序号，按离中心由远及近排序（远的先画，近的叠在上面）。
  static List<int> visibleIndices(double page, int count, double stageW, double ws, double d, double gap, {double reveal = 1}) {
    if (count <= 0) return const [];
    final step = ws + gap;
    final limitX = stageW / 2 + d * 1.1;
    final span = ((limitX / math.max(step, 1.0)).ceil() + 2).clamp(1, count);
    final lo = math.max(0, page.floor() - span);
    final hi = math.min(count - 1, page.ceil() + span);
    final out = <int>[];
    for (var i = lo; i <= hi; i++) {
      if (centerX(i - page, ws, d, gap, reveal: reveal).abs() <= limitX) out.add(i);
    }
    out.sort((a, b) => (b - page).abs().compareTo((a - page).abs()));
    return out;
  }

  /// 两个面的局部坐标原点都在自身中心。投影后右边在左边之前时，看到的是背面。
  /// 按实际投影裁掉背面，不能用固定转角切掉一整条仍然可见的封面。
  static Rect? _faceBounds(Matrix4 matrix, double width, double height) {
    final left = MatrixUtils.transformPoint(matrix, Offset(-width / 2, 0));
    final right = MatrixUtils.transformPoint(matrix, Offset(width / 2, 0));
    if (right.dx - left.dx < .25) return null;
    return MatrixUtils.transformRect(matrix, Rect.fromCenter(center: Offset.zero, width: width, height: height));
  }

  /// 只对正在翻转的两本书做透视。两侧都沿用右侧书的视角，先投影再平移到书架上，
  /// 否则同一转角下，左边已经露出封面、右边却还在书脊背后。
  static List<_SpineSlot> _layout({
    required double page,
    required int count,
    required double stageW,
    required double ws,
    required double d,
    required double gap,
    double reveal = 1,
    double tiltX = 0,
    double tiltY = 0,
    bool reduceMotion = false,
    Map<int, double> lifts = const {},
  }) {
    final h = d / kCoverAspect;
    _ProjectedBook project(int i) {
      final lift = lifts[i] ?? 0;
      final p = pose(i - page, h, ws, d, gap, reveal: reveal, tiltY: tiltY * reveal, lift: lift, reduceMotion: reduceMotion);
      if (p.o == 0) {
        return (spine: Matrix4.translationValues(0, p.dy, 0), cover: null, left: -ws / 2, width: ws, o: 0.0, spineShade: 0.0, coverShade: 0.0);
      }
      final box = Matrix4.identity()
        ..setEntry(3, 2, 1 / (h * 3.8))
        ..multiply(Matrix4.translationValues(p.x.abs(), p.dy, p.z))
        ..rotateZ(p.rotZ)
        ..rotateX(reduceMotion ? 0.0 : tiltX * p.o)
        ..rotateY(p.rotY);
      final spine = box.clone()..multiply(Matrix4.translationValues(0, 0, -d / 2));
      final cover = box
        ..multiply(Matrix4.translationValues(ws / 2, 0, 0))
        ..rotateY(-math.pi / 2);
      final spineRect = _faceBounds(spine, ws, h);
      final coverRect = _faceBounds(cover, d, h);
      final bounds = spineRect == null ? coverRect! : coverRect == null ? spineRect : spineRect.expandToInclude(coverRect);
      return (
        spine: spineRect == null ? null : spine,
        cover: coverRect == null ? null : cover,
        left: bounds.left,
        width: bounds.width,
        o: p.o,
        spineShade: p.spineShade,
        coverShade: p.coverShade,
      );
    }

    // 每翻一页，整排书移动一个书脊的距离。两本书在转动中变宽时，
    // 从组合的中心向两侧让位，避免把宽度的变化也算进滑动距离。
    final first = page.floor();
    final a = project(first), b = project(first + 1);
    final step = ws + gap;
    final pairCenter = (0.5 - (page - first)) * step;
    final x0 = pairCenter - (b.width + gap) / 2;
    final x1 = pairCenter + (a.width + gap) / 2;
    double center(int i) {
      if (i < first) return x0 - (a.width - ws) / 2 - (first - i) * step;
      if (i > first + 1) return x1 + (b.width - ws) / 2 + (i - first - 1) * step;
      return i == first ? x0 : x1;
    }

    final shown = visibleIndices(page, count, stageW, ws, d, gap, reveal: reveal);
    return [
      for (final i in shown) (index: i, book: i == first ? a : i == first + 1 ? b : project(i), x: center(i)),
    ];
  }

  /// 绘制和命中使用同一份投影宽度，半途按住也能选中指尖下的书。
  static int? hitTest({
    double reveal = 1,
    required double localDx,
    required double page,
    required int count,
    required double stageW,
    required double ws,
    required double d,
    required double gap,
    double tiltX = 0,
    double tiltY = 0,
    bool reduceMotion = false,
    Map<int, double> lifts = const {},
  }) {
    final slots = _layout(
      page: page, count: count, stageW: stageW, ws: ws, d: d, gap: gap,
      reveal: reveal, tiltX: tiltX, tiltY: tiltY, reduceMotion: reduceMotion, lifts: lifts,
    );
    for (final slot in slots.reversed) {
      if ((localDx - slot.x).abs() <= (slot.book.width + gap) / 2) return slot.index;
    }
    return null;
  }
}

typedef _ProjectedBook = ({Matrix4? spine, Matrix4? cover, double left, double width, double o, double spineShade, double coverShade});
typedef _SpineSlot = ({int index, double x, _ProjectedBook book});

/// 书架的「书脊」显示方式：成排日系文库本书脊紧凑竖插在架上，当前书物理抽出并 3D 旋转展示完整封面。
class ShelfSpineView extends StatefulWidget {
  const ShelfSpineView({
    super.key,
    required this.books,
    this.initialAid,
    this.onFocusChanged,
    required this.selected,
    required this.heroEnabled,
    this.keyboardActive = true,
    this.preloadEnabled = true,
    required this.coverOf,
    required this.badgeOf,
    this.infoChangesOf,
    required this.subtitleOf,
    required this.actionOf,
    required this.onOpen,
    required this.onRead,
    required this.onToggleSelect,
    this.menuButtonOf,
    this.onContextMenu,
    this.unreadOf,
    this.volumeCountOf,
  });

  final List<LibBook> books;
  final String? initialAid;
  final ValueChanged<String>? onFocusChanged;
  final Set<String> selected;
  final bool heroEnabled;
  final bool keyboardActive;
  final bool preloadEnabled;
  final String Function(LibBook book) coverOf;
  final Widget? Function(LibBook book) badgeOf;
  final Listenable Function(LibBook book)? infoChangesOf;
  final String Function(LibBook book) subtitleOf;
  final ({String label, String? cid}) Function(LibBook book) actionOf;
  final void Function(LibBook book) onOpen;
  final void Function(LibBook book, String cid) onRead;
  final void Function(LibBook book) onToggleSelect;
  final Widget Function(LibBook book)? menuButtonOf;
  final void Function(LibBook book, Offset position)? onContextMenu;
  final int Function(LibBook book)? unreadOf;
  final int Function(LibBook book)? volumeCountOf;

  @override
  State<ShelfSpineView> createState() => _ShelfSpineViewState();
}

class _ShelfSpineViewState extends State<ShelfSpineView> with TickerProviderStateMixin {
  int _cur = 0;
  late final _reveal = AnimationController(vsync: this, value: 1);
  int _trip = 0;
  int? _destination;
  bool _cruising = false;
  bool _keyboardTrip = false;
  int? _interruptedPointer;
  String? _pressedAid;
  late final AppLifecycleListener _lifecycle;
  Timer? _holdTimer;
  LogicalKeyboardKey? _heldArrow;
  int _dir = 1;
  PageController? _pc;
  double _fraction = 0;
  final _focus = FocusNode(debugLabel: 'shelf-spine');
  final _stageKey = GlobalKey();
  DateTime _lastScrollEvent = DateTime(0);
  DateTime _lastWheelStep = DateTime(0);
  double _wheelAccum = 0;
  double _lastAbsDelta = 0;
  bool _wheelLocked = false;
  double _lastCoverWidth = 0;
  var _precached = <String>{};
  final _preloadWindow = <String>{};
  int _lastPrecachedCur = -1;

  // 桌面端微交互：中央封面 3D 视差倾转 + 侧面书脊悬停上抽（空闲自动停帧）
  late final Ticker _ticker = createTicker(_onTick);
  final _motion = ValueNotifier<int>(0);
  Duration _lastTick = Duration.zero;
  double _tiltX = 0, _tiltY = 0;
  double _targetTiltX = 0, _targetTiltY = 0;
  int? _hoveredIndex;
  final _lifts = <int, double>{};
  bool _reduceMotion = false;
  bool _pointerOverBook = false;

  // 记录最近一次布局尺寸供点击坐标命中计算使用
  double _h = 260, _d = 182, _ws = 44, _gap = 3;

  void _ensureTicking() {
    if (_reduceMotion) return;
    if (!_ticker.isActive) {
      _lastTick = Duration.zero;
      _ticker.start();
    }
  }

  void _resetPointerMotion() {
    _hoveredIndex = null;
    _targetTiltX = 0;
    _targetTiltY = 0;
    if (_pointerOverBook) setState(() => _pointerOverBook = false);
    if (_reduceMotion) {
      _tiltX = _tiltY = 0;
      _lifts.clear();
      if (_ticker.isActive) _ticker.stop();
      return;
    }
    if (_tiltX != 0 || _tiltY != 0 || _lifts.isNotEmpty) _ensureTicking();
  }

  int? _hit(double dx, double width) => ShelfSpineLayout.hitTest(
    localDx: dx, page: _page, count: widget.books.length, stageW: width, ws: _ws, d: _d, gap: _gap,
    reveal: _reveal.value, tiltX: _tiltX, tiltY: _tiltY, reduceMotion: _reduceMotion, lifts: _lifts,
  );

  void _onStageHover(PointerHoverEvent e, double stageW, double stageH) {
    if (e.kind != PointerDeviceKind.mouse) return;
    final dx = e.localPosition.dx - stageW / 2;
    final dy = e.localPosition.dy - stageH / 2;
    final inVert = dy.abs() <= _h * 0.56;
    final hit = inVert ? _hit(dx, stageW) : null;
    final overBook = hit != null;
    if (overBook != _pointerOverBook) setState(() => _pointerOverBook = overBook);

    if (_reduceMotion) return;
    final p = _page;
    final settled = (p - _cur).abs() < 0.3;
    final onCover = settled && hit == _cur && dx.abs() <= _d * 0.56 && dy.abs() <= _h * 0.55;
    final nextHover = (!onCover && hit != null && (hit - p).abs() > 0.5) ? hit : null;
    if (onCover) {
      _targetTiltY = -(dx / (_d * 0.55)).clamp(-1.0, 1.0) * 0.11;
      _targetTiltX = (dy / (_h * 0.55)).clamp(-1.0, 1.0) * 0.08;
      _hoveredIndex = null;
      _ensureTicking();
    } else {
      _targetTiltY = 0;
      _targetTiltX = 0;
      if (nextHover != _hoveredIndex) {
        _hoveredIndex = nextHover;
        if (nextHover != null) _lifts.putIfAbsent(nextHover, () => 0);
      }
      if (_hoveredIndex != null || _tiltX != 0 || _tiltY != 0 || _lifts.isNotEmpty) {
        _ensureTicking();
      }
    }
  }

  void _onTick(Duration elapsed) {
    final dt = _lastTick == Duration.zero ? 1 / 60 : ((elapsed - _lastTick).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _lastTick = elapsed;
    final tiltAlpha = 1 - math.exp(-7.0 * dt);
    final liftAlpha = 1 - math.exp(-12.0 * dt);
    final p = _page;
    final settled = (p - _cur).abs() < 0.3;
    final tx = settled ? _targetTiltX : 0.0;
    final ty = settled ? _targetTiltY : 0.0;

    var active = false;
    _tiltX += (tx - _tiltX) * tiltAlpha;
    _tiltY += (ty - _tiltY) * tiltAlpha;
    if ((tx - _tiltX).abs() < 0.0005) {
      _tiltX = tx;
    } else {
      active = true;
    }
    if ((ty - _tiltY).abs() < 0.0005) {
      _tiltY = ty;
    } else {
      active = true;
    }

    final hov = _hoveredIndex;
    if (hov != null && (hov - p).abs() > 0.5) _lifts.putIfAbsent(hov, () => 0);
    final remove = <int>[];
    for (final entry in _lifts.entries.toList()) {
      final target = (hov == entry.key && (entry.key - p).abs() > 0.5) ? 1.0 : 0.0;
      var next = entry.value + (target - entry.value) * liftAlpha;
      if ((target - next).abs() < 0.001) {
        next = target;
      } else {
        active = true;
      }
      if (next == 0) {
        remove.add(entry.key);
      } else {
        _lifts[entry.key] = next;
      }
    }
    for (final k in remove) {
      _lifts.remove(k);
    }

    _motion.value++;
    if (!active) _ticker.stop();
  }

  void _precacheAround(int center) {
    if (!mounted || !widget.preloadEnabled || widget.books.isEmpty || _lastCoverWidth <= 0) return;
    if (center != _cur.clamp(0, widget.books.length - 1)) return;
    _preloadWindow.clear();
    final precached = _precached;
    _lastPrecachedCur = center;
    final size = Size(_lastCoverWidth, _lastCoverWidth / kCoverAspect);
    // 提前预解码前后 2 本封面，兼顾旋转翻出流畅度与显存占用
    for (var d = 0; d <= 2; d++) {
      for (final idx in d == 0 ? [center] : [center + d, center - d]) {
        if (idx < 0 || idx >= widget.books.length) continue;
        final url = widget.coverOf(widget.books[idx]);
        if (url.isEmpty || !_preloadWindow.add(url) || precached.contains(url)) continue;
        if (precached.length >= 128) precached.remove(precached.first);
        precached.add(url);
        NetImage.precache(context, url, size, shouldDecode: () {
          if (!identical(precached, _precached)) return false;
          if (widget.preloadEnabled && _preloadWindow.contains(url)) return true;
          precached.remove(url); // 返回这本书时仍可重新预热
          return false;
        }).ignore();
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onInactive: _releaseArrow);
    FocusManager.instance.addEarlyKeyEventHandler(_onKey);
    _cur = math.max(0, widget.books.indexWhere((b) => b.aid == widget.initialAid));
  }

  PageController _controller(double fraction) {
    if (_pc != null && (_destination != null || _interruptedPointer != null || (fraction - _fraction).abs() < 0.004)) return _pc!;
    final old = _pc;
    _fraction = fraction;
    _pc = PageController(viewportFraction: fraction, initialPage: _cur);
    if (old != null) WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    return _pc!;
  }

  double get _page {
    final pc = _pc;
    return pc != null && pc.hasClients && pc.position.haveDimensions ? pc.page ?? _cur.toDouble() : _cur.toDouble();
  }

  @override
  void didUpdateWidget(ShelfSpineView old) {
    super.didUpdateWidget(old);
    if (!widget.preloadEnabled || widget.books.isEmpty) {
      _preloadWindow.clear();
      _lastPrecachedCur = -1;
    }
    if (!widget.keyboardActive || widget.books.isEmpty) _releaseArrow();
    if (old.books.isEmpty || widget.books.isEmpty) return;
    final aid = old.books[_cur.clamp(0, old.books.length - 1)].aid;
    final i = widget.books.indexWhere((b) => b.aid == aid);
    final target = i >= 0 ? i : math.min(_cur, widget.books.length - 1);
    if (target == _cur) {
      if (!identical(old.books, widget.books)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _precacheAround(_cur);
        });
      }
      return;
    }
    _dir = target >= _cur ? 1 : -1;
    _cur = target;
    _lifts.clear();
    _hoveredIndex = null;
    widget.onFocusChanged?.call(widget.books[target].aid);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _pc?.hasClients == true) _pc!.jumpToPage(_cur);
      if (mounted) _precacheAround(_cur);
    });
  }

  @override
  void dispose() {
    _stopHold();
    FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
    _trip++;
    _lifecycle.dispose();
    _reveal.dispose();
    _ticker.dispose();
    _motion.dispose();
    _pc?.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _go(int i, {bool keyboard = false}) async {
    final pc = _pc;
    if (pc == null || !pc.hasClients || widget.books.isEmpty) return;
    final target = i.clamp(0, widget.books.length - 1);
    final trip = ++_trip;
    _reveal.stop();
    _cruising = false;
    _interruptedPointer = null;
    _keyboardTrip = keyboard;
    _destination = target;
    _dir = target >= _page ? 1 : -1;
    if (pc.position.isScrollingNotifier.value) pc.position.hold(() {});
    try {
      if (_reduceMotion) {
        pc.jumpToPage(target);
      } else if (keyboard) {
        // 与手拖共用由页位置决定的翻转姿态，邻书在移向中央时逐渐露出封面。
        if (_reveal.value < 1) _reveal.animateTo(1, duration: const Duration(milliseconds: 120));
        var next = target;
        while (true) {
          final distance = (next - _page).abs();
          if (distance > 0.001) {
            await pc.animateToPage(next, duration: Duration(milliseconds: (300 * distance).round().clamp(75, 340)), curve: Curves.easeInOutSine);
            if (trip != _trip || !pc.hasClients) return;
          }
          final key = _heldArrow;
          if (key == null) break;
          next += key == LogicalKeyboardKey.arrowRight ? 1 : -1;
          if (next < 0 || next >= widget.books.length) break;
          _cruising = true;
          _destination = next;
        }
      } else {
        if ((_page - target).abs() > 0.001) {
          await _reveal.animateTo(0, duration: Duration(milliseconds: (140 * _reveal.value).round()), curve: Curves.easeInOut).orCancel;
          if (trip != _trip || !pc.hasClients) return;
          final distance = (target - _page).abs();
          await pc.animateToPage(target, duration: Duration(milliseconds: (130 + 55 * distance).round().clamp(140, 680)), curve: Curves.easeInOut);
          if (trip != _trip || !pc.hasClients) return;
        }
        await _reveal.animateTo(1, duration: const Duration(milliseconds: 200), curve: Curves.easeOutCubic).orCancel;
      }
    } on TickerCanceled {
      // 另一段切书动画接管，或书架已销毁。
    } finally {
      if (_trip == trip) {
        _cruising = false;
        _destination = null;
      }
    }
  }

  void _tapIndex(int i) {
    _stopHold();
    _focus.requestFocus();
    final book = widget.books[i];
    if (widget.selected.isNotEmpty || HardwareKeyboard.instance.isMetaPressed) {
      _selectIndex(i);
    } else if (i == _cur && _destination == null && _interruptedPointer == null) {
      widget.onOpen(book);
    } else {
      _go(i);
    }
  }

  void _selectIndex(int i) {
    _stopHold();
    if (i != _cur) {
      _go(i);
    } else if (_interruptedPointer != null || _destination != null || (_page - i).abs() > 0.001) {
      _go(i, keyboard: true);
    }
    widget.onToggleSelect(widget.books[i]);
    _focus.requestFocus();
  }

  int? _hitAtGlobal(Offset globalPos) {
    final box = _stageKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    final local = box.globalToLocal(globalPos);
    return _hit(local.dx - box.size.width / 2, box.size.width);
  }

  void _interruptAt(PointerDownEvent event) {
    final pc = _pc;
    if (_interruptedPointer != null || pc == null || !pc.hasClients) return;
    if (_destination == null && !pc.position.isScrollingNotifier.value) return;
    final index = _hitAtGlobal(event.position);
    _pressedAid = index == null ? null : widget.books[index].aid;
    _interruptedPointer = event.pointer;
    _stopHold();
    _trip++;
    _destination = null;
    _cruising = false;
    _reveal.stop();
    if (pc.position.isScrollingNotifier.value) pc.position.hold(() {});
  }

  int? _pressedIndex(Offset position) {
    if (_interruptedPointer == null) return _hitAtGlobal(position);
    final i = widget.books.indexWhere((b) => b.aid == _pressedAid);
    return i < 0 ? null : i;
  }

  void _finishPointer(PointerEvent event) {
    if (_interruptedPointer != event.pointer) return;
    // 点击和拖动识别器先接管；取消触摸或点在空隙时才就近停靠。
    scheduleMicrotask(() {
      if (mounted && _interruptedPointer == event.pointer) _go(_page.round(), keyboard: true);
    });
  }

  void _onTapGlobal(Offset globalPos) {
    final i = _pressedIndex(globalPos);
    if (i != null) _tapIndex(i);
  }

  void _onSecondaryTap(TapUpDetails event) {
    final position = event.globalPosition;
    final i = _pressedIndex(position);
    if (i == null) return;
    final menu = widget.onContextMenu;
    if (menu == null || widget.selected.isNotEmpty) {
      _onSelectGlobal(position);
    } else {
      menu(widget.books[i], position);
    }
  }

  void _onSelectGlobal(Offset globalPos) {
    final i = _pressedIndex(globalPos);
    if (i != null) _selectIndex(i);
  }

  void _onWheel(PointerSignalEvent e) {
    if (e is PointerScrollInertiaCancelEvent) {
      _wheelAccum = 0;
      _wheelLocked = false;
      _lastAbsDelta = 0;
      return;
    }
    if (e is! PointerScrollEvent) return;
    final delta = e.scrollDelta.dx.abs() > e.scrollDelta.dy.abs() ? e.scrollDelta.dx : e.scrollDelta.dy;
    if (delta == 0) return;
    final now = DateTime.now();
    if (now.difference(_lastScrollEvent) > const Duration(milliseconds: 140)) {
      _wheelAccum = 0;
      _wheelLocked = false;
      _lastAbsDelta = 0;
    }
    _lastScrollEvent = now;
    if (_wheelAccum != 0 && delta.sign != _wheelAccum.sign) {
      _wheelAccum = 0;
      _wheelLocked = false;
    }
    final absDelta = delta.abs();
    if (_wheelLocked) {
      final reaccelerated = absDelta > _lastAbsDelta * 1.8 && absDelta >= 12;
      _lastAbsDelta = absDelta;
      if (!reaccelerated || now.difference(_lastWheelStep) < const Duration(milliseconds: 240)) return;
      _wheelLocked = false;
      _wheelAccum = 0;
    }
    _lastAbsDelta = absDelta;
    _wheelAccum += delta;
    if (_wheelAccum.abs() < 18) return;
    if (now.difference(_lastWheelStep) < const Duration(milliseconds: 220)) return;
    _lastWheelStep = now;
    _wheelLocked = true;
    final step = _wheelAccum > 0 ? 1 : -1;
    _wheelAccum = 0;
    _go(_cur + step);
  }

  bool get _canNavigate {
    if (!widget.keyboardActive || widget.books.isEmpty || !TickerMode.valuesOf(context).enabled) return false;
    // 书架在嵌套导航里；分卷页、弹窗和正在编辑的输入框各自处理键盘。
    for (var route = ModalRoute.of(context); route != null; route = ModalRoute.of(route.navigator!.context)) {
      if (!route.isCurrent || route.navigator == null) return false;
    }
    return FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() == null;
  }

  void _stopHold() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _heldArrow = null;
  }

  void _releaseArrow() {
    _stopHold();
    if (_cruising) _go(_page.round(), keyboard: true);
  }

  void _reducedMotionStep() {
    if (_heldArrow == null || !_canNavigate || !_focus.hasFocus) {
      _stopHold();
      return;
    }
    _go(_cur + (_heldArrow == LogicalKeyboardKey.arrowRight ? 1 : -1));
    _holdTimer = Timer(const Duration(milliseconds: 155), _reducedMotionStep);
  }

  KeyEventResult _onKey(KeyEvent e) {
    final key = e.logicalKey;
    if (e is KeyUpEvent) {
      if (key == _heldArrow) _releaseArrow();
      return KeyEventResult.ignored;
    }
    final open = key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter;
    final arrow = key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowLeft;
    final traversal = key == LogicalKeyboardKey.tab || key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown;
    if (!open && !arrow && !traversal) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isMetaPressed || keyboard.isControlPressed || keyboard.isAltPressed || (keyboard.isShiftPressed && key != LogicalKeyboardKey.tab)) {
      return KeyEventResult.ignored;
    }
    final pc = _pc;
    if (!_canNavigate || pc == null || !pc.hasClients) return KeyEventResult.ignored;
    if (e is KeyRepeatEvent) return KeyEventResult.handled;
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    if (traversal) {
      _releaseArrow();
    } else {
      _stopHold();
    }
    _focus.requestFocus();
    if (arrow) {
      _heldArrow = key;
      final step = key == LogicalKeyboardKey.arrowRight ? 1 : -1;
      final page = _page;
      final target = _destination;
      final adjacent = step > 0 ? page.floor() + 1 : page.ceil() - 1;
      var next = adjacent;
      if (target != null && _keyboardTrip && !_cruising) {
        // 连点最多领先当前画面一本；反向时回到眼前这一步的起点。
        if ((target - page) * step > 0) {
          next = adjacent + step;
        } else if ((target - page) * step < 0) {
          next = step > 0 ? page.ceil() : page.floor();
        }
      }
      _go(next, keyboard: true);
      if (_reduceMotion) _holdTimer = Timer(const Duration(milliseconds: 330), _reducedMotionStep);
    } else if (open) {
      final index = (_cruising ? _page.round() : (_destination ?? _cur)).clamp(0, widget.books.length - 1);
      if (_destination != null) {
        _trip++;
        _destination = null;
        _cruising = false;
        _reveal.value = 1;
        pc.jumpToPage(index);
      }
      widget.onOpen(widget.books[index]);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final books = widget.books;
    if (books.isEmpty) return const SizedBox.shrink();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (reduceMotion != _reduceMotion) {
      _reduceMotion = reduceMotion;
      if (reduceMotion) _resetPointerMotion();
    }
    final textScale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
    return LayoutBuilder(
      builder: (context, c) {
        final infoH = ShelfSpineLayout.infoHeight(textScale, single: books.length == 1);
        final height = c.maxHeight.isFinite ? c.maxHeight : 640.0;
        final m = ShelfSpineLayout.metrics(c.maxWidth, math.max(200.0, height - infoH));
        _h = m.h;
        _d = m.d;
        _ws = m.ws;
        _gap = m.gap;
        // 矮窗达到书高下限后先收上下留白，各保留至少 12px 给抽书倾角和悬停抬升，再允许滚动。
        final naturalStage = ShelfSpineLayout.stageHeight(m.h);
        final stageH = (height - infoH).clamp(m.h + 24, naturalStage);
        final canScroll = stageH + infoH > height + 1;
        final pc = _controller((m.d * 0.5 / math.max(c.maxWidth, 1.0)).clamp(0.08, 0.85));
        final cur = _cur.clamp(0, books.length - 1);
        // 历史被清除或进度同步时，只刷新实际续读位置和操作按钮，不重建整排书。
        final infoChanges = widget.infoChangesOf?.call(books[cur]);
        Widget info() => _info(books[cur], cur, textScale, c.maxWidth);
        final widthChanged = (_lastCoverWidth - m.d).abs() > 8;
        if (widthChanged) {
          _lastCoverWidth = m.d;
          _precached = <String>{};
        }
        if (widget.preloadEnabled && (widthChanged || _lastPrecachedCur != cur)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _precacheAround(cur);
          });
        }
        return Focus(
          focusNode: _focus,
          onFocusChange: (focused) { if (!focused) _releaseArrow(); },
          includeSemantics: false,
          child: Listener(
            onPointerSignal: _onWheel,
            child: SingleChildScrollView(
              physics: canScroll ? const ClampingScrollPhysics() : const NeverScrollableScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: height),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(key: const ValueKey('shelf-spine-stage'), height: stageH, child: _stage(pc, c.maxWidth, stageH)),
                    SizedBox(
                      key: const ValueKey('shelf-spine-info'),
                      height: infoH,
                      child: MediaQuery.withClampedTextScaling(
                        maxScaleFactor: 2,
                        child: infoChanges == null ? info() : ListenableBuilder(listenable: infoChanges, builder: (_, _) => info()),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _stage(PageController pc, double stageW, double stageH) {
    final books = widget.books;
    final cur = _cur.clamp(0, books.length - 1);
    final curBook = books[cur];
    // 在 AnimatedBuilder 外预计算未读数、卷数、角标与静态书脊体，避免滑动/悬停每帧重复计算与重建书脊印刷体
    final approxSpan = ((stageW / 2 + _d * 1.1) / math.max(_ws + _gap, 1.0)).ceil() + 3;
    final preLo = math.max(0, cur - approxSpan);
    final preHi = math.min(books.length - 1, cur + approxSpan);
    final badges = <String, Widget?>{};
    final spineBodies = <String, Widget>{};
    Widget spineBodyFor(LibBook b) => spineBodies.putIfAbsent(
      b.aid,
      () => BookSpineJacket(
        book: b,
        coverOf: widget.coverOf,
        unread: (widget.unreadOf?.call(b) ?? 0) > 0,
        volumeCount: widget.volumeCountOf?.call(b) ?? 0,
      ),
    );
    for (var i = preLo; i <= preHi; i++) {
      spineBodyFor(books[i]);
    }
    Widget? badgeFor(LibBook b) => badges.containsKey(b.aid) ? badges[b.aid] : (badges[b.aid] = widget.badgeOf(b));
    // 舞台对外只暴露一个稳定的 Semantics 节点，屏蔽内部窄页 PageView 高频增删/重挂，规避 macOS AXNode 闪退
    return Semantics(
      container: true,
      button: true,
      selected: widget.selected.contains(curBook.aid),
      label: curBook.shown,
      hint: hz(context, '点击打开分卷，左右滑动或方向键切书'),
      onTap: () => _tapIndex(cur),
      onIncrease: cur < books.length - 1 ? () => _go(cur + 1) : null,
      onDecrease: cur > 0 ? () => _go(cur - 1) : null,
      child: ExcludeSemantics(
        child: MouseRegion(
          cursor: _pointerOverBook ? SystemMouseCursors.click : SystemMouseCursors.basic,
          onHover: (e) => _onStageHover(e, stageW, stageH),
          onExit: (_) => _resetPointerMotion(),
          child: ClipRect(
            key: _stageKey,
            clipper: const ShelfSidesClipper(),
            child: Listener(
              onPointerDown: _interruptAt,
              onPointerUp: _finishPointer,
              onPointerCancel: _finishPointer,
              child: RawGestureDetector(
                behavior: HitTestBehavior.translucent,
                gestures: {
                  TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                    () => TapGestureRecognizer(debugOwner: this),
                    (tap) {
                      tap.onTapUp = (d) => _onTapGlobal(d.globalPosition);
                      tap.onSecondaryTapUp = _onSecondaryTap;
                    },
                  ),
                  LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                    // 按住正在移动的书架可以稍后再拖，静止书架上的长按仍进入多选。
                    () => LongPressGestureRecognizer(debugOwner: this, allowedButtonsFilter: (buttons) =>
                        buttons == kPrimaryButton && _destination == null && _interruptedPointer == null && _pc?.hasClients == true && !_pc!.position.isScrollingNotifier.value),
                    (press) => press.onLongPressStart = (d) => _onSelectGlobal(d.globalPosition),
                  ),
                },
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    IgnorePointer(
                      child: AnimatedBuilder(
                        animation: Listenable.merge([pc, _motion, _reveal]),
                        builder: (context, _) {
                          final p = _page;
                          final slots = ShelfSpineLayout._layout(
                            page: p, count: books.length, stageW: stageW, ws: _ws, d: _d, gap: _gap,
                            reveal: _reveal.value, tiltX: _tiltX, tiltY: _tiltY, reduceMotion: _reduceMotion, lifts: _lifts,
                          );
                          return Stack(
                            alignment: Alignment.center,
                            clipBehavior: Clip.none,
                            children: [for (final slot in slots) _cuboidBook(slot, p.round(), spineBodyFor, badgeFor)],
                          );
                        },
                      ),
                    ),
                    NotificationListener<ScrollStartNotification>(
                      onNotification: (event) {
                        if (event.dragDetails != null && (_interruptedPointer != null || _destination != null)) {
                          _interruptedPointer = null;
                          _stopHold();
                          _trip++;
                          _destination = null;
                          _cruising = false;
                          _reveal.animateTo(1, duration: const Duration(milliseconds: 120), curve: Curves.easeOut);
                        }
                        return false;
                      },
                      child: PageView.builder(
                        key: ObjectKey(pc),
                        controller: pc,
                        itemCount: books.length,
                        pageSnapping: false,
                        physics: const ShelfFlingSnapPhysics(spineGlide: true),
                        onPageChanged: (i) {
                          HapticFeedback.selectionClick();
                          setState(() {
                            if (i != _cur) _dir = i > _cur ? 1 : -1;
                            _cur = i;
                          });
                          if (_lifts.isNotEmpty || _tiltX != 0 || _tiltY != 0) _ensureTicking();
                          widget.onFocusChanged?.call(books[i].aid);
                          _precacheAround(i);
                        },
                        itemBuilder: (context, i) => SizedBox.expand(key: ValueKey('shelf-spine-hit-${books[i].aid}')),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // 只有更朝向读者的一面投影，换面时两者都平滑淡到零，避免窄面把阴影压成黑线。
  static double _shadowStrength(double facing) {
    final t = (2 * facing - 1).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  /// 一本书的双面 3D 盒子：书脊面在正面（z = -d/2），封面在右侧面（x = +ws/2 绕 Y 轴转 -90°）。
  /// 整盒绕 Y 轴旋转 `0 -> +90°` 时，书脊平滑隐去，封面沿同一条折脊边自然转到正面面向读者。
  Widget _cuboidBook(
    _SpineSlot slot,
    int focused,
    Widget Function(LibBook) spineBodyFor,
    Widget? Function(LibBook) badgeFor,
  ) {
    final i = slot.index;
    final book = widget.books[i];
    final pose = slot.book;
    final joined = pose.spine != null && pose.cover != null;
    final coverInFront = pose.o >= .5;
    final selected = widget.selected.contains(book.aid);
    final dx = slot.x - pose.left - pose.width / 2;
    Matrix4 placed(Matrix4 face) => Matrix4.translationValues(dx, 0, 0)..multiply(face);
    final badge = !selected && pose.o > 0.65 ? badgeFor(book) : null;

    Widget? spineFace;
    if (pose.spine case final spineM?) {
      spineFace = Transform(
        key: const ValueKey('spine'),
        alignment: Alignment.center,
        transform: placed(spineM),
        child: SizedBox(
          width: _ws,
          height: _h,
          child: _BookSpine(
            body: spineBodyFor(book),
            join: joined ? BookJoin.right : BookJoin.none,
            shade: pose.spineShade,
            selected: selected,
            showMark: selected && !coverInFront,
            lifted: (_lifts[i] ?? 0) > 0.05,
            standingFactor: _shadowStrength(1 - pose.o),
          ),
        ),
      );
    }

    Widget? coverFace;
    if (pose.cover case final coverM?) {
      final shadowFactor = _shadowStrength(pose.o);
      final cover = Consumer(
        builder: (context, ref, _) {
          ref.watch(volumeChangeForProvider(book.aid));
          return ShelfCoverCard(
            url: widget.coverOf(book),
            join: joined ? BookJoin.left : BookJoin.none,
            decodeSize: Size(_d, _h),
            shade: pose.coverShade,
            selected: selected,
            shadowOpacity: shadowFactor,
          );
        },
      );
      coverFace = Transform(
        key: const ValueKey('cover'),
        alignment: Alignment.center,
        transform: placed(coverM),
        child: SizedBox(
          width: _d,
          height: _h,
          child: Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              // 过中点只切换 Hero 的启用状态，避免拆掉并重新加载两本书的封面。
              HeroMode(
                enabled: widget.heroEnabled && i == focused,
                child: Hero(tag: 'vols:${book.aid}', flightShuttleBuilder: volumeHeroShuttle, child: cover),
              ),
              if (selected && coverInFront)
                const Positioned(top: 8, right: 8, child: _SpineSelectionMark(size: 26))
              else if (badge != null)
                Positioned(top: 8, right: 8, child: badge),
            ],
          ),
        ),
      );
    }

    return KeyedSubtree(
      key: ValueKey('spine-book-${book.aid}'),
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          // 两个面独立抗锯齿，共边像素可能都只有部分覆盖。沿夹角平分面垫两物理像素，
          // 衬条与书共用投影和装订轴，转动时只填底色，不在表面另画一条线。
          if (joined)
            Transform(
              alignment: Alignment.center,
              transform: placed(pose.spine!)
                ..multiply(Matrix4.translationValues(_ws / 2, 0, 0))
                ..rotateY(-math.pi / 4),
              child: SizedBox(
                width: 2 / MediaQuery.devicePixelRatioOf(context),
                height: _h,
                child: const ColoredBox(color: Color(0xFF625951)),
              ),
            ),
          if (coverInFront) ...[?spineFace, ?coverFace] else ...[?coverFace, ?spineFace],
        ],
      ),
    );
  }

  Widget _info(LibBook book, int cur, double textScale, double width) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final n = widget.books.length;
    final selecting = widget.selected.isNotEmpty;
    final selected = widget.selected.contains(book.aid);
    final action = widget.actionOf(book);
    final subtitle = widget.subtitleOf(book);
    final menu = selecting ? null : widget.menuButtonOf?.call(book);
    final actionHeight = ShelfSpineLayout.actionHeight(textScale);
    final arrowSize = ShelfSpineLayout.arrowSize;
    // 最多 9 个页码点需 110px。极窄窗口优先保留可点的页码和可拖动的滑块。
    final showArrows = width >= 280;
    Widget arrow(bool next) {
      final target = cur + (next ? 1 : -1);
      return IconButton(
        key: ValueKey(next ? 'shelf-spine-next' : 'shelf-spine-prev'),
        tooltip: hz(context, next ? '下一本' : '上一本'),
        color: scheme.onSurface.withValues(alpha: 0.56),
        disabledColor: scheme.onSurface.withValues(alpha: 0.18),
        onPressed: target >= 0 && target < n ? () => _go(target) : null,
        style: IconButton.styleFrom(fixedSize: Size.square(arrowSize), padding: EdgeInsets.zero),
        icon: Icon(next ? Icons.chevron_right_rounded : Icons.chevron_left_rounded, size: 21),
      );
    }

    // 不对按钮套 AnimatedSwitcher(key: aid)，避免快滑或拖滑块时高频重挂按钮的 Semantics / Focus 节点
    final button = selecting
        ? ShelfActionButton(
            active: selected,
            onPressed: () => widget.onToggleSelect(book),
            icon: selected ? Icons.check_circle_outline : Icons.radio_button_unchecked,
            label: selected ? '已选中' : '选中',
          )
        : AppPressScale(
            child: FilledButton.icon(
              onPressed: () => action.cid == null ? widget.onOpen(book) : widget.onRead(book, action.cid!),
              style: FilledButton.styleFrom(
                minimumSize: const Size(112, 36),
                padding: const EdgeInsets.symmetric(horizontal: 20),
                shape: const StadiumBorder(),
                visualDensity: VisualDensity.standard,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: Icon(action.cid == null ? Icons.auto_stories_outlined : Icons.play_arrow_rounded, size: 18),
              label: Text(action.label),
            ),
          );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: width < 360 ? 12 : 24),
      child: Column(
        children: [
          if (n > 1) ...[
            SizedBox(
              height: arrowSize,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 12,
                children: [
                  if (showArrows) arrow(false),
                  Flexible(
                    child: ShelfPageIndicator(
                      keyPrefix: 'shelf-spine',
                      index: cur,
                      count: n,
                      activeColor: scheme.primary,
                      onPick: (i) => _pc?.jumpToPage(i),
                      onTapDot: _go,
                    ),
                  ),
                  if (showArrows) arrow(true),
                ],
              ),
            ),
            const SizedBox(height: 4),
          ],
          SizedBox(
            height: 26 * textScale,
            child: MaskedRollSwitcher(
              direction: _dir,
              semanticLabel: book.shown,
              child: Text(
                book.shown,
                key: ValueKey(book.aid),
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleLarge?.copyWith(fontSize: 19, fontWeight: FontWeight.w600, letterSpacing: 0.2, height: 1.28),
              ),
            ),
          ),
          const SizedBox(height: 2),
          SizedBox(
            height: 18 * textScale,
            child: MaskedRollSwitcher(
              direction: _dir,
              semanticLabel: subtitle,
              child: Text(
                subtitle,
                key: ValueKey(book.aid),
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(fontSize: 12.5, color: scheme.onSurfaceVariant.withValues(alpha: 0.8)),
              ),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: actionHeight,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 10,
              children: [
                button,
                if (menu != null) SizedBox(width: actionHeight, child: menu),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SpineSelectionMark extends StatelessWidget {
  const _SpineSelectionMark({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final fill = Theme.of(context).colorScheme.primary;
    final ink = fill.computeLuminance() > 0.179 ? Colors.black : Colors.white;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: fill,
        border: Border.all(color: ink, width: 1.5),
        boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 3, offset: Offset(0, 1))],
      ),
      child: Icon(Icons.check_rounded, color: ink, size: size * 0.72),
    );
  }
}

/// 书脊动态外层：只承载每帧变化的投影、受光压暗遮罩与选中描边，复用外层传入的静态书脊印刷体 [body]。
class _BookSpine extends StatelessWidget {
  const _BookSpine({
    required this.body,
    required this.join,
    required this.shade,
    required this.selected,
    required this.showMark,
    required this.lifted,
    required this.standingFactor,
  });

  final Widget body;
  final BookJoin join;
  final double shade;
  final bool selected;
  final bool showMark;
  final bool lifted;
  final double standingFactor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final radius = join.corners(2.5);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: standingFactor > 0
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: (dark ? 0.34 : 0.16) * standingFactor * (lifted ? 1.4 : 1.0)),
                  blurRadius: lifted ? 12 : 4,
                  offset: Offset(2, lifted ? 8 : 3),
                ),
              ]
            : null,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipRRect(borderRadius: radius, child: body),
          DecoratedBox(
            decoration: BoxDecoration(
              border: join.outline(const Color(0x24000000), .5),
              borderRadius: radius,
              // 书脊转向封面的窄弧面，亮部紧邻封面的压槽。
              gradient: join == BookJoin.right
                  ? const LinearGradient(colors: [Colors.transparent, Color(0x26FFFFFF), Color(0x10000000)], stops: [.86, .966, 1])
                  : null,
            ),
          ),
          if (shade > 0.005)
            DecoratedBox(
              decoration: BoxDecoration(borderRadius: radius, color: Colors.black.withValues(alpha: shade)),
            ),
          ShelfSelectionOutline(selected: selected, radius: radius, join: join, width: join == BookJoin.none ? 2.5 : 3),
          if (showMark) const Positioned(top: 7, left: 0, right: 0, child: Center(child: _SpineSelectionMark(size: 22))),
        ],
      ),
    );
  }
}
