import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ark_novel/next/library.dart';
import 'package:ark_novel/next/spine/art.dart';
import 'package:ark_novel/next/spine/design.dart';
import 'package:ark_novel/next/spine/jacket.dart';
import 'package:ark_novel/next/spine/lettering.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

void main() {
  testWidgets('同一本书改显示名后，保留按本地标签选定的图案和已缓存作者', (tester) async {
    final session = await Hive.openBox('session', bytes: Uint8List(0));
    addTearDown(Hive.close);
    await session.putAll({
      'stats:meta': {'42': {'a': '示例作者', 't': '远方'}},
      'bgm_info:42': {'id': 42, 'tg': ['铁道']},
    });
    const book = LibBook(aid: '42', title: '远方', img: '');
    for (final item in [book, book.withName('雪国')]) {
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(home: Scaffold(body: SizedBox(
          width: 38,
          height: 160,
          child: BookSpineJacket(book: item, coverOf: (book) => book.img, volumeCount: 0, unread: false),
        ))),
      ));
      await tester.pumpAndSettle();
      final spine = tester.widget<IllustratedSpine>(find.byType(IllustratedSpine));
      expect(spine.design.motif, SpineMotif.train);
      expect(spine.title, item.shown);
      expect(find.text('示例作者'), findsOneWidget);
      expect(find.text('0卷'), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  test('明确的书名优先于题材，缺书名线索时采用本地标签', () {
    expect(spineDesign(aid: '123', title: '雪国', tags: ['校园']).motif, SpineMotif.snow);
    expect(spineDesign(aid: '123', title: '海邊的燈塔').motif, SpineMotif.lighthouse);
    expect(spineDesign(aid: '123', title: '某本书', tags: ['铁道']).motif, SpineMotif.train);
    expect(spineDesign(aid: '123', title: '某本书', tags: ['魔法']).motif, SpineMotif.magic);
  });

  test('封面改变只换配色，缺图、灰色图和切换明暗时装帧稳定', () {
    const title = '明天再说';
    final fallback = spineDesign(aid: '129', title: title);
    expect(spineDesign(aid: '129', title: title, cover: Colors.grey), fallback);
    final blue = spineDesign(aid: '129', title: title, cover: Colors.blue);
    final red = spineDesign(aid: '129', title: title, cover: Colors.red, dark: true);
    expect(red.motif, fallback.motif);
    expect(blue.motif, fallback.motif);
    expect(blue.paper, isNot(red.paper));
    expect(blue.hue, isNot(red.hue));
  });

  test('暖色封面的雪花仍保留冷色底，题材相同的书也有不同场景', () {
    final winter = spineDesign(aid: '43', title: '雪国', cover: const Color(0xff946347));
    expect(winter.hue, inInclusiveRange(180, 240));
    final school = {
      for (var i = 0; i < 40; i++) spineDesign(aid: '$i', title: '约定', tags: ['校园']).motif,
    };
    expect(school.length, greaterThan(2));
    expect(school, contains(SpineMotif.plane));
  });

  test('用同一色相和书号渲染，图案不同，插画不会占用书名与作者区域', () async {
    const width = 54, height = 320;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    for (final motif in SpineMotif.values) {
      final design = (motif: motif, seed: 123, hue: 219.0, dark: false);
      SpineArt(design, unread: false, indicator: Colors.red).paint(canvas, const Size(width * 1.0, height * 1.0));
      canvas.translate(0, height.toDouble());
    }
    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height * SpineMotif.values.length);
    final data = await image.toByteData();
    image.dispose();
    picture.dispose();
    final pixels = data!.buffer.asUint32List();
    final artwork = <int>{};
    for (final motif in SpineMotif.values) {
      final start = motif.index * height * width;
      final textArea = pixels.getRange(start + width * 33, start + width * 215);
      expect(textArea.toSet(), hasLength(1), reason: motif.name);
      final illustration = pixels.getRange(start + width * 216, start + width * 276);
      expect(illustration.toSet().length, greaterThan(3), reason: motif.name);
      expect(artwork.add(Object.hashAll(illustration)), isTrue, reason: motif.name);
    }
  });

  test('无元数据的书也能分配到全部插画，正文和底部卷标保持对比度', () {
    double contrast(Color a, Color b) {
      final x = a.computeLuminance(), y = b.computeLuminance();
      return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
    }

    final seen = <SpineMotif>{};
    for (var i = 0; i < 600; i++) {
      final design = spineDesign(aid: '$i', title: '', cover: HSLColor.fromAHSL(1, (i * 13) % 360.0, 0.4, 0.4).toColor(), dark: i.isEven);
      seen.add(design.motif);
      expect(contrast(design.ink, design.paper), greaterThanOrEqualTo(4.5));
      expect(contrast(design.accent, design.paper), greaterThanOrEqualTo(4.5));
      expect(contrast(design.base, const Color(0xfffff8ed)), greaterThanOrEqualTo(4.5));
    }
    expect(seen, containsAll(SpineMotif.values));
    expect(seen.length, greaterThanOrEqualTo(36));
  });

  test('标题按字素与英文单词分列，不拆组合字符，预览中的长书名保留完整', () {
    expect(spineTitleColumns('小市民系列'), hasLength(1));
    expect(spineTitleColumns('不时轻声地以俄语遮羞的邻座艾莉同学').map((line) => line.join()), ['不时轻声地以俄语遮羞的', '邻座艾莉同学']);
    expect(spineTitleColumns('Re:从零开始').first.first, 'Re:');
    expect(spineTitleColumns('👩‍🚀').single, ['👩‍🚀']);
    const long = '在那个没有魔法的夏天我和同桌一起找到了消失的第十三座灯塔';
    final columns = spineTitleColumns(long);
    expect(columns, hasLength(3));
    expect(columns.expand((e) => e).join(), long);
    expect(spineTitleColumns('书' * 150).last.last, '⋮');
  });
}
