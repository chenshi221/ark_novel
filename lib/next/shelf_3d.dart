import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind, PointerHoverEvent, PointerScrollEvent, PointerScrollInertiaCancelEvent, PointerSignalEvent;
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/scheduler.dart' show SchedulerBinding, Ticker;
import 'package:flutter/services.dart' show HardwareKeyboard, HapticFeedback, KeyDownEvent, KeyEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'cover_color.dart';
import 'library.dart';
import 'motion.dart';
import 'pages/cover_picker_page.dart' show kCoverAspect;
import 'pages/volumes_page.dart' show volumeHeroShuttle;
import 'spine/jacket.dart' show shelfBookDataProvider;
import 'text.dart';
import 'volumes.dart' show volumeChangeForProvider;
import 'widgets.dart';

/// 展示页通用的平滑缓动曲线（统一接入全项目苹果减速曲线）。
const Curve kShelfEase = AppMotion.curve;

/// 平稳文字切换：原地极轻淡入淡出，无上下位移，避免切书时基线晃动。
/// 系统开启「减弱动态效果」时直接替换内容。
class MaskedRollSwitcher extends StatelessWidget {
  const MaskedRollSwitcher({
    super.key,
    required this.child,
    this.direction = 1,
    this.duration = AppMotion.fast,
    this.delay = Duration.zero,
    this.alignment = Alignment.center,
    this.semanticLabel,
  });

  final Widget child;

  /// 保留参数以兼容既有调用方；当前采用原地淡入淡出，不做方向位移。
  final int direction;
  final Duration duration;

  /// 保留参数以兼容既有调用方。
  final Duration delay;
  final AlignmentGeometry alignment;

  /// 提供稳定无障碍标签：隔离内部切换节点的增删重挂，规避 macOS AccessibilityBridge 闪退。
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduce(context)) {
      final staticChild = Align(alignment: alignment, child: child);
      return semanticLabel != null
          ? Semantics(label: semanticLabel, child: ExcludeSemantics(child: staticChild))
          : staticChild;
    }
    final currentKey = child.key;
    final switcher = AnimatedSwitcher(
      duration: duration,
      reverseDuration: Duration(milliseconds: math.max(80, duration.inMilliseconds - 40)),
      switchInCurve: AppMotion.curve,
      switchOutCurve: AppMotion.exit,
      layoutBuilder: (current, previous) => Stack(alignment: alignment, children: [...previous, ?current]),
      transitionBuilder: (w, animation) {
        final incoming = w.key == currentKey;
        final faded = FadeTransition(opacity: animation, child: w);
        return semanticLabel != null ? faded : ExcludeSemantics(excluding: !incoming, child: faded);
      },
      child: child,
    );
    if (semanticLabel != null) {
      return Semantics(
        label: semanticLabel,
        child: ExcludeSemantics(child: switcher),
      );
    }
    return switcher;
  }
}

/// 书脊 / 立体书架通用的极简轻胶囊主按钮：纸面浅底 + 极细描边，悬停柔和提亮，避免高饱和糖果色抢戏。
class ShelfActionButton extends StatelessWidget {
  const ShelfActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final bg = active
        ? scheme.primary.withValues(alpha: dark ? 0.24 : 0.12)
        : (dark ? scheme.onSurface.withValues(alpha: 0.06) : scheme.surfaceContainerLowest);
    final fg = active ? scheme.primary : scheme.onSurface.withValues(alpha: 0.88);
    final border = active ? scheme.primary.withValues(alpha: 0.45) : scheme.onSurface.withValues(alpha: dark ? 0.18 : 0.14);
    final hoverBorder = active ? scheme.primary.withValues(alpha: 0.65) : scheme.onSurface.withValues(alpha: dark ? 0.34 : 0.28);
    return AppPressScale(
      scale: 0.965,
      child: OutlinedButton.icon(
        onPressed: onPressed,
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
          padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 20)),
          elevation: const WidgetStatePropertyAll(0),
          shape: const WidgetStatePropertyAll(StadiumBorder()),
          foregroundColor: WidgetStatePropertyAll(fg),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.pressed)) return scheme.onSurface.withValues(alpha: dark ? 0.14 : 0.08);
            if (states.contains(WidgetState.hovered)) return scheme.onSurface.withValues(alpha: dark ? 0.10 : 0.045);
            return bg;
          }),
          side: WidgetStateProperty.resolveWith((states) => BorderSide(color: states.contains(WidgetState.hovered) ? hoverBorder : border, width: 1)),
          overlayColor: const WidgetStatePropertyAll(Colors.transparent),
          textStyle: const WidgetStatePropertyAll(TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, letterSpacing: 0.4)),
        ),
        icon: Icon(icon, size: 16),
        label: Text(label),
      ),
    );
  }
}

