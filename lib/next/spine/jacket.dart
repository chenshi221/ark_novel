import 'package:flutter/material.dart' hide Text;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';

import '../bangumi.dart';
import '../cover_color.dart';
import '../library.dart';
import '../stats.dart';
import '../text.dart';
import '../updates.dart';
import '../volumes.dart' show volumeChangeForProvider;
import 'art.dart';
import 'design.dart';
import 'lettering.dart';

// 只读已经缓存的题材。书架分组由用户自定义，不把它当作小说标签。
final _savedTags = FutureProvider.autoDispose.family<List<String>, String>((ref, aid) async {
  final info = await BangumiCovers.loadSavedInfo(aid);
  return info?.tags ?? const [];
});

// 保存目录、同步已读和已知章数不一定触发卷封面通知。使用 Hive 替换后的列表引用，
// 仅本书的章数发生变化时才让全库 updates:known 写入触发刷新。
final shelfBookDataProvider = Provider.autoDispose.family<({Object? catalogue, Object? read, int known}), String>((ref, aid) {
  if (!Hive.isBoxOpen('session')) return (catalogue: null, read: null, known: 0);
  final box = Hive.box('session');
  final known = UpdateStore.known(aid);
  final volumesKey = 'vols:$aid', readKey = 'read:$aid';
  final changes = box.watch().listen((event) {
    final key = event.key;
    if (key == volumesKey || key == readKey || (key == 'updates:known' && UpdateStore.known(aid) != known)) ref.invalidateSelf();
  });
  ref.onDispose(changes.cancel);
  return (catalogue: box.get(volumesKey), read: box.get(readKey), known: known);
});

class BookSpineJacket extends ConsumerWidget {
  const BookSpineJacket({
    super.key,
    required this.book,
    required this.coverOf,
    this.volumeCount = 0,
    this.unread = false,
    this.volumeCountOf,
    this.unreadOf,
  });

  final LibBook book;
  final String Function(LibBook) coverOf;
  final int volumeCount;
  final bool unread;
  final int Function(LibBook)? volumeCountOf;
  final int Function(LibBook)? unreadOf;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(volumeChangeForProvider(book.aid));
    ref.watch(shelfBookDataProvider(book.aid));
    final url = coverOf(book);
    final cover = url.isEmpty ? null : ref.watch(coverColorProvider(url)).value ?? savedCoverColor(url);
    final tags = ref.watch(_savedTags(book.aid)).value;
    final author = Hive.isBoxOpen('session') ? ReadingStats.meta(book.aid)?.author.trim() : null;
    final design = spineDesign(
      aid: book.aid,
      title: book.title,
      cover: cover,
      tags: tags ?? const [],
      dark: Theme.of(context).brightness == Brightness.dark,
    );
    return IllustratedSpine(
      title: book.shown,
      author: author ?? '',
      design: design,
      done: book.done,
      volumeCount: volumeCountOf?.call(book) ?? volumeCount,
      unread: unreadOf == null ? unread : unreadOf!(book) > 0,
    );
  }
}

/// 静态印刷层与外面的明暗、翻转分开，抽书过程中不再排字或重绘插画。
class IllustratedSpine extends StatelessWidget {
  const IllustratedSpine({
    super.key,
    required this.title,
    required this.author,
    required this.design,
    required this.done,
    required this.volumeCount,
    required this.unread,
  });

  final String title;
  final String author;
  final SpineDesign design;
  final bool done;
  final int volumeCount;
  final bool unread;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final heading = theme.textTheme.titleLarge;
    final style = TextStyle(
      fontFamily: heading?.fontFamily,
      fontFamilyFallback: [...?heading?.fontFamilyFallback, 'NotoSerifSCBundled'],
      fontWeight: FontWeight.w700,
      height: 1,
    );
    final display = hz(context, title);
    return RepaintBoundary(
      child: LayoutBuilder(builder: (context, bounds) {
        final unit = bounds.maxHeight / 640;
        final side = bounds.maxWidth * .074;
        Widget band(double top, double height, Widget child) => Positioned(
          top: top * unit,
          height: height * unit,
          left: side,
          right: side,
          child: FittedBox(fit: BoxFit.scaleDown, child: child),
        );
        final footer = style.copyWith(color: const Color(0xfffff8ed), fontSize: 31 * unit);
        final volume = switch ((done, volumeCount)) {
          (true, _) => Text('完', style: footer),
          (false, > 0) => Text.rich(TextSpan(
            text: '$volumeCount',
            style: footer.copyWith(fontSize: 38 * unit),
            children: [TextSpan(text: '卷', style: footer.copyWith(fontSize: 18 * unit))],
          )),
          _ => Icon(Icons.menu_book_outlined, size: 34 * unit, color: footer.color),
        };
        return Stack(
          fit: StackFit.expand,
          children: [
            CustomPaint(painter: SpineArt(design, unread: unread, indicator: theme.colorScheme.primary)),
            Positioned(
              top: 72 * unit,
              height: 320 * unit,
              left: 0,
              right: 0,
              child: CustomPaint(painter: SpineLettering(display, design, style, MediaQuery.textScalerOf(context))),
            ),
            band(398, 30, author.isEmpty
                ? Text('─ ◆ ─', style: style.copyWith(fontSize: 12 * unit, color: design.accent))
                : Text(author, maxLines: 1, style: style.copyWith(fontSize: 17.5 * unit, fontWeight: FontWeight.w500, color: design.ink))),
            band(575, 50, volume),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [Color(0x280F0800), Color(0x00FFFFFF), Color(0x28FFFFFF), Color(0x00FFFFFF), Color(0x00180800), Color(0x28180800)],
                  stops: [0, .055, .12, .28, .74, 1],
                ),
              ),
            ),
          ],
        );
      }),
    );
  }
}
