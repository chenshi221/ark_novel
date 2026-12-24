import 'package:ark_novel/next/highlights.dart';
import 'package:ark_novel/next/book_search.dart';
import 'package:ark_novel/next/image_cache.dart';
import 'package:ark_novel/next/reader/paginator.dart';
import 'package:ark_novel/next/reader/reader_chrome.dart';
import 'package:ark_novel/next/reader/reader_body.dart';
import 'package:ark_novel/next/rules.dart';
import 'package:ark_novel/next/settings.dart';
import 'package:ark_novel/next/sync_validation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('两端对齐的多行段落保留首行缩进，字符数不变', () {
    const body = '我们两个都不是热心的人，但也不算冷血。礼貌性的疏离是还好，但冷淡或冷酷并不是小市民该有的样子。';
    const text = '　　$body\n　　问题是。';
    const style = TextStyle(fontSize: 18);
    for (final indent in [1, 2]) {
      final span = readerIndentSpan(text, 0, text.length, style, indent, style: style, justify: true);
      expect(span.toPlainText().length, text.length);
      final p = TextPainter(text: span, textDirection: TextDirection.ltr, textAlign: TextAlign.justify)..layout(maxWidth: 331);
      final first = p.getBoxesForSelection(const TextSelection(baseOffset: 2, extentOffset: 3)).first;
      expect(p.computeLineMetrics().length, greaterThan(2));
      expect(first.left, closeTo(18.0 * indent, 1.0));
      p.dispose();
    }
  });

  testWidgets('paginate with paragraphSpacing produces more pages and strictly increasing offsets', (tester) async {
    final paragraphs = List.generate(30, (i) => '　　这是第${i + 1}段正文内容，用来测试段间距排版与分页偏移准确性。');
    final text = paragraphs.join('\n');
    const style = TextStyle(fontSize: 18, height: 1.8);
    const size = Size(320, 420);

    final compact = paginate(text, style, size, strut: readerStrut(style));
    final spaced = paginate(text, style, size, strut: readerStrut(style), paragraphSpacing: 16);

    expect(compact.first, 0);
    expect(spaced.first, 0);
    expect(spaced.length, greaterThan(compact.length));
    for (var i = 1; i < spaced.length; i++) {
      expect(spaced[i], greaterThan(spaced[i - 1]));
      expect(spaced[i], lessThan(text.length));
    }
  });

  testWidgets('三种缩进的分页偏移与实际 RichText 行首一致，两端对齐不改变分页', (tester) async {
    const style = TextStyle(fontSize: 20, height: 1);
    const width = 137.0;
    const para = '　　春天的清晨微风吹过山谷，花儿盛开。';
    final text = List.filled(6, para).join('\n');
    final chapter = Chapter(text: text, images: const [], marks: const []);
    final strut = readerStrut(style);
    for (final indent in [0, 1, 2]) {
      List<int>? left;
      for (final align in [TextAlign.start, TextAlign.justify]) {
        final justify = align == TextAlign.justify;
        final span = buildSpan(chapter, 0, text.length, style, const {}, (1, 5), Colors.amber, const [], indent, justify);
        expect(span.toPlainText().replaceAll(readerIndentStandIn, '　'), text);
        await tester.pumpWidget(Center(child: SizedBox(width: width, child: RichText(
          text: span, textDirection: TextDirection.ltr, textAlign: align, strutStyle: strut,
        ))));
        final render = tester.renderObject<RenderParagraph>(find.byType(RichText));
        final caret = render.getOffsetForCaret(const TextPosition(offset: 2), Rect.zero);
        // 两端对齐会把该行剩余空间分给字间隙，此处用左对齐独立验证空格宽度。
        if (align == TextAlign.start) expect(caret.dx, closeTo(indent * 20.0, 0.1));
        final expected = <int>[];
        var lastY = -1.0;
        for (var i = 0; i < text.length; i++) {
          final y = render.getOffsetForCaret(TextPosition(offset: i), Rect.zero).dy;
          if (y > lastY) expected.add(i);
          lastY = y;
        }
        double rightEdge(int end) => render.getBoxesForSelection(TextSelection(baseOffset: end - 1, extentOffset: end)).last.right;
        expect(rightEdge(expected[1]), align == TextAlign.justify ? closeTo(width, 0.1) : lessThan(width));
        expect(rightEdge(para.length), lessThan(width));
        for (final spacing in [0.0, 4.0]) {
          // 一页恰好容得下一行，段间距不占用下一页的正文高度。
          final starts = paginate(text, style, const Size(width, 20), strut: strut, indent: indent, textAlign: align, paragraphSpacing: spacing);
          expect(starts, expected, reason: 'indent=$indent align=$align spacing=$spacing');
          left ??= starts;
          expect(starts, left);
          final pages = [
            for (var i = 0; i < starts.length; i++)
              buildSpan(chapter, starts[i], i + 1 < starts.length ? starts[i + 1] : text.length, style, const {}, (1, 5), Colors.amber, const [], indent, justify)
                  .toPlainText().replaceAll(readerIndentStandIn, '　'),
          ];
          expect(pages.join(), text);
        }
      }
    }
  });

  for (final cols in [1, 2]) {
    for (final gap in [0.0, 8.0]) {
      testWidgets('跨页段落的末行齐边并保留选区（$cols 栏，段间距 $gap）', (tester) async {
        // 每栏版心 453，20px 的字排 22 个后仍余 13px，整段末行只有 3 个字。
        const width = 453.0, style = TextStyle(fontSize: 20, height: 1);
        const row = '甲乙丙丁戊己庚辛壬癸春夏秋冬东南西北山川水海';
        final text = '${row * 7}山之巅\n${row * 11}山之巅';
        const marked = Mark(85, 88, ReplaceRule(pattern: '川水海', replacement: '', kind: RuleKind.highlight));
        final chapter = Chapter(text: text, images: const [], marks: const [marked]);
        Mark? tapped;
        String? copied;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') copied = call.arguments['text'] as String;
          return null;
        });
        final nav = ReaderNav();
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size((width + 44) * cols, 152);
        addTearDown(tester.view.reset);
        final starts = paginate(text, style, const Size(width, 80), strut: readerStrut(style), paragraphSpacing: gap);
        final reference = TextPainter(text: TextSpan(text: text, style: style), textDirection: TextDirection.ltr,
            textAlign: TextAlign.justify, strutStyle: readerStrut(style))..layout(maxWidth: width);
        addTearDown(reference.dispose);
        final hl = ValueNotifier<(int, int)?>(null);
        addTearDown(hl.dispose);
        InlineSpan span(int a, int b, (int, int)? range) => buildSpan(chapter, a, b, style, {}, range, Colors.amber);
        await tester.pumpWidget(MaterialApp(home: PagedBody(
          chapter: chapter, spanOf: (a, b) => span(a, b, null), spanOfHighlight: span, highlight: hl, style: style,
          showFooter: false, chromeConfig: const ReaderChromeConfig(headerLeft: 0, headerRight: 0),
          margin: 22, paragraphSpacing: gap, dual: cols == 2, title: '', curl: false, animate: false, background: Colors.white,
          color: Colors.black, startOffset: 0, onOffset: (_) {}, onEnd: () {}, onPrev: null, onNext: null, nav: nav,
          wrap: (child) => SelectionArea(child: child), onTapZone: () {}, onMark: (m) => tapped = m, hasSelection: () => false,
        )));
        await tester.pumpAndSettle();
        final joined = StringBuffer();
        for (var screen = 0; screen < nav.page.value.$2; screen++) {
          nav.toPage!(screen);
          await tester.pumpAndSettle();
          final finder = find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains('山')).hitTestable();
          final bodies = finder.evaluate().map((e) => e.renderObject! as RenderParagraph).toList()
            ..sort((a, b) => a.localToGlobal(Offset.zero).dx.compareTo(b.localToGlobal(Offset.zero).dx));
          for (var col = 0; col < bodies.length; col++) {
            final body = bodies[col], page = screen * cols + col;
            final start = starts[page], end = page + 1 < starts.length ? starts[page + 1] : text.length;
            final visible = body.text.toPlainText();
            final source = text.substring(start, end);
            final hasSeparator = source.endsWith('\n');
            expect(visible, gap > 0 && hasSeparator ? source.substring(0, source.length - 1) : source);
            joined.write(visible);
            if (gap > 0 && hasSeparator) joined.write('\n');
            final last = visible.trimRight().length - 1;
            final box = body.getBoxesForSelection(TextSelection(baseOffset: last, extentOffset: last + 1)).single;
            expect(box.right, end == text.length || hasSeparator ? closeTo(60, 1) : closeTo(width, 1));
            expect(box.bottom, lessThanOrEqualTo(80));
            expect(body.getPositionForOffset(box.toRect().centerLeft + const Offset(1, 0)).offset, last);
            final refBox = reference.getBoxesForSelection(TextSelection(baseOffset: start + last, extentOffset: start + last + 1)).single;
            expect(box.left, closeTo(refBox.left, 1));
            expect(pageOfOffset(starts, end - 1), page);
            if (page == 0) {
              hl.value = (85, 88);
              await tester.pumpAndSettle();
              final color = body.text.getSpanForPosition(TextPosition(offset: last))!.style?.backgroundColor;
              expect(color, Colors.amber.withValues(alpha: 0.35));
              await tester.tapAt(body.localToGlobal(box.toRect().center));
              await tester.pumpAndSettle();
              expect(tapped, same(marked));
              if (cols == 1) {
                final selection = tester.state<SelectionAreaState>(find.byType(SelectionArea)).selectableRegion;
                selection.selectAll(SelectionChangedCause.keyboard);
                selection.contextMenuButtonItems.firstWhere((item) => item.type == ContextMenuButtonType.copy).onPressed!();
                await tester.pump();
                expect(copied, visible);
              }
            }
          }
        }
        expect(joined.toString(), text);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('中英混排与非整数字距的跨页行按整段字位显示，关闭对齐恢复自然字距', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(381, 145);
    addTearDown(tester.view.reset);
    const width = 337.0, style = TextStyle(fontSize: 17, height: 1.4, letterSpacing: 0.25);
    final text = '山谷中，a red apple 落下。🍎 林间的 light and shadow 微微摇曳。' * 11;
    final chapter = Chapter(text: text, images: const [], marks: const []);
    final nav = ReaderNav();
    for (final align in [TextAlign.justify, TextAlign.start]) {
      final ref = TextPainter(text: TextSpan(text: text, style: style), textAlign: align, textDirection: TextDirection.ltr,
          strutStyle: readerStrut(style))..layout(maxWidth: width);
      addTearDown(ref.dispose);
      final starts = paginate(text, style, const Size(width, 73), textAlign: align, strut: readerStrut(style));
      await tester.pumpWidget(MaterialApp(home: PagedBody(
        chapter: chapter, spanOf: (a, b) => TextSpan(text: text.substring(a, b), style: style),
        style: style, margin: 22, title: '', curl: false, animate: false, textAlign: align, background: Colors.white,
        color: Colors.black, startOffset: 0, onOffset: (_) {}, onEnd: () {}, onPrev: null, onNext: null, nav: nav,
        wrap: (child) => child, onTapZone: () {}, onMark: (_) {}, hasSelection: () => false,
      )));
      await tester.pumpAndSettle();
      for (var i = 0; i < starts.length; i++) {
        nav.toPage!(i);
        await tester.pumpAndSettle();
        final page = text.substring(starts[i], i + 1 < starts.length ? starts[i + 1] : text.length);
        final finder = find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == page).hitTestable();
        final body = tester.renderObject<RenderParagraph>(finder);
        var offset = 0;
        for (final cluster in page.trimRight().characters) {
          final selection = TextSelection(baseOffset: offset, extentOffset: offset + cluster.length);
          final box = body.getBoxesForSelection(selection).first;
          final expected = ref.getBoxesForSelection(TextSelection(
            baseOffset: starts[i] + selection.start, extentOffset: starts[i] + selection.end,
          )).first;
          expect(box.left, closeTo(expected.left, 1), reason: 'page $i / $offset / $cluster / $align');
          expect(box.right, closeTo(expected.right, 1), reason: 'page $i / $offset / $cluster / $align');
          expect(box.bottom, lessThanOrEqualTo(73));
          offset += cluster.length;
        }
      }
    }
  });

  testWidgets('双页和单页的上下边距同量收缩正文，排版调回后恢复原页', (tester) async {
    final text = List.generate(120, (i) => '　　第${i + 1}段。${'春风拂过山谷。' * 5}').join('\n');
    final chapter = Chapter(text: text, images: const [], marks: const []);
    final nav = ReaderNav();
    final reported = <int>[];
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    for (final width in [420.0, 960.0]) {
      tester.view.physicalSize = Size(width, 600);
      Future<void> layout(int font, double margin, int indent) async {
        final style = readerStyle(ReaderPrefs(fontSize: font.toDouble()), Colors.black);
        await tester.pumpWidget(MaterialApp(home: PagedBody(
          chapter: chapter, spanOf: (a, b) => buildSpan(chapter, a, b, style, {}, null, null, [], indent),
          style: style, margin: 22, marginV: margin, indent: indent, dual: true, title: '', curl: false, animate: false,
          background: Colors.white, color: Colors.black, startOffset: 600, onOffset: reported.add, onEnd: () {}, onPrev: null, onNext: null, nav: nav,
          wrap: (child) => child, onTapZone: () {}, onMark: (_) {}, hasSelection: () => false,
        )));
        await tester.pumpAndSettle();
        final cols = width >= 900 ? 2 : 1;
        expect(PagedBody.lastLayout, (Size(width / cols - 44, 528 - margin * 2), cols));
        final body = find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains('春风')).hitTestable();
        expect(body, findsNWidgets(cols));
        for (final el in body.evaluate()) {
          final render = el.renderObject! as RenderParagraph;
          expect(render.textAlign, TextAlign.justify);
          expect(render.constraints.maxWidth, width / cols - 44);
          expect(render.localToGlobal(Offset.zero).dy, 36 + margin);
          final last = render.text.toPlainText().trimRight().length - 1;
          final line = render.getBoxesForSelection(TextSelection(baseOffset: last, extentOffset: last + 1)).last;
          expect(render.localToGlobal(Offset(0, line.bottom)).dy, lessThanOrEqualTo(564 - margin));
        }
      }
      await layout(18, 0, 2);
      final before = nav.page.value;
      reported.clear();
      await layout(19, 24, 1);
      await layout(20, 48, 0);
      await layout(19, 24, 1);
      await layout(18, 0, 2);
      expect(nav.page.value, before);
      expect(reported, isEmpty);
    }
  });

  testWidgets('滚动模式缩进后朗读高亮和选择复制仍使用原文偏移', (tester) async {
    const text = '　　微风吹过山谷。\n　　天空渐渐明亮。';
    const chapter = Chapter(text: text, images: [], marks: []);
    final range = ValueNotifier<(int, int)?>((text.indexOf('天空'), text.indexOf('明亮')));
    addTearDown(range.dispose);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'] as String;
      return null;
    });
    for (final indent in [0, 1, 2]) {
      const style = TextStyle(fontSize: 18);
      InlineSpan span(int a, int b, (int, int)? hl) => buildSpan(chapter, a, b, style, {}, hl, Colors.amber, [], indent);
      await tester.pumpWidget(MaterialApp(home: ScrollBody(
        chapter: chapter, spanOf: (a, b) => span(a, b, null), spanOfHighlight: span, highlight: range,
        style: style, margin: 22, marginV: 12, indent: indent, textAlign: indent == 1 ? TextAlign.start : TextAlign.justify,
        startOffset: 0, onOffset: (_) {}, onEnd: () {}, onNext: null, wrap: (w) => SelectionArea(child: w),
        onTapZone: () {}, onMark: (_) {}, hasSelection: () => false,
      )));
      await tester.pumpAndSettle();
      final finder = find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == text);
      final render = tester.renderObject<RenderParagraph>(finder);
      expect(render.textAlign, indent == 1 ? TextAlign.start : TextAlign.justify);
      final (a, b) = range.value!;
      expect(render.text.getSpanForPosition(TextPosition(offset: a))!.style!.backgroundColor, isNotNull);
      expect(render.text.getSpanForPosition(TextPosition(offset: b))!.style?.backgroundColor, isNull);
      final boxes = render.getBoxesForSelection(TextSelection(baseOffset: a, extentOffset: a + 1));
      expect(render.getPositionForOffset(boxes.first.toRect().topLeft + const Offset(1, 2)).offset, a);
      final selection = tester.state<SelectionAreaState>(find.byType(SelectionArea)).selectableRegion;
      selection.selectAll(SelectionChangedCause.keyboard);
      copied = null;
      selection.contextMenuButtonItems.firstWhere((item) => item.type == ContextMenuButtonType.copy).onPressed!();
      await tester.pump();
      expect(copied, text);
    }
  });

  testWidgets('从书内搜索命中偏移打开滚动正文，切换缩进仍能读到命中句', (tester) async {
    final text = formatChapterText(List.generate(80, (i) => '第$i段。${i == 40 ? '找到这里' : '春风'}${'吹过山谷。' * 6}').join('\n'));
    final result = await tester.runAsync(() => BookSearchEngine.search(
      aid: 'book', catalogue: [], query: '找到这里', scope: BookSearchScope.currentChapter, currentCid: 'chapter', currentChapterText: text,
    ));
    final hit = result!.hits.single;
    final chapter = Chapter(text: text, marks: const [], images: const []);
    for (final indent in [2, 0, 1, 2]) {
      final style = readerStyle(const ReaderPrefs(), Colors.black);
      await tester.pumpWidget(MaterialApp(home: ScrollBody(
        chapter: chapter, style: style, margin: 22, marginV: indent * 6, indent: indent, paragraphSpacing: 4,
        spanOf: (a, b) => buildSpan(chapter, a, b, style, {}, (hit.offset, hit.offset + hit.matchLength), Colors.amber, [], indent),
        startOffset: hit.offset, onOffset: (_) {}, onEnd: () {}, onNext: null, wrap: (child) => child,
        onTapZone: () {}, onMark: (_) {}, hasSelection: () => false,
      )));
      await tester.pumpAndSettle();
      final match = find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains('找到这里'));
      final render = tester.renderObject<RenderParagraph>(match);
      final local = render.text.toPlainText().indexOf('找到这里');
      expect(render.text.getSpanForPosition(TextPosition(offset: local))!.style!.backgroundColor, isNotNull);
      final caret = render.getOffsetForCaret(TextPosition(offset: local), Rect.zero);
      final y = render.localToGlobal(caret).dy;
      expect(y, closeTo(indent * 6.0, style.fontSize! * style.height!));
    }
  });

  test('splitParagraphRanges strips trailing newline without creating phantom paragraph', () {
    const text = '第一段\n第二段\n第三段';
    expect(splitParagraphRanges(text, 0, 8), [(0, 3), (4, 7)]);
    expect(splitParagraphRanges(text, 0, text.length), [(0, 3), (4, 7), (8, 11)]);
  });

  test('人物高亮和局部变色独立匹配，保留原始字色、底色和备注，顺序不影响结果', () {
    const ink = ReplaceRule(pattern: '八奈见', replacement: '', kind: RuleKind.color, color: 0xFF59ADFA, id: 'ink', aid: 'book');
    const person = ReplaceRule(pattern: '八奈见杏菜|杏菜', replacement: '', kind: RuleKind.highlight, color: 0xFFF9A825, id: 'person');
    for (final rules in [[person, ink], [ink, person]]) {
      final c = Chapter.marked('八奈见杏菜', const [], 'book', rules: rules);
      expect(c.marks.single.rule.id, 'person');
      expect(c.ink.single.rule.id, 'ink');
      for (final dark in [false, true]) {
        final style = TextStyle(color: dark ? Colors.white : Colors.black);
        final span = buildSpan(c, 1, c.text.length, style, {'person'}) as TextSpan;
        expect(span.toPlainText(), '奈见杏菜');
        final first = span.children!.first.style!;
        final last = span.children!.last.style!;
        expect(first.color, Color(ink.color));
        expect(first.backgroundColor, Color(person.color).withValues(alpha: dark ? 0.18 : 0.11));
        expect(first.decoration, TextDecoration.underline);
        expect(last.color, readableHighlightColor(Color(person.color), darkSurface: dark));
        expect(last.backgroundColor, first.backgroundColor);
      }
      expect(Chapter.marked(c.text, const [], 'other', rules: rules).ink, isEmpty);
    }
  });

  test('buildSpan uses binary search for marks and merges user highlights without changing text', () {
    const text = '　　爱丽丝走在阳光明媚的街道上，看到了白兔先生。';
    const rule = ReplaceRule(pattern: '爱丽丝', replacement: '', kind: RuleKind.highlight, color: 0xFF2E7D32, id: 'r1');
    final chapter = Chapter(
      text: text,
      images: const [],
      marks: const [Mark(2, 5, rule)],
    );
    const base = TextStyle(fontSize: 18, color: Color(0xFF2B2A27));

    // 无重叠区间走快速单 TextSpan 路径
    final plain = buildSpan(chapter, 6, 12, base, const {}) as TextSpan;
    expect(plain.children, isNull);
    expect(plain.text, text.substring(6, 12));

    // 规则高亮 + 用户自由划线 + 朗读高亮叠加时，拼接原文零丢字、零漂移
    final userHl = [
      HighlightEntry(
        id: 'hl_1',
        aid: '1',
        cid: '1',
        chapter: 'c1',
        start: 4,
        end: 12,
        quote: text.substring(4, 12),
        note: '摘录',
        color: 2,
        at: 1,
      ),
    ];
    final span = buildSpan(chapter, 0, text.length, base, {'r1'}, (10, 16), Colors.amber, userHl) as TextSpan;
    expect(span.toPlainText(), text);
    expect(span.children, isNotEmpty);
  });

  test('ReaderPrefs letterSpacing & paragraphSpacing validation and readerStyle wiring', () {
    const prefs = ReaderPrefs(letterSpacing: 1.5, paragraphSpacing: 12);
    final style = readerStyle(prefs, Colors.black);
    expect(style.letterSpacing, 1.5);
    expect(syncPreference('r.letterSpacing', 1.5), 1.5);
    expect(syncPreference('r.letterSpacing', 10.0), isNull);
    expect(syncPreference('r.paragraphSpacing', 12), 12.0);
    expect(syncPreference('r.paragraphSpacing', 40), isNull);
  });

  test('ImageStore pauseSr / resumeSr reference counting', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final store = container.read(imageStoreProvider);
    expect(store.isSrPaused, isFalse);
    store.pauseSr();
    store.pauseSr();
    expect(store.isSrPaused, isTrue);
    store.resumeSr();
    expect(store.isSrPaused, isTrue);
    store.resumeSr();
    expect(store.isSrPaused, isFalse);
  });
}