/// 立体书架的尺寸和每本书的摆法。
///
/// 滑动手感和卷册页（`VolumesPage`）一样，区别在摆法：卷册页是一叠书，后面的卷压在当前卷底下；
/// 这里是一架子的书，书和书之间留缝、左右各露出半本，两侧的书朝中间微微转过来。
abstract final class Shelf3DLayout {
  /// 封面下面那一块（位置指示、书名、进度、按钮）的高度。固定，切书时上下都不动。
  static double infoHeight(double textScale) => 66 + 86 * textScale;

  /// 封面上下给阴影留的空间
  static const _stagePad = 44.0;

  /// 封面宽度：按可用高度尽量放大，但不超过屏宽的 62%，左右还要各露出一截。
  static double coverWidth(double width, double stageHeight) =>
      math.min(math.min((stageHeight - _stagePad) * kCoverAspect, width * 0.62), 340.0).clamp(96.0, 340.0);

  /// 放封面的那一层的高度：封面加上下阴影
  static double stageHeight(double coverWidth) => coverWidth / kCoverAspect + _stagePad;

  /// 相邻两本书中心的距离：中间那本的一半 + 旁边那本（缩小、转过）的一半 + 一道缝
  static double step(double coverWidth) => coverWidth * 0.95;

  /// 离中间 [d] 本（可以是小数，滑动途中）的那本书：往旁边挪多少、缩多少、转多少、压多暗、多透明。
  static ({double dx, double scale, double angle, double shade, double opacity}) pose(double d, double coverWidth) {
    final a = d.abs();
    final near = math.min(a, 1.0);
    final far = math.max(a - 1, 0.0);
    return (
      // 第一本错开一整个身位，再往后的挨得紧一点（宽屏上能看到两三本）
      dx: d.sign * (step(coverWidth) * near + coverWidth * 0.42 * far),
      scale: 1 - 0.18 * near - 0.06 * math.min(far, 2.0),
      // 约 20°，右边的书向左转、左边的向右转，朝着中间
      angle: -d.clamp(-1.0, 1.0) * 0.34,
      shade: math.min(a, 1.5) * 0.22,
      opacity: (2.4 - a).clamp(0.0, 1.0),
    );
  }

  /// 根据舞台相对中心的横坐标 [localDx]，从前到后精确命中对应的可见封面。
  static int? hitTest({
    required double localDx,
    required double page,
    required int count,
    required double coverWidth,
  }) {
    if (count <= 0) return null;
    final lo = math.max(0, page.floor() - 2);
    final hi = math.min(count - 1, page.ceil() + 2);
    final order = [for (var i = lo; i <= hi; i++) i]..sort((a, b) => (a - page).abs().compareTo((b - page).abs()));
    for (final i in order) {
      final p = pose(i - page, coverWidth);
      if (p.opacity <= 0.02) continue;
      final halfW = coverWidth * p.scale * 0.5;
      if ((localDx - p.dx).abs() <= halfW) return i;
    }
    return null;
  }
}

/// 书架的「立体」显示方式：一次看一本，左右滑切书，点中间那本打开卷册页（封面直接飞过去）。
class Shelf3DView extends StatefulWidget {
  const Shelf3DView({
    super.key,
    required this.books,
    this.initialAid,
    this.onFocusChanged,
    required this.selected,
    required this.heroEnabled,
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
  });

  final List<LibBook> books;

  /// 一开始停在哪本（上次停的位置）；找不到就停在第一本
  final String? initialAid;

  /// 停到另一本上时告诉外面，用来记住位置
  final ValueChanged<String>? onFocusChanged;
  final Set<String> selected;

  /// 只有当前标签页开 Hero：保活的相邻标签里同一本书也有这个 tag
  final bool heroEnabled;
  final String Function(LibBook book) coverOf;

  /// 封面右上角的角标（未读数、多选时的勾），没有就返回 null
  final Widget? Function(LibBook book) badgeOf;

  final Listenable Function(LibBook book)? infoChangesOf;

  /// 书名下面那一行：连载状态、读到第几卷、未读几章
  final String Function(LibBook book) subtitleOf;

