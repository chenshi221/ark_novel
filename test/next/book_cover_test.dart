import 'dart:ui' as ui;

import 'package:ark_novel/next/shelf_3d.dart';
import 'package:ark_novel/next/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('小封面、网格和大封面都有左侧折痕与右侧纸边，中央画面保持原色', () async {
    for (final width in [32, 46, 110, 260]) {
      final size = Size(width.toDouble(), width * 1.4);
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder)..scale(3);
      canvas.drawColor(const Color(0xFF808080), BlendMode.src);
      BookCoverFrame.binding.paint(canvas, size);
      final picture = recorder.endRecording();
      final image = await picture.toImage(width * 3, (size.height * 3).round());
      final bytes = (await image.toByteData())!.buffer.asUint8List();
      final offset = image.width * (image.height ~/ 2) * 4;
      final row = [for (var x = 0; x < image.width; x++) bytes[offset + x * 4]];
      image.dispose();
      picture.dispose();

      expect(row.take((row.length * .1).ceil()), contains(lessThan(120)));
      expect(row.sublist((row.length * .1).ceil(), (row.length * .96).floor()), everyElement(128));
      expect(row.skip((row.length * .96).floor()), contains(greaterThan(190)));
    }
  });

  testWidgets('网格、列表和立体封面各装帧一次，原图与插图不加装帧', (tester) async {
    var taps = 0;
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              SizedBox(width: 120, child: NovelCard(aid: '1', imageUrl: '', title: '雪国', onTap: () => taps++)),
              const SizedBox(width: 36, height: 50, child: CoverImage('', thumbnail: true)),
              const SizedBox(width: 200, height: 280, child: ShelfCoverCard(url: '', shade: .1, selected: true, shadowOpacity: .75)),
              const SizedBox(width: 100, height: 160, child: NetImage('', full: true, fit: BoxFit.contain)),
            ],
          ),
        ),
      ),
    ));
    final frames = find.byType(BookCoverFrame);
    expect(frames, findsNWidgets(3));
    expect(tester.getSize(frames.at(0)), const Size(120, 160));
    expect(tester.getSize(frames.at(1)), const Size(36, 50));
    expect(tester.getSize(frames.at(2)), const Size(200, 280));
    for (final frame in tester.widgetList<BookCoverFrame>(frames)) {
      expect(find.descendant(of: find.byWidget(frame), matching: find.byType(ClipRRect)), findsOneWidget);
    }
    expect(find.ancestor(of: find.byWidgetPredicate((w) => w is NetImage && w.full), matching: frames), findsNothing);
    await tester.tap(frames.first);
    await tester.pumpAndSettle();
    expect(taps, 1);
  });
}
