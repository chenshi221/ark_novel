import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart' show Color, ThemeMode;
import 'package:flutter/services.dart' show MethodChannel, MissingPluginException, rootBundle;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'history.dart';
import 'image_cache.dart';
import 'routes.dart';
import 'theme.dart';
import 'volume_covers.dart';

/// 安卓桌面小组件「继续阅读」（原生部分是 android/.../ReadingWidget.kt）：最近读的 4 本封面，颜色跟着 App 的配色。
/// 小组件自己不跑 Dart，App 里数据变了就把要显示的写一份给它。
class ReadingWidget {
  ReadingWidget._();

  static const _channel = MethodChannel('ark/widget');
  static StreamController<Uri>? _clickController;
  static bool _handlerRegistered = false;
  static int _refreshId = 0;
  static int _lastLaunchId = 0;
  static Future<void>? _receiving;

  @visibleForTesting
  static bool? supportedOverride;

  static bool get supported => supportedOverride ?? (!kIsWeb && Platform.isAndroid);

  /// 变动后的刷新会防抖两秒，等待期间也不能再写入旧历史。
  static void invalidatePendingRefresh() => _refreshId++;

  static Future<void> push(VolumeCoverQueue covers, ImageStore images, AppPalette palette, ThemeMode mode) async {
    if (!supported) return;
    final request = ++_refreshId;
    try {
      final books = <Map<String, Object>>[];
      for (final h in ReadingHistory.latest(limit: 4)) {
        final (:url, :crop) = splitCrop(covers.bookCover(h.aid, h.img));
        final path = await _coverPath(images, url);
        if (request != _refreshId) return;
        books.add({'aid': h.aid, 'cid': h.cid, 'cover': path, if (crop != null) 'crop': [crop.left, crop.top, crop.width, crop.height]});
      }
      final icon = palette.art == null ? null : await _icon(palette.art!);
      if (request != _refreshId) return;
      await _channel.invokeMethod<void>('saveAll', <String, String?>{
        'books': jsonEncode(books),
        'mode': switch (mode) {
          ThemeMode.light => 'light',
          ThemeMode.dark => 'dark',
          ThemeMode.system => 'system',
        },
        'bgLight': _hex(palette.cardLight),
        'bgDark': _hex(palette.cardDark),
        'accentLight': _hex(palette.accentLight),
        'accentDark': _hex(palette.accentDark),
        'subLight': _hex(AppColors.inkSoft),
        'subDark': _hex(AppColors.paperSoft),
        'icon': icon,
      });
      if (request != _refreshId) return;
      await _channel.invokeMethod<void>('updateWidget');
    } catch (_) {} // 小组件更新失败不影响 App
  }

  /// 同一点击可能同时触发通道推送和前台恢复。主界面切换时 [accept] 可拒收，留给新界面重新读取。
  static Future<Uri?> initialUri({bool Function(Uri uri)? accept}) => receiveLaunch(accept ?? (_) => true);

  /// 切换书籍时旧阅读器退出需要等待动画。串行接收，确保并发的唤醒不会同时处理同一队首。
  static Future<Uri?> receiveLaunch(FutureOr<bool> Function(Uri uri) accept) async {
    if (!supported) return null;
    final previous = _receiving;
    final done = Completer<void>();
    _receiving = done.future;
    try {
      if (previous != null) await previous;
      final raw = await _channel.invokeMethod<Object?>('getInitialUri');
      final (id, text) = switch (raw) {
        {'id': final int id, 'uri': final String text} => (id, text),
        final String text => (null, text),
        _ => (null, ''),
      };
      final uri = text.isEmpty ? null : Uri.tryParse(text);
      if (uri == null) return null;
      final duplicate = id != null && id <= _lastLaunchId;
      if (!duplicate && !await accept(uri)) return null;
      if (id != null) {
        if (!duplicate) _lastLaunchId = id;
        // 通道在确认前断开时，下次重新确认，避免跳转两次。原生侧按编号匹配，旧确认不会清掉新点击。
        await _channel.invokeMethod<void>('ackWidgetLaunch', id).catchError((_) {});
      }
      return duplicate ? null : uri;
    } catch (_) {
      return null;
    } finally {
      if (identical(_receiving, done.future)) _receiving = null;
      done.complete();
    }
  }

  /// App 在后台/前台运行期间点击桌面小组件触发的链接流。
  static Stream<Uri> get clicked {
    if (!supported) return const Stream.empty();
    _clickController ??= StreamController<Uri>.broadcast(onListen: _ensureHandler, onCancel: _clearHandler);
    return _clickController!.stream;
  }

  static void _ensureHandler() {
    if (_handlerRegistered) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'onWidgetClick') throw MissingPluginException();
      final raw = call.arguments as String?;
      final uri = raw == null || raw.isEmpty ? null : Uri.tryParse(raw);
      if (uri != null) _clickController?.add(uri);
    });
  }

  static void _clearHandler() {
    if (!_handlerRegistered) return;
    _handlerRegistered = false;
    _channel.setMethodCallHandler(null);
  }

  static Future<String> _coverPath(ImageStore images, String url) => url.isEmpty ? Future.value('') : images.path(url).catchError((_) => '');

  static String _hex(Color c) => '#${c.toARGB32().toRadixString(16).padLeft(8, '0')}';

  /// 角色主题：标题前放书架导航图标那张角色图。资源在安装包里，原生那边读不到，拷一份到 App 目录
  static Future<String> _icon(String art) async {
    final f = File(p.join((await getApplicationSupportDirectory()).path, 'widget_$art.webp'));
    if (!await f.exists()) await f.writeAsBytes((await rootBundle.load('assets/theme/${art}_1.webp')).buffer.asUint8List());
    return f.path;
  }

  /// 点小组件打开的链接 → App 里的路由：ark://reader/aid/cid、ark://updates、ark://shelf
  static String? route(Uri? uri) => switch (uri) {
    Uri(scheme: 'ark', host: 'reader', pathSegments: [final aid, final cid]) => Routes.reader(aid, cid),
    Uri(scheme: 'ark', host: 'updates') => Routes.updates,
    Uri(scheme: 'ark', host: 'shelf') => Routes.bookshelf,
    _ => null,
  };
}
