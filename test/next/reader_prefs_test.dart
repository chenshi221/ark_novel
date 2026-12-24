import 'dart:io';

import 'package:ark_novel/next/reader/reader_sheets.dart';
import 'package:flutter/material.dart';

import 'package:ark_novel/next/incognito.dart';
import 'package:ark_novel/next/progress.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:ark_novel/next/settings.dart';

void main() {
  test('全本缓存正文默认开启，已明确关闭的设置保留', () async {
    final dir = Directory.systemTemp.createTempSync('ark_reader_defaults');
    addTearDown(() async {
      await Hive.close();
      dir.deleteSync(recursive: true);
    });
    Hive.init(dir.path);
    final box = await Hive.openBox('session');
    expect(const ReaderPrefs().prefetchBook, isTrue);
    final initial = ProviderContainer();
    final prefs = initial.read(readerPrefsProvider);
    expect(prefs.prefetchBook, isTrue);
    initial.read(readerPrefsProvider.notifier).update(prefs.copyWith(prefetchBook: false));
    initial.dispose();
    await box.flush();
    final reloaded = ProviderContainer();
    addTearDown(reloaded.dispose);
    expect(reloaded.read(readerPrefsProvider).prefetchBook, isFalse);
  });

  test('夜间按钮记住每种浅色底，并按应用当前底色处理跟随主题', () {
    const light = ColorScheme.light();
    const dark = ColorScheme.dark();
    for (final theme in [0, 1, 3, 5]) {
      final prefs = ReaderPrefs(theme: theme);
      final night = toggleReaderNight(prefs, light);
      expect((night.theme, night.dayTheme), (2, theme));
      expect(toggleReaderNight(night, light).theme, theme);
    }
    expect(toggleReaderNight(const ReaderPrefs(theme: 4), dark).theme, 5);
    expect(toggleReaderNight(const ReaderPrefs(theme: 3, dayTheme: 0), dark).theme, 0);
    expect(toggleReaderNight(const ReaderPrefs(theme: 2, dayTheme: 3), dark).theme, 5);
  });

  test('ReaderPrefs.dim 默认不遮，copyWith 只改 dim', () {
    const p = ReaderPrefs();
    expect(p.dim, 0);
    final q = p.copyWith(dim: 0.4);
    expect(q.dim, 0.4);
    expect(q.fontSize, p.fontSize);
    expect(q.copyWith(fontSize: 20).dim, 0.4);
  });

  test('ReaderPrefs 新字段默认值、copyWith、相等性与 Hive 持久化读写', () async {
    const def = ReaderPrefs();
    expect(def.autoScrollSpeed, 60);
    expect(def.wideSidebar, isFalse);
    expect(def.autoTurnSeconds, 8);
    expect(def.bgTexture, 0);
    expect(def.bgImageOpacity, 0.35);
    expect(def.headerLeft, 1);
    expect(def.headerRight, 0);
    expect(def.footerLeft, 8);
    expect(def.footerRight, 9);
    expect((def.fontSize, def.lineHeight, def.paragraphSpacing, def.margin), (17.0, 1.6, 8.0, 20.0));
    expect(def.dayTheme, 5);
    expect(def.nightImageDim, 0.2);
    expect((def.headerCenter, def.footerCenter, def.frameStyle, def.frameOpacity, def.ruleStyle, def.ruleOpacity), (0, 0, 0, 0.35, 0, 0.3));
    expect((def.justify, def.indent, def.marginV), (true, 2, 0.0));
    expect(def.titleOptions, defaultTitleOptions);

    final updated = def.copyWith(
      autoScrollSpeed: 120,
      wideSidebar: true,
      autoTurnSeconds: 12,
      bgTexture: 2,
      bgImageOpacity: 0.5,
      headerLeft: 2,
      headerRight: 5,
      footerLeft: 6,
      footerRight: 3,
      dayTheme: 1,
      nightImageDim: 0.35,
      headerCenter: 1, footerCenter: 5, frameStyle: 2, frameOpacity: 0.4, ruleStyle: 3, ruleOpacity: 0.5,
      justify: false,
      indent: 1,
      marginV: 36,
      titleStyle: 7, titleAlign: 2, titleTop: 1, titleBottom: 0.8,
    );
    expect(updated, isNot(def));
    expect(updated.hashCode, isNot(def.hashCode));
    expect(updated.autoScrollSpeed, 120);
    expect(updated.autoTurnSeconds, 12);
    expect(updated.bgTexture, 2);
    expect(updated.bgImageOpacity, 0.5);
    expect(updated.headerLeft, 2);
    expect(updated.headerRight, 5);
    expect(updated.footerLeft, 6);
    expect(updated.footerRight, 3);

    final dir = Directory.systemTemp.createTempSync('ark_reader_prefs_test');
    addTearDown(() async {
      await Hive.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    Hive.init(dir.path);
    final box = await Hive.openBox('session');

    final c1 = ProviderContainer();
    addTearDown(c1.dispose);
    c1.read(readerPrefsProvider.notifier).update(updated);
    expect(box.get('r.autoScrollSpeed'), 120);
    expect(box.get('r.wideSidebar'), isTrue);
    expect(box.get('r.autoTurnSeconds'), 12);
    expect(box.get('r.bgTexture'), 2);
    expect(box.get('r.bgImageOpacity'), 0.5);
    expect(box.get('r.headerLeft'), 2);
    expect(box.get('r.headerRight'), 5);
    expect(box.get('r.footerLeft'), 6);
    expect(box.get('r.footerRight'), 3);
    expect(box.get('r.dayTheme'), 1);
    expect(box.get('r.nightImageDim'), 0.35);
    expect((box.get('r.justify'), box.get('r.indent'), box.get('r.marginV')), (false, 1, 36.0));
    expect([for (final key in ['titleStyle', 'titleAlign', 'titleTop', 'titleBottom']) box.get('r.$key')], [7, 2, 1, 0.8]);

    // 重新构造容器读取持久化值
    final c2 = ProviderContainer();
    addTearDown(c2.dispose);
    expect(c2.read(readerPrefsProvider), updated);

    // 越界损坏数据读取时安全钳位
    await box.putAll({
      'r.autoScrollSpeed': 999.0,
      'r.autoTurnSeconds': 1,
      'r.bgTexture': 99,
      'r.bgImageOpacity': 0.01,
      'r.headerLeft': -5,
      'r.footerRight': 99,
      'r.dayTheme': 99,
      'r.nightImageDim': 0.8,
      'r.headerCenter': -1, 'r.footerCenter': 10, 'r.frameStyle': 4, 'r.frameOpacity': -1, 'r.ruleStyle': -2, 'r.ruleOpacity': 2,
      'r.indent': -1,
      'r.marginV': 99,
      'r.titleStyle': 9, 'r.titleAlign': 3, 'r.titleTop': -1, 'r.titleBottom': 4.0,
    });
    final c3 = ProviderContainer();
    addTearDown(c3.dispose);
    final clamped = c3.read(readerPrefsProvider);
    expect(clamped.autoScrollSpeed, 220);
    expect(clamped.autoTurnSeconds, 3);
    expect(clamped.bgTexture, 3);
    expect(clamped.bgImageOpacity, 0.05);
    expect(clamped.headerLeft, 0);
    expect(clamped.footerRight, 9);
    expect(clamped.dayTheme, 5);
    expect(clamped.nightImageDim, 0.6);
    expect((clamped.headerCenter, clamped.footerCenter, clamped.frameStyle, clamped.frameOpacity, clamped.ruleStyle, clamped.ruleOpacity), (0, 9, 3, 0.1, 0, 1.0));
    expect(clamped.titleOptions, (style: 8, align: 2, top: 0, bottom: 3.0));
    expect((clamped.indent, clamped.marginV), (0, 48.0));
  });

  testWidgets('排版微调每次走一格并落盘，触区足够，到边界禁用', (tester) async {
    final dir = Directory.systemTemp.createTempSync('ark_layout_step');
    Hive.init(dir.path);
    final box = (await tester.runAsync(() => Hive.openBox('session')))!;
    final container = ProviderContainer();
    addTearDown(() async {
      container.dispose();
      await Hive.close();
      dir.deleteSync(recursive: true);
    });
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: MaterialApp(home: Builder(
      builder: (context) => TextButton(
        onPressed: () => showReaderSettingsSheet(context, initialTab: 1, onTabChanged: (_) {}, onOpenTtsSettings: () {}, onOpenMoreSettings: () async {}),
        child: const Text('打开'),
      ),
    ))));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    Finder button(String label) => find.byWidgetPredicate((w) => w is IconButton && w.tooltip == label);
    final plus = button('增大字号'), minus = button('减小字号');
    expect(tester.getSize(plus).width, greaterThanOrEqualTo(40));
    expect(tester.getSize(minus).height, greaterThanOrEqualTo(40));
    for (final (button, expected) in [(plus, 18), (plus, 19), (minus, 18), (minus, 17)]) {
      await tester.runAsync(() async {
        await tester.tap(button);
        await box.flush();
      });
      await tester.pump();
      expect(container.read(readerPrefsProvider).fontSize, expected);
      expect(box.get('r.fontSize'), expected);
    }
    for (final (font, disabled) in [(14.0, minus), (32.0, plus)]) {
      await tester.runAsync(() async {
        container.read(readerPrefsProvider.notifier).update(container.read(readerPrefsProvider).copyWith(fontSize: font));
        await box.flush();
      });
      await tester.pump();
      expect(tester.widget<IconButton>(disabled).onPressed, isNull);
    }
    await tester.pumpWidget(const SizedBox());
  });

  test('ReaderPrefsController 差分写盘：仅写变化键 + sync:readerTs，preview 不落盘，flush/commit 落盘', () async {
    final dir = Directory.systemTemp.createTempSync('ark_reader_prefs_diff_test');
    addTearDown(() async {
      await Hive.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    Hive.init(dir.path);
    final box = await Hive.openBox('session');

    final c = ProviderContainer();
    addTearDown(c.dispose);
    final notifier = c.read(readerPrefsProvider.notifier);

    // 1. 仅改 1 个字段：Hive 只写入 2 个键（r.dim + sync:readerTs），而不是 43 键
    notifier.update(c.read(readerPrefsProvider).copyWith(dim: 0.3));
    expect(box.keys.toSet(), {'r.dim', 'sync:readerTs'});
    expect(box.get('r.dim'), 0.3);
    final ts1 = box.get('sync:readerTs') as int;

    // 2. 无变化调用 update：不触发任何 Hive 写入，sync:readerTs 不变
    await Future<void>.delayed(const Duration(milliseconds: 2));
    notifier.update(c.read(readerPrefsProvider));
    expect(box.keys.toSet(), {'r.dim', 'sync:readerTs'});
    expect(box.get('sync:readerTs'), ts1);

    // 3. preview 仅更新内存 state，不落盘
    notifier.preview(c.read(readerPrefsProvider).copyWith(warm: 0.25));
    expect(c.read(readerPrefsProvider).warm, 0.25);
    expect(box.containsKey('r.warm'), isFalse);
    expect(box.get('sync:readerTs'), ts1);

    // 4. 连续 preview 后调用 update(state) 或 flush()，基于上次落盘快照差分写入 r.warm
    notifier.preview(c.read(readerPrefsProvider).copyWith(warm: 0.4));
    expect(box.containsKey('r.warm'), isFalse);
    notifier.flush();
    expect(box.keys.toSet(), {'r.dim', 'r.warm', 'sync:readerTs'});
    expect(box.get('r.warm'), 0.4);

    // 5. persist: false 等同于 preview，commit 立即差分落盘
    notifier.update(c.read(readerPrefsProvider).copyWith(bgImageOpacity: 0.6), persist: false);
    expect(c.read(readerPrefsProvider).bgImageOpacity, 0.6);
    expect(box.containsKey('r.bgImageOpacity'), isFalse);
    notifier.commit(c.read(readerPrefsProvider));
    expect(box.get('r.bgImageOpacity'), 0.6);
    expect(box.keys.toSet(), {'r.dim', 'r.warm', 'r.bgImageOpacity', 'sync:readerTs'});
  });

  test('ReadingProgress 内存热缓存即时可读、防抖合并落盘与 flush 立即刷盘', () async {
    final dir = Directory.systemTemp.createTempSync('ark_progress_debounce_test');
    final prevDebounce = ReadingProgress.debounceDuration;
    final prevMaxWait = ReadingProgress.maxWaitDuration;
    ReadingProgress.debounceDuration = const Duration(milliseconds: 60);
    ReadingProgress.maxWaitDuration = const Duration(milliseconds: 300);
    addTearDown(() async {
      ReadingProgress.debounceDuration = prevDebounce;
      ReadingProgress.maxWaitDuration = prevMaxWait;
      await ReadingProgress.flush();
      await Hive.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    Hive.init(dir.path);
    final box = await Hive.openBox('session');

    // 1. save 立即更新内存热缓存，但未立刻写盘
    await ReadingProgress.save('10', 'c1', 120);
    expect(ReadingProgress.of('10')?.cid, 'c1');
    expect(ReadingProgress.get('10')?.offset, 120);
    expect(ReadingProgress.lastRead('10'), greaterThan(0));
    expect(box.get('progress:10'), isNull);

    // 2. 连续快速更新合并，等待防抖到期后只落盘最新值
    await ReadingProgress.save('10', 'c1', 350);
    await ReadingProgress.save('10', 'c2', 88);
    expect(ReadingProgress.of('10')?.cid, 'c2');
    expect(ReadingProgress.of('10')?.offset, 88);
    expect(box.get('progress:10'), isNull);

    await Future<void>.delayed(const Duration(milliseconds: 100));
    final stored = box.get('progress:10') as List?;
    expect(stored, isNotNull);
    expect(stored![0], 'c2');
    expect(stored[1], 88);

    // 3. flush() 立即同步刷盘，无需等待防抖
    await ReadingProgress.save('10', 'c3', 512);
    expect((box.get('progress:10') as List)[0], 'c2');
    await ReadingProgress.flush();
    expect((box.get('progress:10') as List)[0], 'c3');
    expect((box.get('progress:10') as List)[1], 512);

    // 4. 无痕模式不更新进度也不落盘
    await box.put('incognito', true);
    expect(Incognito.on, isTrue);
    await ReadingProgress.save('10', 'c9', 999);
    await ReadingProgress.flush();
    expect(ReadingProgress.of('10')?.cid, 'c3');
    expect((box.get('progress:10') as List)[0], 'c3');
    await box.put('incognito', false);
  });
}
