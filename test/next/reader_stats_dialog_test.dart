import 'package:ark_novel/next/reader/reader_stats_dialog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('按章节的每日秒数合成每天总数，找出读得最久的一天', () {
    final perDay = BookStats.sumPerDay({
      'a': {'2026-12-10': 600, '2026-12-11': 120},
      'b': {'2026-12-10': 960},
    });
    expect(perDay, {'2026-12-10': 1560, '2026-12-11': 120});
    final s = BookStats(seconds: 1680, perDay: perDay, days: const ['2026-12-10', '2026-12-11'], readChapters: 6, totalChapters: 141, readChars: 8400, notes: 0);
    expect(s.bestDay, (day: '2026-12-10', seconds: 1560));
    expect(s.firstDay, '2026-12-10');
    expect(s.lastDay, '2026-12-11');
    expect(s.charsPerMinute, 300);
  });

  test('读得太少时不估算速度，没有按天记录时没有最久的一天', () {
    const s = BookStats(seconds: 30, perDay: {}, days: [], readChapters: 0, totalChapters: 10, readChars: 500, notes: 0);
    expect(s.charsPerMinute, isNull);
    expect(s.bestDay, isNull);
    expect(s.firstDay, isNull);
  });

  test('日期和字数的显示格式', () {
    expect(shortDay('2026-12-10'), '26/12/10');
    expect(formatChars(999), '999 字');
    expect(formatChars(11234), '1.1 万字');
  });
}