  /// 下面那个按钮：读过的「继续读」、没读过的「开始读」，[cid] 为空时按钮就是打开卷册页
  final ({String label, String? cid}) Function(LibBook book) actionOf;
  final void Function(LibBook book) onOpen;
  final void Function(LibBook book, String cid) onRead;
  final void Function(LibBook book) onToggleSelect;
  final Widget Function(LibBook book)? menuButtonOf;
  final void Function(LibBook book, Offset position)? onContextMenu;

  @override
  State<Shelf3DView> createState() => _Shelf3DViewState();
}

/// 等幅滚轮每隔一段时间可再翻一本，触控板递减的惯性尾音仍只翻一次。
class ShelfWheel {
  Duration? _lastEvent, _lastStep;
  double _accum = 0, _lastDelta = 0;
  bool _locked = false;

  int step(PointerSignalEvent event) {
    if (event is PointerScrollInertiaCancelEvent) _lastEvent = null;
    if (event is! PointerScrollEvent) return 0;
    final scroll = event.scrollDelta;
    final delta = scroll.dx.abs() > scroll.dy.abs() ? scroll.dx : scroll.dy;
    if (delta == 0) return 0;
    final now = event.timeStamp == Duration.zero ? SchedulerBinding.instance.currentSystemFrameTimeStamp : event.timeStamp;
    final gap = _lastEvent == null || now - _lastEvent! > const Duration(milliseconds: 140);
    final reversed = delta.sign != _lastDelta.sign;
    final previous = _lastDelta.abs();
    _lastEvent = now;
    _lastDelta = delta;
    if (gap || reversed) {
      _accum = 0;
      _locked = false;
    }
    if (_locked) {
      final sustained = delta.abs() == previous || (delta.abs() > previous * 1.8 && delta.abs() >= 12);
      if (!sustained || now - _lastStep! < const Duration(milliseconds: 240)) return 0;
      _locked = false;
    }
    _accum += delta;
    if (_accum.abs() < 18 || (!reversed && _lastStep != null && now - _lastStep! < const Duration(milliseconds: 220))) return 0;
    _lastStep = now;
    _locked = true;
    _accum = 0;
    return delta.sign.toInt();
  }
}

/// 舞台中多本书绘制顺序随帧改变，按书和解码尺寸复用每本书的静态 child。
class ShelfCoverFaces {
  final _faces = <(LibBook, Size), Widget>{};

  void clear() => _faces.clear();

  Widget of(LibBook book, Size size, String Function(LibBook) coverOf) {
    final key = (book, size);
    final hit = _faces[key];
    if (hit != null) return hit;
    if (_faces.length >= 8) _faces.remove(_faces.keys.first);
    return _faces[key] = Consumer(builder: (context, ref, _) {
      ref.watch(volumeChangeForProvider(book.aid));
      ref.watch(shelfBookDataProvider(book.aid).select((s) => s.catalogue));
      return _coverBody(context, coverOf(book), size);
    });
  }
}

/// 舞台只缓存订阅者，角标从无到有也能单独更新。
Widget shelfBookBadge(LibBook book, Widget? Function(LibBook) badgeOf) => Consumer(builder: (context, ref, _) {
  ref.watch(shelfBookDataProvider(book.aid));
  return badgeOf(book) ?? const SizedBox.shrink();
});

Widget _coverBody(BuildContext context, String url, Size? size) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  final backing = (url.isEmpty ? null : savedCoverColor(url)) ?? (dark ? const Color(0xFF2A2927) : const Color(0xFFEAE4D8));
  return CoverImage(url, decodeSize: size, framed: false, backgroundColor: backing);
}

class _Shelf3DViewState extends State<Shelf3DView> with SingleTickerProviderStateMixin {
  int _cur = 0;
  int _dir = 1;
  PageController? _pc;
  double _fraction = 0;
  final _focus = FocusNode(debugLabel: 'shelf-3d');
  final _stageKey = GlobalKey();
  final _wheel = ShelfWheel();
  final _faces = ShelfCoverFaces();
  double _lastCoverWidth = 0;
  double _coverW = 240;
  final _precached = ImagePrecacheWindow();
  int _lastPrecachedCur = -1;

  // 桌面端鼠标微交互：中央封面 3D 视差倾转 + 相邻封面悬停抬升（空闲时自动停帧，不耗电也不阻塞测试）
  late final Ticker _ticker = createTicker(_onTick);
  final _motion = ValueNotifier<int>(0);
  Duration _lastTick = Duration.zero;
  double _tiltX = 0, _tiltY = 0;
  double _targetTiltX = 0, _targetTiltY = 0;
  int? _hoveredIndex;
  final _lifts = <int, double>{};
  bool _reduceMotion = false;
  bool _pointerOverBook = false;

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

