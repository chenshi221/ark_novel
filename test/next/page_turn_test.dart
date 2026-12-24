import 'dart:ui' as ui;

import 'package:ark_novel/next/reader/page_curl.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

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
