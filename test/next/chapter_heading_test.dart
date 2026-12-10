import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:ark_novel/next/reader/chapter_heading.dart';
import 'package:ark_novel/next/reader/paginator.dart';
import 'package:ark_novel/next/reader/reader_body.dart';
import 'package:ark_novel/next/reader/reader_sheets.dart';
import 'package:ark_novel/next/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

class _TestPrefs extends ReaderPrefsController {
  @override
  ReaderPrefs build() => const ReaderPrefs();

  @override
  void update(ReaderPrefs next, {bool persist = true}) => state = next;
}

void main() {
  test('只拆有后续章名的章、话、卷及序章等前缀', () {
    for (final (title, number, name) in [
      ('第壹章 奉义务之名', '第壹章', '奉义务之名'), ('第十二话 灯塔来信', '第十二话', '灯塔来信'),
      ('第1章　灯塔', '第1章', '灯塔'), ('第一卷 xxx', '第一卷', 'xxx'), ('第貳話  続き', '第貳話', '続き'),
      ('序章 相遇', '序章', '相遇'), ('终章 再会', '终章', '再会'), ('Prologue The letter', 'Prologue', 'The letter'),
    ]) {
      expect(splitChapterTitle(title), (number, name));
    }
    for (final title in ['', '序章', '终章', '后记', '插图', 'For your eyes only', '第十二章', '  序章　', '第二次 来信', 'Prologues and letters']) {
      expect(splitChapterTitle(title), ('', title));
    }
  });

  for (final (id, preset) in titlePresets.indexed) {
    testWidgets('${preset.$1} 自然高度与分页预留一致', (tester) async {
      const width = 201.0;
      const key = ValueKey('自然高度');
      for (final size in [14.0, 32.0]) {
        for (final title in ['第十二章 灯塔来信', '插图', '后记', 'For your eyes only', '第1章 ${'很长的章名' * 11}']) {
          final prefs = ReaderPrefs(fontSize: size, titleStyle: id, titleTop: 2, titleBottom: 2.6, theme: size == 14 ? 2 : 4);
          final palette = readerPaletteOf(prefs, const ColorScheme.light());
          final body = readerStyle(prefs, palette.fg, family: 'Ahem');
          final predicted = headingHeight(title, body, width, options: prefs.titleOptions);
          await tester.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: SingleChildScrollView(child: Center(
            child: KeyedSubtree(key: key, child: chapterHeading(title, body, width, options: prefs.titleOptions)),
          ))));
          final rect = tester.getRect(find.byKey(key));
          expect(rect.height, closeTo(predicted, .001), reason: '$title / $size');
          expect(rect.height, lessThanOrEqualTo(predicted + .00001));
          expect(PaginateCache.headingHeightCached(title, body, width, options: prefs.titleOptions), predicted);
          for (final widget in find.byType(RichText).evaluate()) {
            final paragraph = widget.renderObject! as RenderParagraph;
            final bounds = paragraph.localToGlobal(Offset.zero) & paragraph.size;
            expect(rect.inflate(.001).contains(bounds.bottomRight), isTrue);
            expect(rect.inflate(.001).contains(bounds.topLeft), isTrue);
          }
          expect(tester.takeException(), isNull);
        }
      }
    });
  }

  testWidgets('覆盖对齐与上下间距在所有预置上生效', (t) async {
    for (final (id, _) in titlePresets.indexed) {
      final body = readerStyle(const ReaderPrefs(), Colors.black, family: 'Ahem');
      const title = '后记';
      final base = ReaderPrefs(titleStyle: id);
      for (final alignment in [1, 2]) {
        final adjusted = base.copyWith(titleAlign: alignment, titleTop: 3, titleBottom: 2);
        Future<Rect> show(ReaderPrefs prefs) async {
          await t.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: Align(alignment: Alignment.topLeft,
              child: chapterHeading(title, body, 300, options: prefs.titleOptions))));
          return t.getRect(find.byType(RichText));
        }
        final old = await show(base);
        final rect = await show(adjusted);
        expect(rect.top - old.top, closeTo(3 * base.fontSize * base.lineHeight, .001));
        // 左锋的竖线为文本保留独立的左内边距，因此强制居中时中心也随之右移。
        if (alignment == 1) {
          expect(rect.left, lessThan(20));
        } else {
          expect(rect.center.dx, closeTo(150 + (id == 3 ? base.fontSize * .75 / 2 : 0), .001));
        }
        final delta = headingHeight(title, body, 300, options: adjusted.titleOptions) - headingHeight(title, body, 300, options: base.titleOptions);
        expect(delta, closeTo(3 * base.fontSize * base.lineHeight + .8 * base.fontSize, .001));
      }
    }
  });

  testWidgets('深浅主题下的双线、竖线、底线和折角均绘制为可见的前景色', (t) async {
    final key = GlobalKey();
    for (final theme in [0, 2, 4]) {
      for (final id in [1, 2, 3, 8]) {
        final prefs = ReaderPrefs(theme: theme, titleStyle: id, titleBottom: 0);
        final palette = readerPaletteOf(prefs, const ColorScheme.light());
        await t.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: Center(child: RepaintBoundary(key: key,
          child: ColoredBox(color: palette.bg, child: chapterHeading('灯塔', readerStyle(prefs, palette.fg), 240, options: prefs.titleOptions))))));
        final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await t.runAsync(() async {
          final image = await boundary.toImage();
          final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
          final y = id == 1 ? image.height - 2 : id == 3 ? 4 : 0;
          final x = id == 3 ? 1 : 5;
          // 最后一条线可能落在两个像素行中间，取相邻两行里与背景差异较大的一行。
          final bg = palette.bg.toARGB32() >> 16 & 255;
          final channel = bytes.getUint8((y * image.width + x) * 4);
          final next = bytes.getUint8(((y + 1) * image.width + x) * 4);
          expect(math.max((channel - bg).abs(), (next - bg).abs()), greaterThan(55), reason: '主题 $theme / 样式 $id');
          image.dispose();
        });
      }
    }
  });

  testWidgets('极长章名仅在样式 1–8 的分页中缩小，默认样式保留原字号与自然高度', (t) async {
    const page = Size(180, 110);
    final title = '第十二章 ${'漫长的灯塔来信' * 16}';
    final body = readerStyle(const ReaderPrefs(), Colors.black, family: 'Ahem');
    for (var id = 0; id < titlePresets.length; id++) {
      final options = ReaderPrefs(titleStyle: id).titleOptions;
      final natural = headingHeight(title, body, page.width, options: options);
      final reserved = PaginateCache.pageHeadingHeight(title, body, page, options);
      expect(natural, greaterThan(page.height));
      expect(reserved, id == 0 ? equals(natural) : lessThan(page.height));
      await t.pumpWidget(Directionality(textDirection: TextDirection.ltr, child: SingleChildScrollView(child: Center(
        child: chapterHeading(title, body, page.width, height: reserved, options: options),
      ))));
      final paragraph = t.renderObject<RenderParagraph>(find.byType(RichText).last);
      final scale = paragraph.localToGlobal(const Offset(1, 0)).dx - paragraph.localToGlobal(Offset.zero).dx;
      expect(scale, id == 0 ? closeTo(1.0, .00001) : lessThan(1.0));
    }
  });

  testWidgets('默认章首与原有章首像素一致，包括晴空旗饰', (tester) async {
    const prefs = ReaderPrefs();
    final body = readerStyle(prefs, Colors.brown, family: 'Ahem');
    const title = 'For your eyes only';
    const width = 243.0;
    final key = GlobalKey();
    Future<void> pump(Widget heading) => tester.pumpWidget(MaterialApp(home: Center(child: RepaintBoundary(key: key,
      child: ColoredBox(color: Colors.white, child: SizedBox(width: width, child: heading))))));
    await pump(const SizedBox());
    final accent = readerHeadingAccent(key.currentContext!, prefs, readerPaletteOf(prefs, const ColorScheme.light()))!;
    for (final decorated in [false, true]) {
      final text = Text(title, style: headingStyle(body).copyWith(color: decorated ? accent.$1 : null), textScaler: TextScaler.noScaling);
      final height = headingHeight(title, body, width);
      await pump(SizedBox(height: height, child: Align(alignment: Alignment.topLeft, child: decorated
        ? Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min,
            children: [text, SizedBox(height: prefs.fontSize * .35), accent.$2(math.min(width * .45, 160))]) : text)));
      final reference = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
      await pump(chapterHeading(title, body, width, height: height, accent: decorated ? accent : null));
      await expectLater(find.byKey(key), matchesReferenceImage(reference));
      reference.dispose();
    }
  });

  testWidgets('标题卡片在窄屏、宽屏均可选，点选后面板保留', (t) async {
    // 排版页的字体选项会读取已导入字体的名称，需要会话存储。
    final dir = Directory.systemTemp.createTempSync('ark_title_presets_test');
    await t.runAsync(() async {
      Hive.init(dir.path);
      await Hive.openBox('session');
    });
    addTearDown(() async {
      await Hive.close();
      dir.deleteSync(recursive: true);
    });
    final store = ProviderContainer(overrides: [readerPrefsProvider.overrideWith(_TestPrefs.new)]);
    addTearDown(store.dispose);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final width in [360.0, 520.0, 1100.0]) {
      t.view.physicalSize = Size(width, 820);
      await t.pumpWidget(UncontrolledProviderScope(container: store, child: MaterialApp(home: Builder(builder: (context) =>
        Scaffold(body: TextButton(onPressed: () => showReaderSettingsSheet(context, initialTab: 1, onTabChanged: (_) {},
          onOpenTtsSettings: () {}, onOpenMoreSettings: () async {}), child: const Text('打开排版')))))));
      await t.tap(find.text('打开排版'));
      await t.pumpAndSettle();
      Future<void> tap(String label) async {
        final match = find.text(label).last;
        await t.ensureVisible(match);
        await t.pumpAndSettle();
        await t.tap(match);
        await t.pumpAndSettle();
      }
      await tap('标题样式');
      for (final id in [5, 8]) {
        await tap(titlePresets[id].$1);
        expect(store.read(readerPrefsProvider).titleStyle, id);
        expect(find.byIcon(Icons.check), findsOneWidget);
        expect(find.text('灯塔来信', findRichText: true), findsNWidgets(8));
      }
      Navigator.of(t.element(find.byIcon(Icons.check))).pop();
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }
  });

  for (final width in [380.0, 1024.0]) {
    testWidgets('分页 ${width.toInt()} 首屏正文底线完整，切样式仍包含原位置', (t) async {
      t.view.physicalSize = Size(width, 620);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final text = List.generate(1200, (i) => '灯$i塔').join();
      final chapter = Chapter(text: text, images: const [], marks: const []);
      final body = readerStyle(const ReaderPrefs(), Colors.black, family: 'Ahem');
      final nav = ReaderNav();
      var anchor = 0;
      Future<void> show(int id) async {
        await t.pumpWidget(MaterialApp(home: PagedBody(chapter: chapter, spanOf: (a, b) => TextSpan(text: text.substring(a, b), style: body),
          style: body, margin: 20, curl: false, dual: true, background: Colors.white, color: Colors.black, nav: nav, startOffset: 0,
          title: '第十二章 ${'长标题' * 10}', titleOptions: ReaderPrefs(titleStyle: id, titleTop: 2).titleOptions,
          onOffset: (value) => anchor = value, onEnd: () {}, onPrev: null, onNext: null, wrap: (w) => w,
          onTapZone: () {}, onMark: (_) {}, hasSelection: () => false)));
        await t.pumpAndSettle();
      }
      for (var id = 0; id < titlePresets.length; id++) {
        await show(id);
        final paragraph = t.renderObject<RenderParagraph>(find.textContaining('灯0塔', findRichText: true).first);
        final (box, _) = PagedBody.lastLayout!;
        expect(box.width, closeTo(paragraph.constraints.maxWidth, .001));
        final length = paragraph.text.toPlainText().length;
        final last = paragraph.getBoxesForSelection(TextSelection(baseOffset: length - 1, extentOffset: length)).last;
        expect(paragraph.localToGlobal(last.toRect().bottomRight).dy, lessThanOrEqualTo(620 - 36 + .01));
      }
      nav.toPage!(3);
      await t.pumpAndSettle();
      expect(anchor, greaterThan(0));
      final original = anchor;
      await show(4);
      expect(find.textContaining(text.substring(original, original + 5), findRichText: true), findsWidgets);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('滚动中切样式仍显示同一行', (t) async {
    final text = List.generate(500, (i) => '第$i段正文').join('\n');
    final chapter = Chapter(text: text, images: const [], marks: const []);
    final body = readerStyle(const ReaderPrefs(), Colors.black, family: 'Ahem');
    Future<void> show(int id) async {
      await t.pumpWidget(MaterialApp(home: ScrollBody(chapter: chapter, spanOf: (a, b) => TextSpan(text: text.substring(a, b), style: body),
        style: body, title: '第十二章 灯塔来信', titleOptions: ReaderPrefs(titleStyle: id, titleTop: id == 0 ? 0 : 2).titleOptions,
        margin: 20, startOffset: 0, onOffset: (_) {}, onEnd: () {}, onNext: null, wrap: (w) => w, onTapZone: () {}, onMark: (_) {}, hasSelection: () => false)));
      await t.pumpAndSettle();
    }
    String firstVisibleLine() {
      for (final element in find.byType(RichText).evaluate()) {
        final paragraph = element.renderObject! as RenderParagraph;
        final string = paragraph.text.toPlainText();
        if (!string.contains('段正文')) continue;
        final pos = paragraph.globalToLocal(const Offset(20, 1));
        if (pos.dy < 0 || pos.dy >= paragraph.size.height) continue;
        final at = paragraph.getPositionForOffset(pos);
        return string.substring(at.offset).split('\n').first;
      }
      throw StateError('首行不可见');
    }
    await show(0);
    await t.drag(find.byType(CustomScrollView), const Offset(0, -420));
    await t.pumpAndSettle();
    final original = firstVisibleLine();
    for (var id = 1; id < titlePresets.length; id++) {
      await show(id);
      expect(firstVisibleLine(), original);
    }
  });
}
