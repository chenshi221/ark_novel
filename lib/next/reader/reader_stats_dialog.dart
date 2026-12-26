import 'package:flutter/material.dart' hide Text;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../cover_color.dart';
import '../highlights.dart';
import '../read_state.dart';
import '../rules.dart';
import '../stats.dart';
import '../text.dart';
import '../widgets.dart';
import 'reader_sheets.dart';

/// 一本书的阅读统计（阅读器里的「阅读统计」弹窗用）。只用已经记录的数据：阅读秒数、读过的日期、已读章节和已读字数。
class BookStats {
  const BookStats({
    required this.seconds,
    required this.perDay,
    required this.days,
    required this.readChapters,
    required this.totalChapters,
    required this.readChars,
    required this.notes,
  });

  /// 累计阅读秒数
  final int seconds;

  /// 每天读了多少秒（`yyyy-MM-dd`，只含有记录的日子）
  final Map<String, int> perDay;

  /// 读过的日期，升序
  final List<String> days;
  final int readChapters;
  final int totalChapters;

  /// 读完的章节字数之和
  final int readChars;

  /// 高亮和笔记条数
  final int notes;

  String? get firstDay => days.isEmpty ? null : days.first;
  String? get lastDay => days.isEmpty ? null : days.last;

  /// 单日读得最久的那天；没有按天记录时为 null
  ({String day, int seconds})? get bestDay {
    ({String day, int seconds})? best;
    for (final e in perDay.entries) {
      if (best == null || e.value > best.seconds) best = (day: e.key, seconds: e.value);
    }
    return best;
  }

  /// 字/分钟；读得太少（不到 1 分钟或没读完一章）时为 null
  int? get charsPerMinute => seconds < 60 || readChars <= 0 ? null : (readChars * 60 / seconds).round();

  /// 把章节里按天记的秒数加成每天的总数。
  static Map<String, int> sumPerDay(Map<String, Map<String, int>> chapterSeconds) {
    final out = <String, int>{};
    for (final days in chapterSeconds.values) {
      for (final e in days.entries) {
        out[e.key] = (out[e.key] ?? 0) + e.value;
      }
    }
    return out;
  }

  static BookStats load(String aid, {required int totalChapters}) {
    final view = ReadingStatsView();
    final perDay = sumPerDay(view.chapterSeconds(aid));
    final days = {...view.bookDays(aid), ...perDay.keys}.toList()..sort();
    return BookStats(
      seconds: view.perBook()[aid] ?? 0,
      perDay: perDay,
      days: days,
      readChapters: ReadState.readCount(aid),
      totalChapters: totalChapters,
      readChars: ReadState.readChars(aid),
      notes: HighlightStore.all(aid).length + RuleNotes.forBook(aid).length,
    );
  }
}

/// `2026-12-10` → `26/12/10`
String shortDay(String day) {
  final p = day.split('-');
  if (p.length != 3 || p[0].length < 2) return day;
  return '${p[0].substring(p[0].length - 2)}/${p[1]}/${p[2]}';
}

/// 12345 → `1.2 万字`，999 → `999 字`
String formatChars(int chars) => chars >= 10000 ? '${(chars / 10000).toStringAsFixed(1)} 万字' : '$chars 字';

Future<void> showReaderStatsDialog(
  BuildContext context, {
  required String aid,
  required String title,
  required String author,
  required String cover,
  required int totalChapters,
  required double progress,
  required ReaderPalette palette,
  required Color accent,
}) {
  final theme = readerThemeData(Theme.of(context), palette, accent);
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.45),
    builder: (_) => Theme(
      data: theme,
      child: ReaderStatsDialog(
        stats: BookStats.load(aid, totalChapters: totalChapters),
        aid: aid,
        title: title,
        author: author,
        cover: cover,
        progress: progress,
        palette: palette,
        accent: accent,
      ),
    ),
  );
}

