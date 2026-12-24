import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ark_novel/next/reader/page_curl.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

Future<Uint8List> _pixels(WidgetTester t, GlobalKey key) async {
  final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(key));
  return (await t.runAsync(() async {
    final image = await boundary.toImage();
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    return data!.buffer.asUint8List();
  }))!;
}

void main() {
  Future<PageCurlController> open(WidgetTester t, List<int> turns, {bool dual = false, bool cover = false, bool reduced = false}) async {
    final controller = PageCurlController();
    await t.pumpWidget(MaterialApp(home: MediaQuery(
      data: MediaQueryData(disableAnimations: reduced),
      child: PageCurl(
        controller: controller, pageCount: 6, initialIndex: 2, dual: dual, cover: cover, background: Colors.white,
        onIndexChanged: turns.add,
        pageBuilder: (_, i, _) => ColoredBox(color: Colors.primaries[i], child: Center(child: Text('第 $i 页'))),
      ),
    )));
    return controller;
  }

  for (final dual in [false, true]) {
    for (final cover in [false, true]) {
      final mode = '${dual ? "双页" : "单页"}${cover ? "覆盖" : "仿真"}';
      testWidgets('$mode 反向拖动直接接住当前帧，拉回前不写入临时进度', (t) async {
        final turns = <int>[];
        final controller = await open(t, turns, dual: dual, cover: cover);
        controller.next();
        await t.pump();
        await t.pump(const Duration(milliseconds: 110));
        final drag = await t.startGesture(const Offset(220, 180));
        await drag.moveBy(const Offset(36, 0));
        await t.pump();
        expect(turns, isEmpty);
        await drag.moveBy(const Offset(360, 0));
        await drag.up();
        await t.pumpAndSettle();
        expect(turns, isEmpty);
        expect(find.text('第 2 页'), findsOneWidget);
      });

      testWidgets('$mode 来回拖动、取消和连续按键一一对应', (t) async {
        final turns = <int>[];
        final controller = await open(t, turns, dual: dual, cover: cover);
        final drag = await t.startGesture(const Offset(48, 450));
        await drag.moveBy(const Offset(90, 0));
        await drag.moveBy(const Offset(210, -60));
        await t.pump();
        if (!cover) expect(find.byType(SnapshotWidget), findsWidgets);
        await drag.cancel();
        await t.pumpAndSettle();
        expect(turns, isEmpty);
        controller.prev();
        await t.pump();
        await t.pump(const Duration(milliseconds: 80));
        controller.next();
        await t.pumpAndSettle();
        expect(turns, isEmpty);
        controller.next();
        await t.pump();
        await t.pump(const Duration(milliseconds: 80));
        controller.prev();
        controller.prev();
        await t.pumpAndSettle();
        expect(turns, [1]);
        controller.next();
        await t.pumpAndSettle();
        expect(turns, [1, 2]);
        turns.clear();
        controller.next();
        controller.next();
        controller.next();
        await t.pumpAndSettle();
        expect(turns, [3, 4, 5]);
        expect(find.byType(SnapshotWidget), findsNothing);
      });
    }
  }

  for (final dual in [false, true]) {
    for (final dir in [1, -1]) {
      testWidgets('${dual ? "双页" : "单页"}${dir > 0 ? "前翻" : "回翻"}：横向停住后继续上拉，卷边仍跟手', (t) async {
        final key = GlobalKey();
        final width = dual ? 1100.0 : 390.0, height = dual ? 780.0 : 844.0;
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(width, height);
        addTearDown(t.view.reset);
        await t.pumpWidget(MaterialApp(home: RepaintBoundary(key: key, child: PageCurl(
          pageCount: 3, initialIndex: 1, dual: dual, background: Colors.white,
          pageBuilder: (_, i, _) => ColoredBox(color: i == 1 ? const Color(0xffff0000) : const Color(0xff0000ff)),
        ))));
        final start = Offset(dir > 0 ? width - 10 : 10, height - 24);
        final drag = await t.startGesture(start);
        await drag.moveBy(Offset(-36.0 * dir, 0));
        await t.pump();
        final x = start.dx - dir * (dual ? 410 : 160);
        Uint8List? last;
        for (final up in [20, 40, 100, 160]) {
          await drag.moveTo(Offset(x, start.dy - up));
          await t.pump();
          final frame = await _pixels(t, key);
          if (last != null) {
            var changed = 0;
            for (var i = 0; i < frame.length; i += 4) {
              if ((frame[i] - last[i]).abs() > 32 || (frame[i + 2] - last[i + 2]).abs() > 32) changed++;
            }
            expect(changed, greaterThan(100), reason: '上移 $up 时纸面应继续改变');
          }
          last = frame;
        }
        if (!dual && dir > 0) {
          // 红色纸面、蓝色底页。只有翻起的白色纸背含有明显的绿色分量。
          bool paper(int x, int y) => last![(390 * y + x) * 4 + 1] > 140;
          expect(paper(228, 668), isTrue, reason: '纸角应跟到触点 (220,660)');
          expect(paper(202, 668), isFalse, reason: '纸角不应甩过手指');
        }
        await drag.cancel();
        await t.pumpAndSettle();
      });
    }
  }

  testWidgets('单页回翻时上一页的纸背从左侧展开，右边的当前页留在原位', (t) async {
    final key = GlobalKey();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(400, 600);
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: RepaintBoundary(key: key, child: PageCurl(
      pageCount: 2, initialIndex: 1, debugT: 0.5, debugDir: -1, debugCorner: 0.5, background: Colors.white,
      pageBuilder: (_, i, _) => ColoredBox(color: i == 0 ? const Color(0xffff0000) : const Color(0xff0000ff)),
    ))));
    final pixels = await _pixels(t, key);
    final row = Uint8List.sublistView(pixels, 300 * 400 * 4, 301 * 400 * 4);
    expect(row[10 * 4], greaterThan(180), reason: '最左边已铺开上一页的红色正面');
    expect(row[140 * 4 + 1], greaterThan(150), reason: '卷边左侧是白色纸背');
    expect(row[340 * 4 + 1], lessThan(20), reason: '右边没有白色纸背');
    expect(row[340 * 4 + 2], greaterThan(180), reason: '右边仍然是蓝色当前页');
  });

  testWidgets('单页从左侧拉回时手指握住卷边，斜拉不会丢开手指', (t) async {
    final key = GlobalKey();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: RepaintBoundary(key: key, child: PageCurl(
      pageCount: 2, initialIndex: 1, background: Colors.white,
      pageBuilder: (_, i, _) => ColoredBox(color: i == 0 ? const Color(0xffff0000) : const Color(0xff0000ff)),
    ))));
    final drag = await t.startGesture(const Offset(10, 820));
    await drag.moveBy(const Offset(36, 0));
    for (final y in [780, 660]) {
      await drag.moveTo(Offset(170, y.toDouble()));
      await t.pump();
      final pixels = await _pixels(t, key);
      expect(pixels[(y * 390 + 162) * 4 + 1], greaterThan(140));
      expect(pixels[(y * 390 + 178) * 4 + 1], lessThan(20));
    }
    await drag.cancel();
    await t.pumpAndSettle();
  });

  testWidgets('点击双页右边中部时先从纸角起翻，不能像整块硬板平移', (t) async {
    final key = GlobalKey();
    final controller = PageCurlController();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 700);
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: RepaintBoundary(key: key, child: PageCurl(
      controller: controller, pageCount: 2, initialIndex: 0, dual: true, background: Colors.white,
      pageBuilder: (_, i, _) => ColoredBox(color: i == 0 ? const Color(0xffff0000) : const Color(0xff0000ff)),
    ))));
    controller.next(anchor: 0.5);
    await t.pump();
    await t.pump(const Duration(milliseconds: 90));
    final frame = await _pixels(t, key);
    expect(frame[(50 * 1000 + 970) * 4], greaterThan(140));
    expect(frame[(650 * 1000 + 970) * 4], lessThan(20));
    await t.pumpAndSettle();
  });

  testWidgets('慢慢拉回大半后停住松手，仿真翻页回到原页', (t) async {
    final turns = <int>[];
    await open(t, turns);
    final drag = await t.startGesture(const Offset(760, 500));
    await drag.moveTo(const Offset(340, 480), timeStamp: const Duration(milliseconds: 300));
    await t.pump();
    await drag.moveTo(const Offset(675, 490), timeStamp: const Duration(milliseconds: 800));
    await t.pump();
    await drag.up(timeStamp: const Duration(milliseconds: 1000));
    await t.pumpAndSettle();
    expect(turns, isEmpty);
  });

  testWidgets('竖屏自动翻到中线时，远端也已开始露出下一页', (t) async {
    final key = GlobalKey();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: RepaintBoundary(key: key, child: PageCurl(
      pageCount: 2, initialIndex: 0, debugT: 0.5, debugCorner: 0.95, background: Colors.white,
      pageBuilder: (_, i, _) => ColoredBox(color: i == 0 ? const Color(0xffff0000) : const Color(0xff0000ff)),
    ))));
    final frame = await _pixels(t, key);
    expect(frame[(50 * 390 + 360) * 4 + 2], greaterThan(150));
  });

  testWidgets('从侧边中部斜拉时触点附近同步卷起，不能只掀起远处的角', (t) async {
    final key = GlobalKey();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: RepaintBoundary(key: key, child: PageCurl(
      pageCount: 2, initialIndex: 0, background: Colors.white,
      pageBuilder: (_, i, _) => ColoredBox(color: i == 0 ? const Color(0xffff0000) : const Color(0xff0000ff)),
    ))));
    final drag = await t.startGesture(const Offset(370, 422));
    await drag.moveTo(const Offset(335, 422));
    await drag.moveTo(const Offset(305, 405));
    await t.pump();
    final frame = await _pixels(t, key);
    expect(frame[(405 * 390 + 382) * 4 + 2], greaterThan(150));
    await drag.cancel();
    await t.pumpAndSettle();
  });

  testWidgets('双页从右下角起翻，上沿仍贴住底页，中缝左边保持原页', (t) async {
    final key = GlobalKey();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1100, 780);
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: RepaintBoundary(key: key, child: PageCurl(
      pageCount: 2, initialIndex: 0, debugT: 0.16, debugCorner: 0.95, dual: true, background: Colors.white,
      pageBuilder: (_, i, _) => ColoredBox(color: i == 0 ? const Color(0xffff0000) : const Color(0xff0000ff)),
    ))));
    final pixels = await _pixels(t, key);
    bool original(int x, int y) => pixels[(1100 * y + x) * 4] > 128;
    expect(original(1070, 60), isTrue);
    expect(original(1070, 720), isFalse);
    expect(original(548, 720), isTrue);
  });

  testWidgets('白纸卷边的投影不会在弧顶两端叠成黑刺', (t) async {
    final key = GlobalKey();
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(760, 482);
    addTearDown(t.view.reset);
    for (final dual in [false, true]) {
      for (final anchor in [0.02, 0.98]) {
        await t.pumpWidget(MaterialApp(home: RepaintBoundary(key: key, child: PageCurl(
          pageCount: 2, initialIndex: 0, debugT: 0.55, debugCorner: anchor, dual: dual, background: Colors.white,
          pageBuilder: (_, _, _) => const ColoredBox(color: Colors.white),
        ))));
        final pixels = await _pixels(t, key);
        final darkest = pixels.reduce((a, b) => a < b ? a : b);
        expect(darkest, inInclusiveRange(140, 240), reason: '白纸应有柔和投影，不能出现深色像素');
      }
    }
  });

  testWidgets('减少动态效果仍能左右拖动翻页，不生成过渡快照', (t) async {
    final turns = <int>[];
    final controller = await open(t, turns, reduced: true);
    controller.next();
    await t.pump();
    expect(turns, [3]);
    final drag = await t.startGesture(const Offset(200, 200));
    await drag.moveBy(const Offset(40, 0));
    await drag.moveBy(const Offset(250, 0));
    await t.pump();
    expect(find.byType(SnapshotWidget), findsNothing);
    await drag.up();
    await t.pumpAndSettle();
    expect(turns, [3, 2]);
  });

  testWidgets('双页实绘验证正反面页序，翻回时书脊两侧不会串页', (t) async {
    final key = GlobalKey();
    const red = Color(0xffff0000), green = Color(0xff00ff00), blue = Color(0xff0000ff), yellow = Color(0xffffff00);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(400, 250);
    addTearDown(t.view.reset);
    Future<List<Color>?> sample(int dir, double progress) async {
      await t.pumpWidget(MaterialApp(home: RepaintBoundary(
        key: key,
        child: PageCurl(
          initialIndex: 1, pageCount: 3, dual: true, debugCorner: 0.5, debugDir: dir, debugT: progress,
          background: Colors.white,
          pageBuilder: (_, i, _) => Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(child: ColoredBox(color: i == 1 ? red : blue)),
            Expanded(child: ColoredBox(color: i == 1 ? green : yellow)),
          ]),
        ),
      )));
      final boundary = t.renderObject<RenderRepaintBoundary>(find.byKey(key));
      return t.runAsync(() async {
        final image = await boundary.toImage();
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        image.dispose();
        Color at(int x) {
          final i = (400 * 125 + x) * 4;
          int channel(int c) => bytes.getUint8(i + c) > 127 ? 255 : 0;
          return Color.fromARGB(bytes.getUint8(i + 3), channel(0), channel(1), channel(2));
        }
        return [at(24), at(156), at(244), at(376)];
      });
    }
    for (final dir in [1, -1]) {
      expect(await sample(dir, 0), [red, red, green, green]);
      expect(await sample(dir, 0.2), dir > 0 ? [red, red, green, yellow] : [blue, red, green, green]);
      expect(await sample(dir, 0.8), dir > 0 ? [red, blue, yellow, yellow] : [blue, blue, yellow, green]);
      expect(await sample(dir, 1), [blue, blue, yellow, yellow]);
    }
  });
}
