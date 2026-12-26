import 'package:hive_ce_flutter/hive_flutter.dart';

import 'incognito.dart';
import 'sync_merge.dart';
import 'sync_validation.dart';

class HistoryEntry {
  const HistoryEntry({required this.aid, required this.title, required this.img, required this.cid, required this.chapter, required this.time});

  final String aid;
  final String title;
  final String img;
  final String cid;
  final String chapter;
  final DateTime time;
}

/// 阅读历史：每本书一条，记最后读到的章节和时间，新的在前，最多 300 本。
class ReadingHistory {
  ReadingHistory._();

  static Box get _box => Hive.box('session');

  static HistoryEntry _parse(Map e) => HistoryEntry(
    aid: e['aid'] as String,
    title: e['title'] as String,
    img: e['img'] as String,
    cid: e['cid'] as String,
    chapter: e['chapter'] as String,
    time: DateTime.fromMillisecondsSinceEpoch(e['time'] as int),
  );

  static Iterable<Map> get _rows => validRows(_box.get('history2'), validHistory);

  /// 仅反序列化最近 [limit] 条有效历史，避免续读卡片/桌面小组件全表解析 300 条。
  static List<HistoryEntry> latest({int limit = 1}) => limit <= 0 ? const [] : _rows.take(limit).map(_parse).toList();

  static List<HistoryEntry> all() => _rows.map(_parse).toList();

  /// 阅读历史和进度可能分别同步，只取与续读位置匹配的章节名，切书时不解析整份历史。
  static String? chapterFor(String aid, String cid) {
    for (final row in _rows) {
      if (row['aid'] != aid) continue;
      final chapter = row['chapter'];
      if (row['cid'] != cid || chapter is! String) return null;
      final title = chapter.trim();
      return title.isEmpty ? null : title;
    }
    return null;
  }

  static Future<void> record(String aid, String title, String img, String cid, String chapter) {
    if (Incognito.on) return Future.value();
    return _record(aid, title, img, cid, chapter);
  }

  static Future<void> _record(String aid, String title, String img, String cid, String chapter) {
    var time = DateTime.now().millisecondsSinceEpoch;
    void after(Object? at) {
      if (at is int && at >= time && at < 8640000000000000) time = at + 1;
    }

    // 同一毫秒连续阅读、其他设备时钟超前以及撤销时都要生成严格更新的版本。
    final tomb = _box.get('sync:tomb');
    if (tomb is Map) {
      after(tomb['h:*']);
      after(tomb['h:$aid']);
    }
    final rest = <Map>[];
    for (final row in _rows) {
      if (row['aid'] == aid) {
        after(row['time']);
      } else {
        rest.add(row);
      }
    }
    return _box.put('history2', [
      {'aid': aid, 'title': title, 'img': img, 'cid': cid, 'chapter': chapter, 'time': time},
      ...rest,
    ].take(300).toList());
  }

  /// 页面持有的是旧版本时不删。返回本批次实际写入的墓碑时间，供撤销校验。
  static Future<int?> remove(String aid, {int? expectedTime}) => _delete(aid, expectedTime: expectedTime);

  static Future<void> clear() => _delete(null);

  static int? get clearedAt => (_box.get('sync:tomb') as Map?)?['h:*'] as int?;

  /// 删除可能已经同步出去，保留墓碑并发布更新的记录。后续清空、删除或重新阅读优先。
  static Future<void> restore(HistoryEntry entry, {required int deletedAt, required int? clearAt}) async {
    final tomb = _box.get('sync:tomb');
    if (tomb is! Map || tomb['h:${entry.aid}'] != deletedAt || tomb['h:*'] != clearAt || _rows.any((row) => row['aid'] == entry.aid)) return;
    await _record(entry.aid, entry.title, entry.img, entry.cid, entry.chapter);
  }

  static Future<int?> _delete(String? aid, {int? expectedTime}) async {
    final minimum = <String, int>{if (aid == null) 'h:*': 0 else 'h:$aid': 0};
    final keep = <Map>[];
    var found = false;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final row in _rows) {
      if (aid != null && row['aid'] != aid) {
        keep.add(row);
        continue;
      }
      final key = 'h:${row['aid']}';
      final time = row['time'] as int;
      if (expectedTime != null && time != expectedTime) return null;
      found = true;
      // 清空时仅给时钟超前的书补单独墓碑，避免误删其他设备随后新读的书。
      if (time > (minimum[key] ?? now)) minimum[key] = time;
    }
    if (expectedTime != null && !found) return null;
    final tomb = await SyncMerge.writeWithTombstones(minimum.keys, {'history2': keep}, minimumTimes: minimum);
    return tomb[aid == null ? 'h:*' : 'h:$aid'];
  }
}