  void _onStageHover(PointerHoverEvent e, double stageW, double stageH, double coverW, double coverH) {
    if (e.kind != PointerDeviceKind.mouse) return;
    final dx = e.localPosition.dx - stageW / 2;
    final dy = e.localPosition.dy - stageH / 2;
    final p = _page;
    final inVert = dy.abs() <= coverH * 0.56;
    final hit = inVert ? Shelf3DLayout.hitTest(localDx: dx, page: p, count: widget.books.length, coverWidth: coverW) : null;
    final overBook = hit != null;
    if (overBook != _pointerOverBook) setState(() => _pointerOverBook = overBook);

    if (_reduceMotion) return;
    final settled = (p - _cur).abs() < 0.3;
    final onCover = settled && hit == _cur && dx.abs() <= coverW * 0.55 && dy.abs() <= coverH * 0.55;
    final nextHover = (!onCover && hit != null && (hit - p).abs() > 0.5) ? hit : null;
    if (onCover) {
      _targetTiltY = -(dx / (coverW * 0.55)).clamp(-1.0, 1.0) * 0.105; // 约 ±6°
      _targetTiltX = (dy / (coverH * 0.55)).clamp(-1.0, 1.0) * 0.075; // 约 ±4.3°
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
    final settled = (_page - _cur).abs() < 0.3;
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

    final p = _page;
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
    if (!mounted || widget.books.isEmpty || _lastCoverWidth <= 0 || center != _cur || !widget.heroEnabled) return;
    _lastPrecachedCur = center;
    final size = Size(_lastCoverWidth, _lastCoverWidth / kCoverAspect);
    final urls = <String>{};
    for (var d = 1; d <= 2; d++) {
      for (final idx in [center + d, center - d]) {
        if (idx < 0 || idx >= widget.books.length) continue;
        final url = widget.coverOf(widget.books[idx]);
        if (url.isNotEmpty) urls.add(url);
      }
    }
    _precached.replace({for (final url in urls) url: (active) => NetImage.precache(context, url, size, active: active)});
  }

  @override
  void initState() {
    super.initState();
    _cur = math.max(0, widget.books.indexWhere((b) => b.aid == widget.initialAid));
  }

  /// 一页的宽度要等于两本书中心的距离，手指拖多远书就走多远。屏宽变了（转屏、拖窗口）就换一个，停在同一本。
  PageController _controller(double fraction) {
    if (_pc != null && (fraction - _fraction).abs() < 0.005) return _pc!;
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
  void didUpdateWidget(Shelf3DView old) {
    super.didUpdateWidget(old);
    if (old.coverOf != widget.coverOf || old.heroEnabled != widget.heroEnabled) _faces.clear();
    if (!widget.heroEnabled || widget.books.isEmpty) {
      _precached.clear();
      _lastPrecachedCur = -1;
    }
    // 换了排序、筛选、加减了书：停在原来那本上；那本没了就停在原来的位置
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
    _precached.clear();
    _ticker.dispose();
    _motion.dispose();
    _pc?.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _go(int i) {
    final pc = _pc;
    if (pc == null || !pc.hasClients) return;
    final target = i.clamp(0, widget.books.length - 1);
    if (target == _cur) return;
    _dir = target > _cur ? 1 : -1;
    if (_reduceMotion) {
      pc.jumpToPage(target);
      return;
    }
    pc.animateToPage(
      target,
      duration: Duration(milliseconds: math.min(260 + 40 * (target - _cur).abs(), 600)),
      curve: AppMotion.curve,
    );
  }

  void _tap(int i) {
    _focus.requestFocus(); // Mac 上点过一下之后方向键就能切书
    final book = widget.books[i];
    if (widget.selected.isNotEmpty || HardwareKeyboard.instance.isMetaPressed) {
      widget.onToggleSelect(book);
    } else if (i == _cur) {
      widget.onOpen(book);
    } else {
      _go(i);
    }
  }

  int? _hitAtGlobal(Offset globalPos) {
    final box = _stageKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return null;
    final local = box.globalToLocal(globalPos);
    return Shelf3DLayout.hitTest(localDx: local.dx - box.size.width / 2, page: _page, count: widget.books.length, coverWidth: _coverW);
  }

  void _onTapGlobal(Offset globalPos) {
    final i = _hitAtGlobal(globalPos);
    if (i != null) _tap(i);
  }

  void _onSecondaryTap(TapUpDetails event) {
    final position = event.globalPosition;
    final i = _hitAtGlobal(position);
    if (i == null) return;
    final menu = widget.onContextMenu;
    if (menu == null || widget.selected.isNotEmpty) {
      _onSelectGlobal(position);
    } else {
      menu(widget.books[i], position);
    }
  }

  void _onSelectGlobal(Offset globalPos) {
    final i = _hitAtGlobal(globalPos);
    if (i != null) widget.onToggleSelect(widget.books[i]);
  }

  void _onWheel(PointerSignalEvent e) {
    final step = _wheel.step(e);
    if (step != 0) _go(_cur + step);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (!node.hasPrimaryFocus || (e is! KeyDownEvent && e is! KeyRepeatEvent)) return KeyEventResult.ignored;
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight) {
      _go(_cur + 1);
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      _go(_cur - 1);
    } else if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      _tap(_cur);
    } else {
      return KeyEventResult.ignored;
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
    final textScale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.4);
    return LayoutBuilder(
      builder: (context, c) {
        final infoH = Shelf3DLayout.infoHeight(textScale);
        final height = c.maxHeight.isFinite ? c.maxHeight : 640.0;
        final w = Shelf3DLayout.coverWidth(c.maxWidth, math.max(200.0, height - infoH));
        _coverW = w;
        // 封面按宽度定下来以后，多出来的高度上下平分（整组居中），不全堆在最下面
        final stageH = Shelf3DLayout.stageHeight(w);
        final canScroll = stageH + infoH > height + 1;
        final pc = _controller((Shelf3DLayout.step(w) / c.maxWidth).clamp(0.15, 0.95));
        final cur = _cur.clamp(0, books.length - 1);
        final infoChanges = widget.infoChangesOf?.call(books[cur]);
        Widget info() => _info(books[cur], cur, textScale);
        final widthChanged = (_lastCoverWidth - w).abs() > 8;
        if (widthChanged) {
          _lastCoverWidth = w;
          _precached.clear();
        }
        if (widthChanged || _lastPrecachedCur != cur) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _precacheAround(cur);
          });
        }
        return Focus(
          autofocus: true,
          focusNode: _focus,
          onKeyEvent: _onKey,
          child: Listener(
            onPointerSignal: _onWheel,
            child: SingleChildScrollView(
              // 正常高度恰好一屏不拦截外层下拉刷新；矮窗/横屏超屏时允许滚动以免裁切底部主按钮
              physics: canScroll ? const ClampingScrollPhysics() : const NeverScrollableScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: height),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(key: const ValueKey('shelf-3d-stage'), height: stageH, child: _stage(pc, w, c.maxWidth, stageH)),
                    SizedBox(
                      key: const ValueKey('shelf-3d-info'),
                      height: infoH,
                      child: infoChanges == null ? info() : ListenableBuilder(listenable: infoChanges, builder: (_, _) => info()),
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

  Widget _stage(PageController pc, double w, double stageW, double stageH) {
    final books = widget.books;
    final cur = _cur.clamp(0, books.length - 1);
    final h = w / kCoverAspect;
    final persp = 1 / (w * 3.2);
    final badges = <String, Widget>{};
    Widget badgeFor(LibBook book) => badges.putIfAbsent(book.aid, () => shelfBookBadge(book, widget.badgeOf));
    // 裁掉左右伸出去的书：TabBarView 切标签时不画到相邻标签上。上下不裁，封面的影子要完整
    return MouseRegion(
      cursor: _pointerOverBook ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onHover: (e) => _onStageHover(e, stageW, stageH, w, h),
      onExit: (_) => _resetPointerMotion(),
      child: ClipRect(
        key: _stageKey,
        clipper: const ShelfSidesClipper(),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTapUp: (d) => _onTapGlobal(d.globalPosition),
          onLongPressStart: (d) => _onSelectGlobal(d.globalPosition),
          onSecondaryTapUp: _onSecondaryTap,
          child: Stack(
            alignment: Alignment.center,
            children: [
              ExcludeSemantics(
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: Listenable.merge([pc, _motion]),
                    child: _faces.of(books[cur], Size(w, h), widget.coverOf),
                    builder: (context, current) {
                      final p = _page;
                      final shown = [for (var i = math.max(0, p.floor() - 2); i <= math.min(books.length - 1, p.ceil() + 2); i++) i]
                        ..sort((a, b) => (b - p).abs().compareTo((a - p).abs())); // 远的先画，近的压在上面
                      return Stack(
                        alignment: Alignment.center,
                        clipBehavior: Clip.none,
                        children: [
                          for (final i in shown)
                            if (Shelf3DLayout.pose(i - p, w).opacity > 0.01)
                              _book(i, i - p, w, h, persp, badgeFor(books[i]), i == cur ? current! : _faces.of(books[i], Size(w, h), widget.coverOf)),
                        ],
                      );
                    },
                  ),
                ),
              ),
              PageView.builder(
                key: ObjectKey(pc),
                controller: pc,
                itemCount: books.length,
                // 不用 PageView 自带的一次一页：快速一甩能划过好几本，停下时再对齐到某一本
                pageSnapping: false,
                physics: const ShelfFlingSnapPhysics(),
                onPageChanged: (i) {
                  HapticFeedback.selectionClick(); // 每划过一本轻震一下
                  setState(() {
                    if (i != _cur) _dir = i > _cur ? 1 : -1;
                    _cur = i;
                  });
                  if (_lifts.isNotEmpty || _tiltX != 0 || _tiltY != 0) _ensureTicking();
                  widget.onFocusChanged?.call(books[i].aid);
                  _precacheAround(i);
                },
                itemBuilder: (context, i) => Semantics(
                  button: true,
                  selected: widget.selected.contains(books[i].aid),
                  label: books[i].shown,
                  hint: hz(context, i == _cur ? '点击打开分卷，长按多选' : '点击切换到这本书'),
                  onTap: () => _tap(i),
                  onLongPress: () => widget.onToggleSelect(books[i]),
                  child: SizedBox.expand(key: ValueKey('shelf-3d-hit-${books[i].aid}')),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _book(int i, double d, double w, double h, double persp, Widget? badge, Widget body) {
    final book = widget.books[i];
    final pose = Shelf3DLayout.pose(d, w);
    final front = i == _cur;
    final lift = _reduceMotion ? 0.0 : (_lifts[i] ?? 0.0);
    final t = (1 - d.abs()).clamp(0.0, 1.0);
    final frontWeight = t * t * (3 - 2 * t);
    final tiltX = _reduceMotion ? 0.0 : _tiltX * frontWeight;
    final tiltY = _reduceMotion ? 0.0 : _tiltY * frontWeight;
    final effShade = pose.shade * (1 - lift * 0.35);
    final cover = HeroMode(
      enabled: front && widget.heroEnabled,
      child: Hero(
        tag: 'vols:${book.aid}',
        flightShuttleBuilder: volumeHeroShuttle,
        child: ShelfCoverCard(
          body: body,
          shade: effShade,
          selected: widget.selected.contains(book.aid),
          shadowOpacity: 0.55 + 0.45 * (1 - math.min(d.abs(), 1.0)),
        ),
      ),
    );
    final matrix = Matrix4.identity()..setEntry(3, 2, persp);
    if (tiltX != 0) matrix.rotateX(tiltX);
    matrix.rotateY(pose.angle + tiltY);
    final card = Transform.translate(
      offset: Offset(pose.dx, -lift * h * 0.045),
      child: Transform(
        alignment: Alignment.center,
        transform: matrix,
        child: Transform.scale(
          scale: pose.scale * (1 + lift * 0.02),
          child: SizedBox(
            width: w,
            height: h,
            child: Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                cover,
                if (badge != null) Positioned(top: 8, right: 8, child: badge),
              ],
            ),
          ),
        ),
      ),
    );
    return Opacity(key: ValueKey(book.aid), opacity: pose.opacity, child: card);
  }

  Widget _info(LibBook book, int cur, double textScale) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final n = widget.books.length;
    final selecting = widget.selected.isNotEmpty;
    final selected = widget.selected.contains(book.aid);
    final action = widget.actionOf(book);
    // 按钮一直在：多选时是选中 / 取消，平时是继续读 / 开始读 / 打开。保持同一节点避免快滑反复重挂 Semantics 节点
    final Widget button = selecting
        ? ShelfActionButton(
            active: selected,
            onPressed: () => widget.onToggleSelect(book),
            icon: selected ? Icons.check_circle_outline : Icons.radio_button_unchecked,
            label: selected ? '已选中' : '选中',
          )
        : ShelfActionButton(
            onPressed: () => action.cid == null ? widget.onOpen(book) : widget.onRead(book, action.cid!),
            icon: action.cid == null ? Icons.auto_stories_outlined : Icons.play_arrow_rounded,
            label: action.label,
          );
    final subtitle = widget.subtitleOf(book);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        children: [
          SizedBox(
            height: 24,
            child: Center(
              child: n > 1 ? ShelfPageIndicator(index: cur, count: n, onPick: (i) => _pc?.jumpToPage(i), onTapDot: _go) : null,
            ),
          ),
          const SizedBox(height: 12),
          // 书名只占一行：长短不一的书名不会把下面的字顶上顶下，原地轻淡入切换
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
                style: theme.textTheme.titleLarge?.copyWith(fontSize: 19, fontWeight: FontWeight.w600, letterSpacing: 0.2, height: 1.3),
              ),
            ),
          ),
          const SizedBox(height: 4),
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
          const SizedBox(height: 14),
          SizedBox(
            height: 40 * textScale,
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              button,
              if (!selecting && widget.menuButtonOf != null) ...[const SizedBox(width: 6), widget.menuButtonOf!(book)],
            ]),
          ),
        ],
      ),
    );
  }
}