class ReaderStatsDialog extends ConsumerWidget {
  const ReaderStatsDialog({
    super.key,
    required this.stats,
    required this.aid,
    required this.title,
    required this.author,
    required this.cover,
    required this.progress,
    required this.palette,
    required this.accent,
  });

  final BookStats stats;
  final String aid;
  final String title;
  final String author;
  final String cover;

  /// 全书进度 0~1
  final double progress;
  final ReaderPalette palette;
  final Color accent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final size = MediaQuery.sizeOf(context);
    final narrow = size.width < 720 || size.height < 600 || MediaQuery.textScalerOf(context).scale(14) > 18;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: narrow ? const EdgeInsets.symmetric(horizontal: 12, vertical: 32) : const EdgeInsets.symmetric(horizontal: 32, vertical: 40),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 860, maxHeight: (size.height - 80).clamp(360, 600).toDouble()),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: DecoratedBox(
            decoration: BoxDecoration(color: Color.alphaBlend(palette.fg.withValues(alpha: 0.03), palette.bg)),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!narrow) SizedBox(width: 280, child: _BookPanel(dialog: this)),
                Expanded(child: _StatsPanel(dialog: this)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BookPanel extends ConsumerWidget {
  const _BookPanel({required this.dialog});

  final ReaderStatsDialog dialog;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = dialog;
    final tint = d.cover.isEmpty ? null : (savedCoverColor(d.cover) ?? ref.watch(coverColorProvider(d.cover)).value);
    final base = tint ?? d.accent;
    const fg = Colors.white;
    final dim = Colors.white.withValues(alpha: 0.72);
    final percent = (d.progress * 100).clamp(0, 100);
    TextStyle row(bool value) => TextStyle(fontSize: 14, color: value ? fg : dim, fontWeight: value ? FontWeight.w600 : null);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.lerp(base, Colors.white, 0.18)!, Color.lerp(base, Colors.black, 0.35)!],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: SizedBox(
                width: 120,
                height: 168,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 16, offset: Offset(0, 6))],
                  ),
                  child: CoverImage(d.cover, aid: d.aid),
                ),
              ),
            ),
            const SizedBox(height: 20),
            Text(d.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 18, height: 1.3, fontWeight: FontWeight.w700, color: fg)),
            if (d.author.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(d.author, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: dim)),
            ],
            const SizedBox(height: 20),
            Row(
              children: [
                Text('阅读进度', style: TextStyle(fontSize: 13, color: dim)),
                const Spacer(),
                Text('读到 ${percent.toStringAsFixed(1)}%', style: const TextStyle(fontSize: 13, color: fg, fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: d.progress.clamp(0, 1).toDouble(),
                minHeight: 5,
                color: fg,
                backgroundColor: Colors.white.withValues(alpha: 0.25),
              ),
            ),
            const Spacer(),
            for (final (label, value) in [
              ('阅读时长', ReadingStats.formatDuration(d.stats.seconds)),
              ('已读字数', formatChars(d.stats.readChars)),
              ('开始阅读', d.stats.firstDay ?? '—'),
            ])
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Row(children: [Text(label, style: row(false)), const Spacer(), Text(value, style: row(true))]),
              ),
          ],
        ),
      ),
    );
  }
}

class _StatsPanel extends StatelessWidget {
  const _StatsPanel({required this.dialog});

  final ReaderStatsDialog dialog;

