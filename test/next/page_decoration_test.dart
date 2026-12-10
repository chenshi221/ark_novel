import 'dart:typed_data';
import 'dart:ui' show BoxHeightStyle;
import 'package:ark_novel/next/reader/reader_body.dart';
import 'package:ark_novel/next/reader/reader_chrome.dart';
import 'package:ark_novel/next/reader/reader_sheets.dart';
import 'package:ark_novel/next/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce/hive.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

const _style = TextStyle(fontSize: 16, height: 1.8, color: Colors.white);
final _chapter = Chapter(text: List.generate(60, (i) => '第$i段\n一段足够长以触发换行的正文内容。' * 2).join('\n'), images: const [], marks: const []);
InlineSpan _span(int start, int end) => TextSpan(text: _chapter.text.substring(start, end), style: _style);

Widget _reader({bool scroll = false, bool dual = false, double spacing = 0, int frame = 0, int rule = 0}) {
  const title = '测试章标题';
  final body = scroll
      ? ScrollBody(
          chapter: _chapter, spanOf: _span, style: _style, margin: 12, title: title, paragraphSpacing: spacing, ruleStyle: rule,
          startOffset: 0, onOffset: (_) {}, onEnd: () {}, onNext: null, wrap: (w) => w, onTapZone: () {}, onMark: (_) {}, hasSelection: () => false,
        )
      : PagedBody(
          chapter: _chapter, spanOf: _span, style: _style, margin: 12, title: title, paragraphSpacing: spacing, ruleStyle: rule, frameStyle: frame,
          dual: dual, curl: false, background: Colors.black, color: Colors.white, startOffset: 0, onOffset: (_) {}, onEnd: () {}, onPrev: null,
          onNext: null, wrap: (w) => w, onTapZone: () {}, onMark: (_) {}, hasSelection: () => false,
          chromeConfig: const ReaderChromeConfig(footerCenter: ReaderChromeField.bookTitle, bookTitle: '中央书名'),
        );
  return MaterialApp(home: Scaffold(backgroundColor: Colors.black, body: body));
}