/// 立体和书脊模式共用书身。压暗和选中层放在静态封面外面，随旋转独立更新。
class ShelfCoverCard extends StatelessWidget {
  const ShelfCoverCard({
    super.key,
    this.url = '',
    this.body,
    required this.shade,
    required this.selected,
    required this.shadowOpacity,
    this.decodeSize,
    this.join = BookJoin.none,
  });

  final String url;
  final Widget? body;
  final double shade;
  final bool selected;
  final double shadowOpacity;
  final Size? decodeSize;
  final BookJoin join;

  @override
  Widget build(BuildContext context) {
    final radius = join.corners(BookCoverFrame.corner);
    return Stack(
      fit: StackFit.expand,
      children: [
        BookCoverFrame(
          join: join,
          shadowOpacity: shadowOpacity,
          child: body ?? _coverBody(context, url, decodeSize),
        ),
        if (shade > 0.005)
          DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: radius,
              color: Colors.black.withValues(alpha: shade),
            ),
          ),
        ShelfSelectionOutline(selected: selected, radius: radius, join: join),
      ],
    );
  }
}

/// 选中状态淡入淡出，边框形状跟随当帧的书壳，避免翻动时内边框残留。
class ShelfSelectionOutline extends StatelessWidget {
  const ShelfSelectionOutline({super.key, required this.selected, required this.radius, required this.join, this.width = 3});