  @override
  Widget build(BuildContext context) {
    final s = dialog.stats;
    final fg = dialog.palette.fg;
    final best = s.bestDay;
    final speed = s.charsPerMinute;
    final cards = <(IconData, String, String, String)>[
      (Icons.menu_book_outlined, '已读章节', '${s.readChapters} 章', '共 ${s.totalChapters} 章'),
      (Icons.schedule_rounded, '累计时长', ReadingStats.formatDuration(s.seconds), s.firstDay == null ? '还没有记录' : '${shortDay(s.firstDay!)} 开始阅读'),
      (Icons.calendar_today_outlined, '阅读天数', '${s.days.length} 天', s.lastDay == null ? '—' : '上次阅读 · ${shortDay(s.lastDay!)}'),
      (Icons.emoji_events_outlined, '单日阅读最久', best == null ? '—' : ReadingStats.formatDuration(best.seconds), best == null ? '—' : shortDay(best.day)),
      (Icons.article_outlined, '阅读字数', formatChars(s.readChars), '读完的章节'),
      (Icons.speed_rounded, '阅读速度', speed == null ? '—' : '$speed 字/分钟', speed == null ? '读得还不够多' : '按读完的章节估算'),
      (Icons.edit_note_rounded, '笔记数量', '${s.notes} 条', '高亮和备注'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 18, 12, 0),
          child: Row(
            children: [
              Text('阅读统计', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: fg)),
              const Spacer(),
              IconButton(tooltip: hz(context, '关闭'), icon: Icon(Icons.close_rounded, color: fg.withValues(alpha: 0.7)), onPressed: () => Navigator.pop(context)),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(28, 12, 28, 24),
            children: [
              LayoutBuilder(
                builder: (context, c) {
                  final columns = c.maxWidth >= 520 ? 4 : 2;
                  final w = (c.maxWidth - 16 * (columns - 1)) / columns;
                  return Wrap(
                    spacing: 16,
                    runSpacing: 22,
                    children: [for (final card in cards) SizedBox(width: w, child: _StatCard(card: card, fg: fg))],
                  );
                },
              ),
              const SizedBox(height: 24),
              Divider(height: 1, color: fg.withValues(alpha: 0.1)),
              const SizedBox(height: 20),
              Text('每日阅读', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: fg)),
              const SizedBox(height: 12),
              ..._daily(context, s, fg),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _daily(BuildContext context, BookStats s, Color fg) {
    if (s.perDay.isEmpty) {
      return [Text('还没有按天的阅读记录', style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.55)))];
    }
    final days = s.perDay.keys.toList()..sort((a, b) => b.compareTo(a));
    final max = s.perDay.values.fold(1, (a, b) => b > a ? b : a);
    final out = <Widget>[];
    String? month;
    for (final day in days) {
      final m = day.length >= 7 ? day.substring(0, 7) : day;
      if (m != month) {
        month = m;
        final total = s.perDay.entries.where((e) => e.key.startsWith(m)).fold(0, (a, e) => a + e.value);
        final parts = m.split('-');
        final label = parts.length == 2 ? '${parts[0]} 年 ${int.tryParse(parts[1]) ?? parts[1]} 月' : m;
        out.add(
          Padding(
            padding: EdgeInsets.only(top: out.isEmpty ? 0 : 14, bottom: 8),
            child: Text('$label · ${ReadingStats.formatDuration(total)}', style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.6))),
          ),
        );
      }
      final seconds = s.perDay[day]!;
      out.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 30,
              child: Stack(
                children: [
                  Positioned.fill(child: ColoredBox(color: fg.withValues(alpha: 0.06))),
                  FractionallySizedBox(
                    widthFactor: (seconds / max).clamp(0.04, 1).toDouble(),
                    heightFactor: 1,
                    child: ColoredBox(color: dialog.accent.withValues(alpha: 0.28)),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        Text('${int.tryParse(day.substring(day.length - 2)) ?? day} 日', style: TextStyle(fontSize: 12, color: fg)),
                        const Spacer(),
                        Text(ReadingStats.formatDuration(seconds), style: TextStyle(fontSize: 12, color: fg, fontFeatures: const [FontFeature.tabularFigures()])),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return out;
  }
}

class _StatCard extends StatelessWidget {
  const _StatCard({required this.card, required this.fg});

  final (IconData, String, String, String) card;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    final (icon, label, value, sub) = card;
    final dim = fg.withValues(alpha: 0.55);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 15, color: dim),
            const SizedBox(width: 5),
            Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: dim))),
          ],
        ),
        const SizedBox(height: 6),
        Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600, color: fg)),
        const SizedBox(height: 4),
        Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: dim)),
      ],
    );
  }
}
