import 'package:ark_novel/next/history.dart';
import 'package:ark_novel/next/library.dart';
import 'package:ark_novel/next/pages/bookshelf_page.dart';
import 'package:ark_novel/next/session.dart';
import 'package:ark_novel/next/shelf_spine.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';

class _Guest extends SessionController {
  @override
  SessionState build() => const SessionLoggedOut();
}

void main() {
  setUp(() async {
    final box = await Hive.openBox('session', bytes: Uint8List(0));
    final books = [for (var i = 1; i <= 4; i++) LibBook(aid: '$i', title: '书 $i', img: '', done: i == 1)];
    await box.putAll({'shelfDisplay': 5, 'lib:books': {for (final b in books) b.aid: b.toMap()}});
  });

  tearDown(Hive.close);

  for (final (platform, display) in [(TargetPlatform.macOS, 5), (TargetPlatform.android, 5), (TargetPlatform.macOS, 4), (TargetPlatform.android, 4)]) {
    testWidgets('书脊按实际续读位置显示章节，立体模式仍显示书籍状态（布局 $display）', (tester) async {
      final phone = platform == TargetPlatform.android;
      if (phone) {
        await tester.binding.setSurfaceSize(const Size(320, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));
      }
      await Hive.box('session').putAll({
        'shelfDisplay': display,
        'shelf3d:': '1',
        'progress:1': ['101', 0],
        'progress:2': ['202', 0],
        'progress:3': ['303', 0],
        'updates:known': {'1': 2},
      });
      await ReadingHistory.record('1', '书 1', '', '101', '  第一章 夜航  ');
      await ReadingHistory.record('2', '书 2', '', '201', '旧的章节');
      await ReadingHistory.record('3', '书 3', '', '303', '  ');
      await ReadingHistory.record('4', '书 4', '', '101', '另一本书的章节');
      await tester.pumpWidget(ProviderScope(
        overrides: [sessionProvider.overrideWith(_Guest.new)],
        child: const MaterialApp(home: BookshelfPage()),
      ));
      await tester.pumpAndSettle();
      expect(find.text(display == 5 ? '上次读到 · 第一章 夜航 · 未读 2 章' : '已完结 · 未读 2 章'), findsOneWidget);
      if (display == 5) {
        final spine = tester.widget<ShelfSpineView>(find.byWidgetPredicate((w) => w is ShelfSpineView && w.keyboardActive));
        String line(String aid) => spine.subtitleOf(spine.books.singleWhere((b) => b.aid == aid));
        expect(line('2'), '连载中');
        expect(line('3'), '连载中');
        expect(line('4'), '连载中 · 还没读');
        final more = find.byTooltip('书籍操作').hitTestable();
        final read = find.bySubtype<FilledButton>().hitTestable();
        expect(tester.getSize(more).height, tester.getSize(read).height);
        if (phone) expect(tester.getSize(more).shortestSide, greaterThanOrEqualTo(kMinInteractiveDimension));
        await tester.tap(more);
        await tester.pumpAndSettle();
        expect(find.text('选择多本'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // 书架仍挂载时，删除记录后不能再显示旧章名。
        await ReadingHistory.remove('1');
        await tester.pumpAndSettle();
        expect(find.text('已完结 · 未读 2 章'), findsOneWidget);
        await ReadingHistory.record('1', '书 1', '', '102', '第二章 晨雾');
        await tester.pumpAndSettle();
        expect(find.textContaining('第二章 晨雾'), findsNothing);
        await Hive.box('session').put('progress:1', ['102', 0]);
        await tester.pumpAndSettle();
        expect(find.text('上次读到 · 第二章 晨雾 · 未读 2 章'), findsOneWidget);
      }
    }, variant: TargetPlatformVariant.only(platform));
  }

  for (final display in [0, 1, 2, 3, 4, 5, '自定义排序']) {
    testWidgets('书架布局 $display 从可见菜单进入单本操作并多选', (tester) async {
      if (display is int) {
        await Hive.box('session').put('shelfDisplay', display);
      } else {
        await Hive.box('session').put('shelfSort', ShelfSort.custom.index);
      }
      await tester.pumpWidget(ProviderScope(
        overrides: [sessionProvider.overrideWith(_Guest.new)],
        child: const MaterialApp(home: BookshelfPage()),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('书籍操作').hitTestable().first);
      await tester.pumpAndSettle();
      expect(find.text('换首卷封面'), findsOneWidget);
      expect(find.text('改名'), findsOneWidget);
      expect(find.text('分类'), findsOneWidget);
      await tester.tap(find.text('选择多本'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('取消多选').hitTestable(), findsOneWidget);
    });
  }

  testWidgets('书架右键改名作用于点到的书，长按仍直接多选', (tester) async {
    await Hive.box('session').put('shelfDisplay', 2);
    await tester.pumpWidget(ProviderScope(
      overrides: [sessionProvider.overrideWith(_Guest.new)],
      child: const MaterialApp(home: BookshelfPage()),
    ));
    await tester.pumpAndSettle();
    final book = find.text('书 2').hitTestable().first;
    await tester.tap(book, kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('改名'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '书 2');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.longPress(book);
    await tester.pumpAndSettle();
    expect(find.byTooltip('取消多选').hitTestable(), findsOneWidget);
  });

  testWidgets('点连载后方向键选择分类内的书，立即回车打开选中的分卷页', (tester) async {
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, _) => const BookshelfPage()),
      GoRoute(path: '/volumes/:aid', builder: (_, state) => Text('打开分卷 ${state.pathParameters['aid']}')),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [sessionProvider.overrideWith(_Guest.new)],
      child: MaterialApp.router(routerConfig: router),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('搜索书架'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '书');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.selection.baseOffset, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    final shelfContext = tester.element(find.byType(BookshelfPage));
    final dialogClosed = showDialog<void>(
      context: shelfContext,
      builder: (context) => AlertDialog(actions: [
        TextButton(autofocus: true, onPressed: () => Navigator.pop(context), child: const Text('关闭测试弹窗')),
      ]),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('关闭测试弹窗'), findsNothing);
    await dialogClosed;
    expect(router.state.uri.path, '/');

    final label = find.textContaining(RegExp(r'^连载\s*\d+$'), findRichText: true).first;
    await tester.tap(label);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(label)).canRequestFocus, isTrue);
    final searchIcon = find.descendant(of: find.byTooltip('搜索书架'), matching: find.byIcon(Icons.search));
    expect(Focus.of(tester.element(searchIcon)).canRequestFocus, isTrue);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'shelf-spine');
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, isNot('shelf-spine'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    final spine = tester.widget<ShelfSpineView>(find.byWidgetPredicate((w) => w is ShelfSpineView && w.keyboardActive));
    expect(spine.books, hasLength(3));
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'shelf-spine');
    final stage = find.descendant(of: find.byWidgetPredicate((w) => w is ShelfSpineView && w.keyboardActive),
        matching: find.byKey(const ValueKey('shelf-spine-stage')));
    // 切到非首页后，工具栏出现和消失都应保持封面的位置、尺寸和翻转角度。
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    final hero = find.descendant(of: stage, matching: find.byWidgetPredicate((w) => w is Hero && w.tag == 'vols:${spine.books[1].aid}'));
    final coverBounds = tester.getRect(hero);
    final stageBounds = tester.getRect(stage);
    Future<void> expectStableCover() async {
      for (final ms in [0, 16, 80, 160, 240]) {
        await tester.pump(Duration(milliseconds: ms));
        expect(tester.getRect(stage), stageBounds);
        expect(tester.getRect(hero), coverBounds);
      }
    }

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.tap(stage);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await expectStableCover();
    expect(spine.selected, {spine.books[1].aid});
    await tester.tap(stage);
    await expectStableCover();
    expect(spine.selected, isEmpty);
    await tester.longPress(stage);
    await expectStableCover();
    expect(spine.selected, {spine.books[1].aid});
    await tester.tap(find.text('已选中').hitTestable());
    await expectStableCover();
    expect(spine.selected, isEmpty);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.tap(stage);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('打开分卷 ${spine.books[2].aid}'), findsOneWidget);
  });
}