  final bool selected;
  final BorderRadius radius;
  final BookJoin join;
  final double width;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: AnimatedOpacity(
      opacity: selected ? 1 : 0,
      duration: AppMotion.dur(context, AppMotion.fast),
      curve: AppMotion.curve,
      child: DecoratedBox(
        decoration: BoxDecoration(borderRadius: radius, border: join.outline(Theme.of(context).colorScheme.primary, width)),
      ),
    ),
  );
}

/// 第几本：书少（≤ 9 本）用一排可点击的小圆点，当前那颗拉长；书多用细滑块，可以拖着快速找书。
class ShelfPageIndicator extends StatelessWidget {
  const ShelfPageIndicator({
    super.key,
    required this.index,
    required this.count,
    required this.onPick,
    required this.onTapDot,
    this.keyPrefix = 'shelf-3d',
    this.activeColor,
  });

  final int index;
  final int count;
  final ValueChanged<int> onPick;
  final ValueChanged<int> onTapDot;
  final String keyPrefix;
  final Color? activeColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (count <= 9) {
      return Row(
        key: ValueKey('$keyPrefix-dots'),
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < count; i++)
            Semantics(
              button: true,
              selected: i == index,
              label: hz(context, '第 ${i + 1} 本'),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  key: ValueKey('$keyPrefix-dot-$i'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onTapDot(i),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 9),
                    child: AnimatedContainer(
                      duration: AppMotion.dur(context, AppMotion.fast),
                      curve: AppMotion.snappy,
                      width: i == index ? 16 : 5,
                      height: 4.5,
                      decoration: BoxDecoration(
                        color: i == index ? activeColor ?? scheme.onSurface.withValues(alpha: 0.75) : scheme.onSurface.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    }
    return LayoutBuilder(builder: (context, bounds) => _slider(context, math.min(340, bounds.maxWidth)));
  }

  Widget _slider(BuildContext context, double width) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    const gap = 6.0;
    return SizedBox(
      width: width,
      child: Row(
        children: [
          Expanded(
            child: ExcludeFocus(
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: activeColor ?? scheme.onSurface.withValues(alpha: 0.62),
                  inactiveTrackColor: scheme.onSurface.withValues(alpha: 0.12),
                  thumbColor: activeColor ?? scheme.onSurface.withValues(alpha: 0.82),
                  trackHeight: 1.5,
                  tickMarkShape: SliderTickMarkShape.noTickMark,
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 4.5, elevation: 0, pressedElevation: 0),
                  overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                ),
                child: Slider(
                  key: ValueKey('$keyPrefix-slider'),
                  value: index.toDouble(),
                  max: count - 1.0,
                  divisions: count - 1,
                  label: hz(context, '第 ${index + 1} 本'),
                  onChanged: (x) => onPick(x.round()),
                ),
              ),
            ),
          ),
          const SizedBox(width: gap),
          // 窄屏大字号时仅缩小页码，保留滑块的最小可拖动宽度。
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: math.max(0, width - gap - kMinInteractiveDimension)),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                '${index + 1} / $count',
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 11.5,
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
                  letterSpacing: 0.3,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 只裁左右两边
class ShelfSidesClipper extends CustomClipper<Rect> {
  const ShelfSidesClipper();

  @override
  Rect getClip(Size size) => Rect.fromLTRB(0, -size.height, size.width, size.height * 2);

  @override
  bool shouldReclip(ShelfSidesClipper oldClipper) => false;
}

/// 甩得越快划过的书越多，松手后停在离惯性终点最近的那本上。
///
/// 轻轻一拨（够得上甩的速度）至少走一本；慢慢拖完松手，回到离得最近的那本。
class ShelfFlingSnapPhysics extends ScrollPhysics {
  const ShelfFlingSnapPhysics({this.spineGlide = false, super.parent});

  /// 书脊模式保留轻拨定位，快速甩动最多再前进四本。
  final bool spineGlide;

  /// 甩出去的速度 × 这个秒数 ≈ 惯性能走的距离
  static const _glide = 0.32;

  @override
  ShelfFlingSnapPhysics applyTo(ScrollPhysics? ancestor) => ShelfFlingSnapPhysics(spineGlide: spineGlide, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(ScrollMetrics position, double velocity) {
    if (position.outOfRange || position is! PageMetrics) return super.createBallisticSimulation(position, velocity);
    final page = position.viewportDimension * position.viewportFraction;
    if (page <= 0) return super.createBallisticSimulation(position, velocity);
    final now = position.pixels / page;
    double target;
    if (velocity.abs() < minFlingVelocity) {
      target = now.roundToDouble();
    } else {
      final glideSeconds = spineGlide ? 0.18 : _glide;
      target = (now + velocity * glideSeconds / page).roundToDouble();
      if (spineGlide) target = target.clamp(now.ceilToDouble() - 4, now.floorToDouble() + 4);
      // 一拨至少走一本
      if (velocity > 0 && target <= now) target = now.floorToDouble() + 1;
      if (velocity < 0 && target >= now) target = now.ceilToDouble() - 1;
    }
    final to = (target * page).clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((to - position.pixels).abs() < toleranceFor(position).distance) return null;
    // 最后一小段也要看得清封面转出，避免高速甩动把吸附动画压缩到几帧。
    final speedLimit = (to - position.pixels).abs() * 8;
    return _GlideSimulation(from: position.pixels, to: to, velocity: spineGlide ? velocity.clamp(-speedLimit, speedLimit) : velocity, tolerance: toleranceFor(position));
  }
}

/// 从当前位置指数减速滑到 [to]：开头的速度尽量接上手指松开时的速度，不会冲过头再弹回来。
class _GlideSimulation extends Simulation {
  _GlideSimulation({required double from, required this.to, required double velocity, super.tolerance}) : _gap = to - from {
    // 速度方向和要走的方向一致时，用松手速度算衰减快慢；反方向（拖过一半又往回）就用默认的
    final k = velocity * _gap > 0 ? velocity / _gap : 10.0;
    _k = k.clamp(6.0, 40.0);
  }

  final double to;
  final double _gap;
  late final double _k;

  @override
  double x(double time) => to - _gap * math.exp(-_k * time);

  @override
  double dx(double time) => _k * _gap * math.exp(-_k * time);

  @override
  bool isDone(double time) => (_gap * math.exp(-_k * time)).abs() < tolerance.distance;
}