void main() {
  testWidgets('窄窗页脚三个长字段各占三分之一，中央对齐并省略', (t) async {
    for (final width in [120.0, 540.0]) {
      final title = '这是一段很长的章节名称' * 12;
      await t.pumpWidget(MaterialApp(home: Center(child: SizedBox(width: width, child: ReaderChromeRow(
        leftField: ReaderChromeField.chapterTitle, centerField: ReaderChromeField.bookTitle, rightField: ReaderChromeField.pageOrProgress,
        chapterTitle: title, bookTitle: '中间书名' * 20, pageProgress: '本章进度' * 20, style: _style,
      )))));
      final slots = [title, '中间书名' * 20, '本章进度' * 20].map((s) => find.text(s)).toList();
      final bounds = slots.map(t.getRect).toList();
      expect(bounds[0].right, closeTo(bounds[1].left, 0.01));
      expect(bounds[1].right, closeTo(bounds[2].left, 0.01));
      expect(bounds[1].center.dx, t.getCenter(find.byType(ReaderChromeRow)).dx);
      for (final f in slots) {
        final p = t.renderObject<RenderParagraph>(f);
        expect(p.overflow, TextOverflow.ellipsis);
        expect(p.didExceedMaxLines, isTrue);
      }
    }
  });

  testWidgets('显示页即时应用装饰、滚动时禁用版框，页眉页脚可恢复默认', (t) async {
    await Hive.openBox('session', bytes: Uint8List(0));
    addTearDown(Hive.close);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final prefs = container.read(readerPrefsProvider.notifier);
    prefs.update(const ReaderPrefs(headerCenter: 2, footerCenter: 4));
    await t.pumpWidget(UncontrolledProviderScope(container: container, child: MaterialApp(home: Builder(builder: (context) {
      return TextButton(child: const Text('设置'), onPressed: () => showReaderSettingsSheet(
        context, initialTab: 0, onTabChanged: (_) {}, onOpenTtsSettings: () {}, onOpenMoreSettings: () async {},
      ));
    }))));
    Future<void> tap(String label) async {
      final f = find.text(label);
      await t.ensureVisible(f);
      await t.tap(f);
      await t.pumpAndSettle();
    }
    await tap('设置');
    await tap('双线');
    await tap('点线');
    expect(container.read(readerPrefsProvider).frameStyle, 2);
    expect(container.read(readerPrefsProvider).ruleStyle, 3);
    prefs.update(container.read(readerPrefsProvider).copyWith(mode: 0));
    await t.pumpAndSettle();
    expect(find.text('版框（仅翻页模式）'), findsOneWidget);
    await t.ensureVisible(find.text('单线'));
    expect(find.text('单线').hitTestable(), findsNothing);
    await tap('翻页');
    await tap('页眉与页脚字段');
    expect(find.text('页眉中间'), findsOneWidget);
    expect(find.text('页脚中间'), findsOneWidget);
    await tap('恢复默认');
    expect(container.read(readerPrefsProvider).headerCenter, 0);
    expect(container.read(readerPrefsProvider).footerCenter, 0);
  });

  for (final dual in [false, true]) {
    testWidgets('所有装饰开关保持每页正文首尾和版心尺寸（双页 $dual）', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = Size(dual ? 1000 : 320, 500);
      addTearDown(t.view.reset);
      List<(String, Rect)> pages() => find.byType(RichText).evaluate()
          .where((e) => (e.widget as RichText).text.toPlainText().contains('正文'))
          .map((e) => ((e.widget as RichText).text.toPlainText(), t.getRect(find.byElementPredicate((n) => identical(e, n))))).toList();
      await t.pumpWidget(_reader(dual: dual));
      await t.pumpAndSettle();
      final original = pages();
      expect(original.length, dual ? 2 : 1);
      for (var style = 1; style <= 3; style++) {
        await t.pumpWidget(_reader(dual: dual, frame: style, rule: style));
        await t.pumpAndSettle();
        expect(pages(), original);
        expect(find.text('中央书名'), findsOneWidget);
        if (dual) expect(t.getCenter(find.text('中央书名')).dx, 250);
        final frames = find.byWidgetPredicate((w) => w is CustomPaint && w.painter.runtimeType.toString() == '_FramePainter');
        expect(frames, findsNWidgets(original.length));
      }
    });
  }

  for (final scroll in [false, true]) {
    for (final spacing in [0.0, 24.0]) {
      testWidgets('信纸线与实际正文行底对齐且横贯短行（滚动 $scroll，段距 $spacing）', (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(240, 600);
        addTearDown(t.view.reset);
        await t.pumpWidget(_reader(scroll: scroll, spacing: spacing, rule: 1));
        await t.pumpAndSettle();
        final blocks = find.byWidgetPredicate((w) => w.runtimeType.toString() == '_RuledText');
        expect(blocks, findsWidgets);
        for (final block in blocks.evaluate()) {
          final f = find.byElementPredicate((e) => identical(e, block));
          final para = t.renderObject<RenderParagraph>(find.descendant(of: f, matching: find.byType(RichText)));
          final text = para.text.toPlainText();
          expect(text, isNot(contains('测试章标题')));
          final boxes = para.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: text.length), boxHeightStyle: BoxHeightStyle.strut);
          final bottoms = boxes.map((b) => b.bottom - 0.5).where((y) => y >= 0 && y <= para.size.height).toSet().toList();
          expect(t.renderObject(f), paints..something((method, args) {
            if (method != #drawPath) return false;
            final metrics = (args[0] as Path).computeMetrics().toList();
            expect(metrics.length, bottoms.length);
            for (var i = 0; i < metrics.length; i++) {
              expect(metrics[i].length, closeTo(216, 0.01));
              expect(metrics[i].getTangentForOffset(0)!.position.dy, closeTo(bottoms[i], 0.01));
            }
            return true;
          }));
        }
      });
    }
  }
}
