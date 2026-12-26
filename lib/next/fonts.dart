import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'theme.dart';

/// 阅读器字体：系统默认 / 衬线 / 自己选的字体文件（ttf、otf、ttc）。
/// 选的文件复制到应用目录，每次选择换一个新的字体名，避免旧字体被缓存。
class FontStore {
  FontStore._();

  static Box get _box => Hive.box('session');

  static String? get customFamily => _box.get('font:family') as String?;

  static (String, String)? _loaded;
  static (String, String)? _failed;
  static (String, String)? _loadingKey;
  static Future<void>? _loading;

  static (String, String)? get _saved {
    final family = customFamily;
    final path = _box.get('font:path') as String?;
    final key = family == null || path == null ? null : (family, path);
    if (_failed != key) _failed = null;
    return key;
  }

  static void scheduleLoadSaved() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      SchedulerBinding.instance.scheduleTask(loadSaved, Priority.idle).ignore();
    });
  }

  /// 启动时仅在当前阅读字体就是自选字体（`r.font == 2`）时才读取并加载字体文件；
  /// 否则跳过磁盘读取直接置 [ready] 为 true，避免启动空读十几 MB 字体文件。
  static Future<void> loadSaved() async {
    if ((_box.get('r.font') as int?) != 2) {
      ready.value = true;
      return;
    }
    await ensureLoaded();
  }

  /// 幂等按需加载已保存的自选字体文件（供启动或用户稍后切回 `font == 2` 时调用）。
  /// 加载前将 [ready] 置为 false，加载完成（或无需加载/失败回退）后置为 true。
  static Future<void> ensureLoaded() async {
    final key = _saved;
    if (key == null || _loaded == key || _failed == key) {
      ready.value = true;
      return;
    }
    if (_loadingKey == key) return _loading;
    _loadingKey = key;
    ready.value = false;
    final task = () async {
      try {
        final bytes = await File(key.$2).readAsBytes();
        await _load(key.$1, bytes);
        if (_loadingKey == key && _saved == key) _loaded = key;
      } catch (_) {
        if (_loadingKey == key && Hive.isBoxOpen('session') && _saved == key) _failed = key;
      }
    }();
    _loading = task;
    try {
      await task;
    } finally {
      if (identical(_loading, task)) {
        _loading = null;
        _loadingKey = null;
        ready.value = true;
      }
    }
  }

  /// 上次选的字体加载完了（或者没有要加载的）
  static final ready = ValueNotifier<bool>(false);

  static Future<void> _load(String family, Uint8List bytes) async {
    // 部分引擎解析失败时仍回调成功，必须在注册和替换旧文件前验证字体结构。
    final data = ByteData.sublistView(bytes);
    _validateSfnt(data);
    final loader = FontLoader(family)..addFont(Future.value(data));
    await loader.load();
  }

  static void _validateSfnt(ByteData data) {
    const invalid = FormatException('无效的字体文件');
    final size = data.lengthInBytes;
    if (size < 12) throw invalid;
    final faces = <int>{};
    final ranges = <(int, int)>[];
    var headerEnd = 0;
    if (data.getUint32(0) == 0x74746366) { // ttcf
      final version = data.getUint32(4), count = data.getUint32(8);
      if (version != 0x10000 && version != 0x20000) throw invalid;
      headerEnd = 12 + count * 4 + (version == 0x20000 ? 12 : 0);
      if (count == 0 || headerEnd + 12 * count > size) throw invalid;
      ranges.add((0, headerEnd));
      for (var i = 0; i < count; i++) {
        final face = data.getUint32(12 + 4 * i);
        if (face < headerEnd || face % 4 != 0 || face + 12 > size || !faces.add(face)) throw invalid;
      }
      if (version == 0x20000) {
        final tag = data.getUint32(headerEnd - 12), length = data.getUint32(headerEnd - 8), offset = data.getUint32(headerEnd - 4);
        if (tag != 0 || length != 0 || offset != 0) {
          if (tag != 0x44534947 || length < 8 || offset % 4 != 0 || offset + length > size) throw invalid; // DSIG
          ranges.add((offset, offset + length));
        }
      }
    } else {
      faces.add(0);
    }

    // TTC 表偏移从文件开头起算，表可以位于某个目录之前。不同字体可共享完整的同名表，
    // 其余区域（包括集合头、签名、各字体目录）均不能重叠。
    final seen = <(String, int, int)>{};
    for (final face in faces) {
      final type = data.getUint32(face);
      if (!const {0x00010000, 0x4f54544f, 0x74727565}.contains(type)) throw invalid;
      final count = data.getUint16(face + 4);
      final end = face + 12 + count * 16;
      if (count == 0 || count > 4095 || end > size) throw invalid;
      ranges.add((face, end));
      final tables = <String, ByteData>{};
      for (var i = 0; i < count; i++) {
        final at = face + 12 + i * 16;
        final name = String.fromCharCodes(data.buffer.asUint8List(data.offsetInBytes + at, 4));
        final offset = data.getUint32(at + 8), length = data.getUint32(at + 12);
        if (tables.containsKey(name) || offset % 4 != 0 || offset < (face == 0 ? end : headerEnd) || offset + length > size) throw invalid;
        if (length > 0 && seen.add((name, offset, length))) ranges.add((offset, offset + length));
        tables[name] = ByteData.sublistView(data, offset, offset + length);
      }
      _validateTables(type, tables);
    }
    ranges.sort((a, b) => a.$1.compareTo(b.$1));
    for (var i = 1; i < ranges.length; i++) {
      if (ranges[i - 1].$2 > ranges[i].$1) throw invalid;
    }
  }

  static void _validateTables(int type, Map<String, ByteData> tables) {
    const invalid = FormatException('无效的字体文件');
    ByteData table(String name, int min) {
      final t = tables[name];
      if (t == null || t.lengthInBytes < min) throw invalid;
      return t;
    }

    final head = table('head', 54);
    final units = head.getUint16(18);
    if (head.getUint32(0) != 0x10000 || head.getUint32(12) != 0x5f0f3cf5 || units < 16 || units > 16384) throw invalid;
    final otf = type == 0x4f54544f;
    final maxp = table('maxp', otf ? 6 : 32);
    final glyphs = maxp.getUint16(4);
    if (glyphs == 0 || maxp.getUint32(0) != (otf ? 0x5000 : 0x10000)) throw invalid;
    final metrics = table('hhea', 36).getUint16(34);
    if (metrics == 0 || metrics > glyphs) throw invalid;
    table('hmtx', 4 * metrics + 2 * (glyphs - metrics));
    final name = table('name', 18);
    final records = name.getUint16(2), strings = name.getUint16(4);
    if (name.getUint16(0) > 1 || records == 0 || strings < 6 + 12 * records || strings >= name.lengthInBytes) throw invalid;
    for (var i = 0; i < records; i++) {
      final at = 6 + 12 * i;
      if (strings + name.getUint16(at + 8) + name.getUint16(at + 10) > name.lengthInBytes) throw invalid;
    }
    final cmap = table('cmap', 18);
    final maps = cmap.getUint16(2);
    if (cmap.getUint16(0) != 0 || maps == 0 || 4 + 8 * maps > cmap.lengthInBytes) throw invalid;
    var hasMapping = false;
    for (var i = 0; i < maps; i++) {
      final at = cmap.getUint32(8 + 8 * i);
      if (at < 4 + 8 * maps || at + 6 > cmap.lengthInBytes) throw invalid;
      final format = cmap.getUint16(at);
      final min = switch (format) { 0 => 262, 2 => 526, 4 => 24, 6 => 10, 8 => 8208, 10 => 20, 12 || 13 => 16, 14 => 10, _ => 0 };
      if (min == 0) continue;
      if (at + min > cmap.lengthInBytes) throw invalid;
      final length = format < 8 ? cmap.getUint16(at + 2) : cmap.getUint32(at + (format == 14 ? 2 : 4));
      if (length < min || at + length > cmap.lengthInBytes) throw invalid;
      if (format != 14) hasMapping = true;
    }
    if (!hasMapping) throw invalid;

    final cff2 = tables.containsKey('CFF2');
    if (otf) {
      if (tables.containsKey('glyf') || tables.containsKey('loca') || cff2 == tables.containsKey('CFF ')) throw invalid;
      _validateCff(table(cff2 ? 'CFF2' : 'CFF ', 5), glyphs, cff2);
      return;
    }
    if (cff2 || tables.containsKey('CFF ')) throw invalid;
    final format = head.getInt16(50);
    if (format != 0 && format != 1) throw invalid;
    final glyf = table('glyf', 10);
    final loca = table('loca', (glyphs + 1) * (format == 0 ? 2 : 4));
    var previous = 0;
    for (var i = 0; i <= glyphs; i++) {
      // 短偏移以两字节为单位。空字形的相邻偏移可以相同。
      final offset = format == 0 ? 2 * loca.getUint16(i * 2) : loca.getUint32(i * 4);
      if ((i == 0 && offset != 0) || offset > glyf.lengthInBytes || (offset != previous && offset - previous < 10)) throw invalid;
      previous = offset;
    }
    if (previous == 0) throw invalid;
  }

  /// CFF 不使用 loca，通过顶层字典的 CharStrings 索引定位各字形。
  static void _validateCff(ByteData data, int glyphs, bool cff2) {
    const invalid = FormatException('无效的 CFF 字形表');
    final size = data.lengthInBytes;
    if (data.getUint8(0) != (cff2 ? 2 : 1) || data.getUint8(1) != 0) throw invalid;
    final header = data.getUint8(2);
    if (header < (cff2 ? 5 : 4) || header >= size) throw invalid;
    if (!cff2 && (data.getUint8(3) < 1 || data.getUint8(3) > 4)) throw invalid;
    // INDEX 偏移从 1 开始，最后一项指向数据尾部。
    (int, int) index(int at, int expected) {
      final width = cff2 ? 4 : 2;
      if (at + width >= size || (cff2 ? data.getUint32(at) : data.getUint16(at)) != expected) throw invalid;
      final stride = data.getUint8(at + width);
      var pos = at + width + 1;
      final base = pos + (expected + 1) * stride;
      if (stride < 1 || stride > 4 || base > size) throw invalid;
      var last = 1;
      for (var i = 0; i <= expected; i++) {
        var offset = 0;
        for (var j = 0; j < stride; j++) {
          offset = (offset << 8) | data.getUint8(pos++);
        }
        if ((i == 0 && offset != 1) || offset < last || base + offset - 1 > size) throw invalid;
        last = offset;
      }
      return (base, base + last - 1);
    }

    final (start, end) = cff2 ? (header, header + data.getUint16(3)) : index(index(header, 1).$2, 1);
    if (end > size) throw invalid;
    int? value;
    var pos = start;
    while (pos < end) {
      final op = data.getUint8(pos++);
      if (op == 17) {
        if (value == null || value < end) throw invalid;
        final (begin, limit) = index(value, glyphs);
        if (begin == limit) throw invalid;
        return;
      }
      // 只需要读取可能表示 CharStrings 偏移的正整数，跳过其他操作数和转义操作符。
      value = null;
      if (op >= 32 && op <= 246) {
        value = op - 139;
      } else if (op >= 247 && op <= 250 && pos < end) {
        value = (op - 247) * 256 + data.getUint8(pos++) + 108;
      } else if (op == 28 && pos + 2 <= end) {
        value = data.getInt16(pos);
        pos += 2;
      } else if (op == 29 && pos + 4 <= end) {
        value = data.getInt32(pos);
        pos += 4;
      } else if (op == 30) {
        while (pos < end) {
          final pair = data.getUint8(pos++);
          if (pair >> 4 == 15 || pair & 15 == 15) break;
        }
      } else if (op == 12 || (op >= 251 && op <= 254)) {
        pos++;
      }
    }
    throw invalid;
  }

  /// 弹出文件选择器并加载；用户取消返回 false。
  static Future<bool> pick() async {
    final file = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['ttf', 'otf', 'ttc']);
    final src = file?.path;
    if (src == null) return false;
    final old = _box.get('font:path') as String?;
    File? pending;
    try {
      final dir = Directory(p.join((await getApplicationSupportDirectory()).path, 'font'));
      await dir.create(recursive: true);
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final dest = File(p.join(dir.path, 'font_$stamp${p.extension(src)}'));
      pending = await dest.create(exclusive: true);
      await File(src).copy(dest.path);
      final family = 'ReaderFont$stamp';
      await _load(family, await dest.readAsBytes());
      if (_box.get('font:path') != old) return false;
      await _box.putAll({'font:path': dest.path, 'font:family': family});
      pending = null;
      _failed = null;
      _loaded = (family, dest.path);
      ready.value = true;
      if (old != null && p.equals(p.dirname(old), dir.path) && _box.get('font:path') != old) {
        try {
          await File(old).delete();
        } catch (_) {}
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      if (pending != null) {
        try {
          await pending.delete();
        } catch (_) {}
      }
    }
  }

  /// 字体选项：编号 → 显示名。0 系统默认 1 系统衬线 2 自选文件 3 霞鹜文楷 4 思源宋体。
  static const names = {0: '系统默认', 1: '系统衬线', 3: '霞鹜文楷', 4: '思源宋体', 2: '自选字体'};

  /// 没有自选字体时按系统默认。内置字体只含常用字，缺的字回退到系统字体。
  static ({String? family, List<String>? fallback}) resolve(int font) {
    if (font == 2) {
      final key = _saved;
      if (key != null && _failed != key) {
        if (_loaded != key && _loadingKey != key) Future.microtask(ensureLoaded);
        return (family: key.$1, fallback: null);
      }
    }
    return switch (font) {
      1 => (family: null, fallback: kSerifFallback),
      3 => (family: 'LXGWWenKai', fallback: kSerifFallback),
      4 => (family: 'NotoSerifSCBundled', fallback: kSerifFallback),
      _ => (family: null, fallback: null),
    };
  }
}
