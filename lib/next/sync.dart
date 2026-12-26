import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show ValueNotifier, compute, debugPrint, kIsWeb, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';

import 'app_prefs.dart';
import 'avatar.dart';
import 'diag_log.dart';
import 'meta_cache.dart';
import 'note_versions.dart' show persistentSyncDeviceId;
import 'session.dart' show sharedHttpAdapterProvider;
import 'sync_merge.dart';
import 'sync_validation.dart';
import 'webdav_client.dart';

export 'sync_merge.dart' show LocalSyncExpiredException, StaleSnapshotException;
export 'webdav_client.dart' show SyncException, WebDavClient, WebDavFileEntry, isLanHost, webDavViaProxyKey;

const _jsonComputeThreshold = 64 * 1024;
const _etagMetaKey = 'sync_meta:etags';
const _weakMetadataLifetime = Duration(hours: 1);

typedef _Endpoint = ({String url, String user, String folder});

dynamic _decodeJsonDynamic(String text) => jsonDecode(text);

String _fnvPairHash(String text) {
  final bytes = utf8.encode(text);
  String hash(int seed) {
    var h = seed;
    for (final b in bytes) {
      h = ((h ^ b) * 0x01000193) & 0xFFFFFFFF;
    }
    return h.toRadixString(16).padLeft(8, '0');
  }

  return '${bytes.length}:${hash(0x811c9dc5)}${hash(0x9747b28c)}';
}

({String json, String fingerprint}) _encodeSnapshotTask(Map<String, dynamic> snap) {
  final at = snap['at'];
  final withoutAt = Map<String, dynamic>.of(snap)..remove('at');
  final body = jsonEncode(withoutAt);
  final fp = _fnvPairHash(body);
  final json = (at is int && body.startsWith('{'))
      ? (body == '{}' ? '{"at":$at}' : '{"at":$at,${body.substring(1)}')
      : jsonEncode(snap);
  return (json: json, fingerprint: fp);
}

bool _looksLargeSnapshot(Map<String, dynamic> snap) {
  var score = 0;
  void addCollection(Object? v) {
    if (v is Map) {
      score += v.length;
    } else if (v is List) {
      score += v.length;
    }
  }

  for (final k in const ['progress', 'history', 'bookmarks', 'highlights', 'read', 'books', 'vols', 'vcover', 'chars']) {
    addCollection(snap[k]);
    if (score >= 250) return true;
  }
  for (final book in (snap['noteMeta'] as Map? ?? const {}).values) {
    addCollection(book);
    if (score >= 250) return true;
  }
  final upd = snap['updates'];
  if (upd is Map) {
    addCollection(upd['feed']);
    addCollection(upd['known']);
  }
  final stats = snap['stats'];
  if (stats is Map) {
    addCollection(stats['day']);
    addCollection(stats['book']);
    addCollection(stats['ch']);
  }
  return score >= 250;
}

/// 同步：每台设备把自己的数据整份写成 `<文件夹>/<设备ID>.json` 放到 WebDAV（坚果云），
/// 同步时读取其他设备的文件，按下面的规则并入本机。不依赖服务端，只要能 GET / PUT / PROPFIND。
///
/// 合并规则（都是幂等的，重复同步不会翻倍），核心实现见 [SyncMerge]，WebDAV 传输见 [WebDavClient]：
/// - 阅读进度：按时间，新的赢
/// - 阅读历史取每本书最近一次记录。规则按编号合并，本机优先
/// - 正文书签匹配同章 40 字内最近的一枚，插图书签只按精确位置匹配
/// - 已读章节：并集；已读字数、评分：取较大 / 本机没有才用对方的；备注：逐条按版本同步修改和删除，旧设备的无版本备注只补缺失项
/// - 书签、规则的删除靠"墓碑"同步（编号 → 删除时间，留 90 天）；规则的修改按修改时间，新的赢
/// - 阅读统计：其他设备的统计**单独存放**，显示时和本机相加，所以两边同时读也不会互相覆盖
class Sync {
  Sync._();

  static Box get _box => Hive.box('session');

  /// 同步合并完成时通知界面刷新（书架、分类、封面、头像、偏好等）
  static Set<String> changedDomains = const {};
  static final changes = ValueNotifier<int>(0);

  static const _secure = FlutterSecureStorage(mOptions: MacOsOptions(usesDataProtectionKeychain: false)); // 没开发者签名的 Mac 版用不了新式钥匙串（-34018）

  static String get url => (_box.get('sync:url') as String?) ?? 'https://dav.jianguoyun.com/dav/';
  static String get user => (_box.get('sync:user') as String?) ?? '';
  static const defaultFolder = 'ArkNovel';
  static String get folder => (_box.get('sync:folder') as String?) ?? defaultFolder;
  static int get lastSync => (_box.get('sync:last') as int?) ?? 0;
  static bool get configured => user.isNotEmpty;

  @visibleForTesting
  static ({Future<String?> Function() read, Future<void> Function(String) write})? testCredentialStore;

  static bool get _useLocalPass => testCredentialStore == null && (kIsWeb || Platform.isMacOS);
  static _Endpoint get _endpoint => (url: url, user: user, folder: folder);
  static Future<void> _configQueue = Future.value();

  /// 读取、旧密码迁移、保存和创建客户端共用队列。一次失败不能阻塞其后的修正操作。
  static Future<T> _withConfig<T>(Future<T> Function() action) {
    final result = _configQueue.then((_) => action());
    _configQueue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  static Future<String> password() => _withConfig(() => _readPassword(_endpoint));

  // Hive 的 putAll 也可能只写入部分帧。两个存储都把地址和密码放在同一个值内。
  static const _credentialPrefix = 'ark-webdav-v1:';
  static String _credentialScope(_Endpoint endpoint) => jsonEncode([endpoint.url, endpoint.user, endpoint.folder]);
  static String _credential(_Endpoint endpoint, String password) => '$_credentialPrefix${jsonEncode([_credentialScope(endpoint), password])}';

  static String _decodeCredential(_Endpoint endpoint, String? stored) {
    if (stored == null || !stored.startsWith(_credentialPrefix)) return stored ?? ''; // 兼容未带作用域的旧密码。
    final Object? fields;
    try {
      fields = jsonDecode(stored.substring(_credentialPrefix.length));
    } on FormatException {
      throw const SyncException('WebDAV 凭据内容损坏，请重新保存应用密码');
    }
    if (fields is! List || fields.length != 2 || fields.first != _credentialScope(endpoint) || fields.last is! String) {
      throw const SyncException('WebDAV 地址与已保存的凭据不一致，请重新保存应用密码');
    }
    return fields.last as String;
  }

  static Future<String> _readPassword(_Endpoint endpoint) async {
    // 旧版本在安全存储写失败后会把较新的密码放在本地，不能优先取钥匙串中的旧值。
    final local = _box.get('sync:pass') as String?;
    if (local != null) {
      final password = _decodeCredential(endpoint, local);
      if (_useLocalPass && !local.startsWith(_credentialPrefix)) await _box.put('sync:pass', _credential(endpoint, password));
      return password;
    }
    if (_useLocalPass && _box.get('sync:passMoved') == true) return '';
    final String? stored;
    try {
      stored = await (testCredentialStore?.read() ?? _secure.read(key: 'syncPass'));
    } catch (_) {
      throw const SyncException('读取 WebDAV 安全存储失败，请重新保存应用密码');
    }
    final password = _decodeCredential(endpoint, stored);
    if (_useLocalPass) {
      await _box.putAll({if (stored != null) 'sync:pass': _credential(endpoint, password), 'sync:passMoved': true});
    }
    return password;
  }

  static bool _sameOrigin(String previous, String next) {
    if (previous == next) return true;
    final old = Uri.tryParse(previous), target = Uri.tryParse(next);
    return old != null && target != null && old.host.isNotEmpty && old.scheme == target.scheme && old.host == target.host && old.port == target.port;
  }

  /// [pass] 为 null 时从旧作用域重读，空串表示用户主动清空。不能把回填的密码带到另一来源。
  static Future<void> save({required String url, required String user, String? pass, required String folder}) {
    final next = (url: url.trim(), user: user.trim(), folder: folder.trim().isEmpty ? defaultFolder : folder.trim());
    return _withConfig(() async {
      final previous = _endpoint;
      if (pass == null && previous == next) return;
      final password = pass ?? await _readPassword(previous);
      if (password.isNotEmpty && !_sameOrigin(previous.url, next.url)) {
        final hasPrevious = _box.containsKey('sync:url') || configured || _box.containsKey('sync:pass');
        if (pass == null || hasPrevious && password == await _readPassword(previous)) {
          throw const SyncException('更换 WebDAV 服务器时请填写新密码。如需沿用原密码，请先清空密码并保存新地址，再重新填写');
        }
      }
      String normalize(String s) => s.replaceFirst(RegExp(r'/+$'), '');
      final changed = normalize(next.url) != normalize(previous.url) || next.user != previous.user || next.folder != previous.folder;
      if (changed) {
        await MetaCache.deleteMetaOnly(_etagMetaKey);
        _clearRemoteMetaCache();
      }
      final local = _useLocalPass;
      final credential = _credential(next, password);
      Future<void> writeSecure(String value) => testCredentialStore?.write(value) ?? _secure.write(key: 'syncPass', value: value);
      var wroteSecure = false;
      try {
        if (!local) {
          await writeSecure(credential);
          wroteSecure = true;
          final stored = await (testCredentialStore?.read() ?? _secure.read(key: 'syncPass'));
          if (stored != credential) throw const FormatException();
          if (_box.containsKey('sync:pass')) await _box.delete('sync:pass');
        }
        await _box.putAll({
          if (changed) ...{'sync:last': null, 'sync:avatarUp': null, 'sync:avatarFile': null},
          if (local) 'sync:pass': credential,
          'sync:url': next.url, 'sync:user': next.user, 'sync:folder': next.folder,
        });
      } catch (_) {
        // 仅重绑时已知原密码。复核或落盘失败则尽量恢复旧作用域，失败时读取仍会拒绝地址错配。
        if (wroteSecure && pass == null && _endpoint == previous) {
          try {
            await writeSecure(_credential(previous, password));
          } catch (_) {}
        }
        throw const SyncException('保存 WebDAV 配置失败，请检查存储后重试');
      }
    });
  }

  /// [time] 时的 [key] 是否已被删除（有不早于它的墓碑）。
  static bool isDeleted(String key, int time) => SyncMerge.isDeleted(key, time);

  /// 记下被删掉的东西（`b:书:章:偏移`、`r:规则编号`），同步时告诉其他设备也删掉。
  static Future<void> tombstone(Iterable<String> keys) => SyncMerge.tombstone(keys);

  static String bookmarkKey(Map b) => SyncMerge.bookmarkKey(b);

  static String get deviceId => persistentSyncDeviceId();

  /// 本机要同步的数据（不含从别的设备并入的统计）。
  static Map<String, dynamic> snapshot() => SyncMerge.snapshot(deviceId);

  /// 从别的设备（[device]）的备份恢复后：恢复来的阅读统计是那台设备的，改记到它名下（和同步来的统计放一起）。
  static Future<void> adoptLocalStatsAs(String device, {int? snapshotAt}) => SyncMerge.adoptLocalStatsAs(device, snapshotAt: snapshotAt);

  /// 跨设备恢复备份回原设备 [own] 时：若备份里带有原设备之前同步出去的 `sync:stats:$own`，还原回本机 `stats:*`。
  static Future<void> restoreOwnStatsFromSynced(String own) => SyncMerge.restoreOwnStatsFromSynced(own);

  /// 把 [remote]（别的设备的快照，已解码的 JSON）按规则并入本机；无实质变更返回 false。
  static Future<bool> merge(Map<String, dynamic> remote, {bool fromBackup = false}) async {
    final domains = <String>{};
    final merged = await SyncMerge.merge(remote, deviceId: deviceId, fromBackup: fromBackup, changedDomains: domains);
    if (merged) {
      changedDomains = Set.unmodifiable(domains);
      changes.value++;
    }
    return merged;
  }

  /// 删掉一本书的统计：记下墓碑，已经同步来的其他设备的统计也去掉。
  static Future<void> forgetBookStats(String aid, int at) => SyncMerge.forgetBookStats(aid, at);

  /// 其他设备的统计（设备 → 内容），统计页把它们加到本机数据上。
  static Iterable<Map<String, dynamic>> otherStats() => SyncMerge.otherStats();

  /// 导入备份文件（别的设备或本机导出的快照）：规则同同步；返回 false 表示这是本机自己导出的。
  static Future<bool> importBackup(String json) async {
    if (_running) throw const SyncException('正在同步，请稍候');
    final decoded = await _decodeJsonAsync(json);
    if (decoded is! Map<String, dynamic>) throw const FormatException('同步文件格式无效');
    return importDecodedBackup(decoded);
  }

  /// 导入已解码的备份快照，避免调用方重复 `jsonDecode`。
  static Future<bool> importDecodedBackup(Map<String, dynamic> decoded) async {
    if (_running) throw const SyncException('正在同步，请稍候');
    if (decoded['device'] == deviceId) return false;
    _running = true;
    try {
      await merge(decoded, fromBackup: true);
      return true;
    } finally {
      _running = false;
    }
  }

  static Future<dynamic> _decodeJsonAsync(String text) =>
      !kIsWeb && text.length > _jsonComputeThreshold ? compute(_decodeJsonDynamic, text) : Future.value(jsonDecode(text));

  static Future<({String json, String fingerprint})> _encodeSnapshotAsync(Map<String, dynamic> snap, {bool background = false}) =>
      !kIsWeb && (background || _looksLargeSnapshot(snap)) ? compute(_encodeSnapshotTask, snap) : Future.value(_encodeSnapshotTask(snap));

  static Future<String> exportJson() async => (await _encodeSnapshotAsync(snapshot(), background: true)).json;

  // ---- WebDAV ----

  static ({String proxy, bool nativeNet, HttpClientAdapter adapter})? _cachedAdapter;
  static String? _remoteCacheScope;
  static final _remoteFingerprints = <String, String>{};
  static final _verifiedAt = <String, int>{};
  static String? _lastUploadFingerprint;
  static int _lastUploadedAt = 0;

  static StreamSubscription<BoxEvent>? _sessionChanges;
  static Box? _watchedBox;
  static int _localRevision = 0;
  static int? _encodedRevision;
  static (Object?, Object?, Object?)? _encodedAvatar;

  @visibleForTesting
  static int snapshotEncodeCount = 0;

  static void _watchSession() {
    final box = _box;
    if (identical(_watchedBox, box)) return;
    _sessionChanges?.cancel();
    _watchedBox = box;
    _encodedRevision = null;
    _sessionChanges = box.watch().listen((event) {
      if (SyncMerge.isSnapshotKey(event.key)) _localRevision++;
    });
  }

  static void _clearRemoteMetaCache() {
    _remoteCacheScope = null;
    _encodedRevision = null;
    _remoteFingerprints.clear();
    _verifiedAt.clear();
    _lastUploadFingerprint = null;
    _lastUploadedAt = 0;
  }

  @visibleForTesting
  static void resetMemoryCache() {
    _clearRemoteMetaCache();
  }

  static String _currentScope() => jsonEncode([
    6, // 升级后重新应用书签和人物合并规则，丢弃未复核的上传标签。
    url.replaceFirst(RegExp(r'/+$'), ''), user, folder, deviceId, _box.get('sync:restoreGeneration') ?? 0,
    AppPrefs.read(P.syncShelfPrefs, false), AppPrefs.read(P.syncReaderPrefs, false), AppPrefs.read(P.syncAppearance, false), AppPrefs.read(P.syncAvatar, true),
  ]);

  static Future<void> _ensureRemoteMetaLoaded(String scope) async {
    if (_remoteCacheScope == scope) return;
    _remoteCacheScope = scope;
    _encodedRevision = null;
    _remoteFingerprints.clear();
    _verifiedAt.clear();
    _lastUploadFingerprint = null;
    _lastUploadedAt = 0;
    final stored = await MetaCache.getMetaOnlyMap(_etagMetaKey);
    if (stored != null && stored['scope'] == scope) {
      final files = stored['files'];
      if (files is Map) {
        for (final e in files.entries) {
          if (e.key is String && e.value is String) _remoteFingerprints[e.key as String] = e.value as String;
        }
      }
      final verified = stored['verifiedAt'];
      if (verified is Map) {
        for (final e in verified.entries) {
          if (e.key is String && e.value is int) _verifiedAt[e.key as String] = e.value as int;
        }
      }
      final up = stored['uploadFp'];
      if (up is String && up.isNotEmpty) _lastUploadFingerprint = up;
      _lastUploadedAt = stored['uploadedAt'] as int? ?? 0;
    }
  }

  static Future<void> _persistRemoteMeta(String scope) async {
    await MetaCache.putMetaOnlyMap(_etagMetaKey, {
      'scope': scope,
      'files': Map<String, String>.of(_remoteFingerprints),
      'verifiedAt': Map<String, int>.of(_verifiedAt),
      'uploadedAt': _lastUploadedAt,
      if (_lastUploadFingerprint != null) 'uploadFp': _lastUploadFingerprint,
    });
  }

  static bool _canReuse(WebDavFileEntry entry, {bool refreshWeak = false}) {
    final fp = entry.fingerprint;
    if (fp == null || _remoteFingerprints[entry.name] != fp) return false;
    if (entry.hasStrongEtag) return true;
    final age = DateTime.now().millisecondsSinceEpoch - (_verifiedAt[entry.name] ?? 0);
    return !refreshWeak && age >= 0 && age < _weakMetadataLifetime.inMilliseconds;
  }

  static void _remember(WebDavFileEntry entry) {
    final fp = entry.fingerprint;
    if (fp == null) {
      _forget(entry.name);
      return;
    }
    _remoteFingerprints[entry.name] = fp;
    _verifiedAt[entry.name] = DateTime.now().millisecondsSinceEpoch;
  }

  static void _forget(String name) {
    _remoteFingerprints.remove(name);
    _verifiedAt.remove(name);
  }

  /// PUT 与补查之间可能有其他写入，不能直接把 PROPFIND 查到的版本和刚发送的内容绑定。
  static Future<WebDavFileEntry> _confirmUpload(WebDavClient client, String name, String json) async {
    _forget(name);
    final WebDavFileEntry? probed;
    try {
      probed = await client.fileEntry(name);
    } on Object {
      // 不支持单文件 PROPFIND 时，下次同步重新核对内容。
      return WebDavFileEntry(name: name);
    }
    if (probed == null || probed.fingerprint == null) return WebDavFileEntry(name: name);
    final text = await client.getText(name, what: '复核上传结果', ifMatch: probed.hasStrongEtag ? probed.etag : null);
    if (text != json) throw const SyncException('云端快照与上传内容不一致，请重新同步');
    return probed;
  }

  /// 本机云端文件被替换或标签失效时核对上次实际发送的版本，不能用本地编码缓存证明云端仍然完好。
  static Future<bool> _verifyOwn(WebDavClient client, WebDavFileEntry entry) async {
    if (_canReuse(entry)) return true;
    final text = await client.getText(entry.name, what: '复核本机快照', allowNotFound: true);
    if (text == null) return false;
    try {
      final remote = await _decodeJsonAsync(text);
      if (remote is! Map<String, dynamic> || remote['device'] != deviceId || remote['at'] != _lastUploadedAt) return false;
      validateSyncSnapshot(remote);
      return (await _encodeSnapshotAsync(remote)).fingerprint == _lastUploadFingerprint;
    } on FormatException {
      return false;
    }
  }

  static HttpClientAdapter? _reusableAdapter() {
    if (kIsWeb || !Hive.isBoxOpen('session')) return null;
    final box = Hive.box('session');
    final proxy = webDavProxyFromSessionBox();
    final nativeNet = (box.get('nativeNet') as bool?) ?? true;
    final cur = _cachedAdapter;
    if (cur != null && cur.proxy == proxy && cur.nativeNet == nativeNet) return cur.adapter;
    if (cur != null) {
      try {
        cur.adapter.close(force: false);
      } catch (_) {}
      _cachedAdapter = null;
    }
    final next = webDavAdapterFromSessionBox();
    if (next != null) _cachedAdapter = (proxy: proxy, nativeNet: nativeNet, adapter: next);
    return next;
  }

  /// 目录里所有 `*.json` 的文件名（PROPFIND 的返回里取 href）。
  static List<String> parseListing(String xml) => parseWebDavListing(xml);

  static Future<WebDavClient> _client({Dio? dio, HttpClientAdapter? adapter}) => _withConfig(() async {
    final endpoint = _endpoint;
    final pass = dio == null ? await _readPassword(endpoint) : '';
    return WebDavClient(
      baseUrl: endpoint.url,
      folder: endpoint.folder,
      user: endpoint.user,
      password: pass,
      dio: dio,
      // 传进来的是文库共用的适配器（带文库代理）；同步不走代理时改用直连的
      adapter: dio != null ? null : ((adapter == null || webDavBypassesProxy()) ? _reusableAdapter() : adapter),
    );
  });

  static Future<void> _pushAvatar(WebDavClient client, Map<String, dynamic> avatar, Set<String> existing, void Function() checkVersion) async {
    checkVersion();
    final path = _box.get('avatar') as String?;
    if (path == null) throw const SyncException('头像已变化，请重新同步');
    final raw = await readAvatarSource(File(path));
    final checked = raw == null ? null : await resizeAvatarBytes(raw, resize: false);
    if (checked == null) throw const SyncException('头像文件缺失、损坏或过大，请重新选择');
    final bytes = checked.bytes;
    avatar['ext'] = checked.ext;
    checkVersion();
    // 只写本机名下的新版本。仅上传时没有目录清单，仍用条件 PUT 防止重试或时钟回退覆盖旧文件。
    final ts = avatar['ts'] as int;
    String freshName() => '$deviceId.$ts.${DateTime.now().microsecondsSinceEpoch}.avatar';
    var name = SyncMerge.avatarFileName(deviceId, ts);
    if (existing.contains(name)) name = freshName();
    try {
      await client.putBytes(name, bytes, what: '上传头像', createOnly: true);
    } on SyncException catch (e) {
      if (e.statusCode != 412) rethrow;
      checkVersion();
      name = freshName();
      await client.putBytes(name, bytes, what: '上传头像', createOnly: true);
    }
    checkVersion();
    avatar['file'] = name;
  }

  // 其他设备可能沿用本机的头像引用。只在读全所有快照、发布新 JSON 后清理本机名下未引用的文件。
  static Future<void> _cleanAvatars(WebDavClient client, Set<String> files, Set<String> referenced, void Function() checkVersion) async {
    final owned = RegExp('^${RegExp.escape(deviceId)}' r'(?:\.\d+){0,2}\.avatar$');
    for (final file in files) {
      if (!owned.hasMatch(file) || referenced.contains(file)) continue;
      checkVersion();
      try {
        await client.delete(file, what: '清理旧头像');
      } catch (e) {
        debugPrint('清理旧头像失败：$e');
      }
    }
  }

  static Future<bool> _avatarMissing(WebDavClient client, String name) async {
    try {
      await client.getBoundedBytes(name, what: '复核头像', maxBytes: avatarSourceMaxBytes);
      return false;
    } on SyncException catch (e) {
      if (e.statusCode == 404) return true;
      rethrow;
    }
  }

  /// 对方的头像比本机新才下载，放进快照交给 [merge]；下载失败就当没变，下次再试。
  static Future<bool> _pullAvatar(WebDavClient client, Map<String, dynamic> remote) async {
    final a = remote['avatar'];
    if (kIsWeb || !AppPrefs.read(P.syncAvatar, true) || a == null) return true;
    if (a is! Map || !validMillis(a['ts'])) {
      remote.remove('avatar');
      return false;
    }
    if ((a['ts'] as int) <= ((_box.get('avatar:ts') as int?) ?? 0) || !a.containsKey('file')) return true;
    try {
      final name = attachmentName(a['file']);
      if (name == null) throw const FormatException('头像文件名无效');
      a['data'] = await client.getBoundedBytes(name, what: '下载头像', maxBytes: avatarSourceMaxBytes);
      return true;
    } catch (e) {
      debugPrint('下载同步头像失败：$e');
      remote.remove('avatar');
      return false;
    }
  }

  /// 测试连接：目录不存在就逐级建出来。支持注入 [dio]（复用或单测）。
  static Future<void> test({Dio? dio, HttpClientAdapter? adapter}) async {
    final client = await _client(dio: dio, adapter: adapter);
    try {
      await client.ensureDirectory();
    } finally {
      client.close();
    }
  }

  static bool _running = false;

  /// 上次 [run] 时因为超过 90 天没更新而跳过的设备文件名。
  static List<String> lastSkipped = const [];

  /// 最近一次同步的诊断摘要（仅内存保存，供同步页排查用）。
  static ({int at, int merged, List<String> skipped, List<String> failed, String? error})? lastDiag;

  /// 本机待回放的书架离线操作数（`lib:ops`）与当前墓碑数，供同步诊断面板展示（纯只读，不在 build 期间触发写盘）。
  static ({String deviceId, int lastSync, int pendingOps, int tombCount}) localDiagnostics() {
    final ops = _box.get('lib:ops');
    final pendingOps = ops is Map ? ops.length : (ops is List ? ops.length : 0);
    final id = (_box.get('sync:device') as String?) ?? '';
    return (deviceId: id, lastSync: lastSync, pendingOps: pendingOps, tombCount: SyncMerge.tombs().length);
  }

  /// 仅拉取并合并其他设备快照（不上传本机）。
  static Future<int> pullOnly({Dio? dio, HttpClientAdapter? adapter, bool forceRefresh = false}) =>
      _execute(upload: false, pull: true, dio: dio, adapter: adapter, forceRefresh: forceRefresh);

  /// 仅上传本机当前快照（跳过拉取其他设备）。
  static Future<void> pushOnly({Dio? dio, HttpClientAdapter? adapter, bool skipUnchangedUpload = false}) async {
    await _execute(upload: true, pull: false, dio: dio, adapter: adapter, skipUnchangedUpload: skipUnchangedUpload);
  }

  /// 完整同步一次：单次复用同一个 [WebDavClient]/[Dio] 拉取合并其他设备快照（按 ETag/mtime 跳过未变文件），再按需上传本机最新快照。
  /// 本机超过 90 天没和其他设备合并时，照常拉取合并，但不上传，最后抛 [LocalSyncExpiredException]；
  /// 用户确认接受风险后用 [allowExpired] 为 true 再同步一次才上传。
  static Future<int> run({Dio? dio, HttpClientAdapter? adapter, bool skipUnchangedUpload = false, bool allowExpired = false, bool forceRefresh = false}) =>
      _execute(
        upload: true, pull: true, dio: dio, adapter: adapter,
        skipUnchangedUpload: skipUnchangedUpload, allowExpired: allowExpired, forceRefresh: forceRefresh,
      );

  static Future<int> _execute({
    required bool upload,
    required bool pull,
    Dio? dio,
    HttpClientAdapter? adapter,
    bool skipUnchangedUpload = false,
    bool allowExpired = false,
    bool forceRefresh = false,
  }) async {
    if (_running) throw const SyncException('正在同步，请稍候');
    _running = true;
    WebDavClient? client;
    var merged = 0;
    final failed = <String>[];
    final stale = <String>[];
    try {
      client = await _client(dio: dio, adapter: adapter);
      if ((url: client.baseUrl, user: client.user, folder: client.folder) != _endpoint) throw const SyncException('同步配置已变化，请重新同步');
      // 本机太久没和其他设备合并：拉取仍然安全，上传会让别处删过的数据复活，所以只拦上传。
      var expired = upload && !allowExpired && lastSync > 0 && lastSync < SyncMerge.tombCutoff;
      if (expired && !pull) throw const LocalSyncExpiredException();
      _watchSession();
      final scope = _currentScope();
      void checkScope() {
        if (scope != _currentScope()) throw const SyncException('同步配置已变化，请重新同步');
      }
      await _ensureRemoteMetaLoaded(scope);
      checkScope();
      List<WebDavFileEntry>? entries;
      final cloudAvatars = <String>{};
      final referencedAvatars = <String>{};
      if (pull) {
        entries = await client.listJsonFileEntries(onFailure: failed.add, onAvatar: cloudAvatars.add);
      } else {
        await client.ensureDirectory();
      }
      // 首次同步或换回旧目录时，本机没有 lastSync；仍要检查云端属于本机的旧快照，不能直接覆盖成「新」数据。
      if (upload && !allowExpired && lastSync == 0 && failed.isEmpty) {
        final ownText = await client.getText('$deviceId.json', what: '检查本机快照', allowNotFound: true);
        if (ownText != null) {
          final previous = await _decodeJsonAsync(ownText) as Map<String, dynamic>;
          validateSyncSnapshot(previous);
          if (previous['device'] != deviceId) throw const FormatException('同步目录中的本机快照设备编号不匹配');
          final at = previous['at'];
          if (at is! int) throw const FormatException('云端本机快照缺少时间，无法确认是否过期，请先备份并使用新的同步文件夹');
          if (at < SyncMerge.tombCutoff) {
            if (!pull) throw const LocalSyncExpiredException();
            expired = true;
          }
        }
      }
      WebDavFileEntry? ownEntry;
      var metaDirty = false;
      if (pull && entries != null) {
        final liveNames = <String>{};
        for (final entry in entries) {
          final name = entry.name;
          liveNames.add(name);
          if (name == '$deviceId.json') {
            ownEntry = entry;
            continue;
          }
          if (!forceRefresh && _canReuse(entry, refreshWeak: upload && !skipUnchangedUpload)) continue;
          if (_remoteFingerprints.containsKey(name)) {
            _forget(name); // 强制刷新或弱版本到期后失败，也必须允许下次重试。
            metaDirty = true;
          }
          // 一台设备的文件坏了（或者是认不得的格式）只跳过它，别的设备照样合并，并记录详细日志便于排查
          try {
            final text = await client.getText(name, what: '下载 $name');
            final remote = await _decodeJsonAsync(text!) as Map<String, dynamic>;
            validateSyncSnapshot(remote);
            if (remote['at'] case final num at when at < SyncMerge.tombCutoff) throw const StaleSnapshotException();
            if (remote['avatar'] case final Map avatar) {
              final file = attachmentName(avatar['file']);
              if (file != null) referencedAvatars.add(file);
            }
            final avatarLoaded = await _pullAvatar(client, remote);
            checkScope();
            await merge(remote);
            merged++;
            final avatar = remote['avatar'];
            final avatarApplied = avatar is! Map || !AppPrefs.read(P.syncAvatar, true) || kIsWeb ||
                ((avatar['ts'] as int?) ?? 0) <= ((_box.get('avatar:ts') as int?) ?? 0);
            if (!avatarLoaded || !avatarApplied) {
              if (upload) failed.add('$name（头像）');
            } else if (entry.fingerprint != null && scope == _currentScope()) {
              _remember(entry);
              metaDirty = true;
            }
          } on StaleSnapshotException {
            stale.add(name);
          } catch (e, st) {
            debugPrint('同步合并 $name 失败：$e\n$st');
            DiagLog.record('sync.merge:$name', e, st);
            failed.add(name);
          }
        }
        final beforeLen = _remoteFingerprints.length;
        _remoteFingerprints.removeWhere((k, _) => !liveNames.contains(k));
        _verifiedAt.removeWhere((k, _) => !liveNames.contains(k));
        if (_remoteFingerprints.length != beforeLen) metaDirty = true;
      }
      checkScope();
      if (upload && !expired && failed.isEmpty) {
        final avatarVersion = (_box.get('avatar'), _box.get('avatar:ts'));
        void checkVersion() {
          checkScope();
          if (avatarVersion != (_box.get('avatar'), _box.get('avatar:ts'))) throw const SyncException('头像已变化，请重新同步');
        }
        final avatarSnap = await SyncMerge.avatarSnapshotAsync(deviceId);
        checkVersion();
        final avatarFile = avatarSnap?['file'] as String?;
        final avatarPending = avatarSnap != null && avatarFile != null && (_box.get('sync:avatarUp') != avatarSnap['ts'] ||
            ((!skipUnchangedUpload || forceRefresh) && !cloudAvatars.contains(avatarFile) && await _avatarMissing(client, avatarFile)));
        if (avatarPending) {
          await _pushAvatar(client, avatarSnap, cloudAvatars, checkVersion);
        }
        var canSkipPut = false;
        if (skipUnchangedUpload && lastSync > 0 && ownEntry != null && !avatarPending && _lastUploadFingerprint != null &&
            _lastUploadedAt > DateTime.now().subtract(const Duration(days: SyncMerge.tombDays ~/ 2)).millisecondsSinceEpoch) {
          canSkipPut = await _verifyOwn(client, ownEntry);
          checkVersion();
          if (canSkipPut && !_canReuse(ownEntry)) {
            _remember(ownEntry);
            metaDirty = true;
          }
        }
        final avatar = (avatarSnap?['file'], avatarSnap?['ext'], avatarSnap?['ts']);
        if (!canSkipPut || _encodedRevision != _localRevision || _encodedAvatar != avatar) {
          final revision = _localRevision;
          final snap = await SyncMerge.snapshotForUpload(deviceId, avatarSnap);
          final encoded = await _encodeSnapshotAsync(snap);
          assert(() {
            snapshotEncodeCount++;
            return true;
          }());
          checkVersion();
          if (!canSkipPut || _lastUploadFingerprint != encoded.fingerprint) {
            final written = await client.putJsonWithEtag('$deviceId.json', encoded.json);
            checkVersion();
            final confirmed = written.hasStrongEtag ? written : await _confirmUpload(client, written.name, encoded.json);
            checkVersion();
            _remember(confirmed);
            if (avatarPending) {
              await _box.putAll({'sync:avatarFile': avatarSnap['file'], 'sync:avatarUp': avatarSnap['ts']});
            }
            if (avatarSnap != null && entries != null && merged == entries.length - (ownEntry == null ? 0 : 1)) {
              if (avatarSnap['file'] case final String file) referencedAvatars.add(file);
              await _cleanAvatars(client, cloudAvatars, referencedAvatars, checkVersion);
            }
            checkVersion();
            _lastUploadFingerprint = encoded.fingerprint;
            _lastUploadedAt = snap['at'] as int;
            metaDirty = true;
          }
          // 在构建、编码及 PUT 过程中发生的写入必须留给下次同步。
          _encodedRevision = revision;
          final sentAvatar = snap['avatar'] as Map?;
          _encodedAvatar = (sentAvatar?['file'], sentAvatar?['ext'], sentAvatar?['ts']);
        }
      }
      checkScope();
      if (metaDirty) await _persistRemoteMeta(scope);
      checkScope();
      lastSkipped = stale;
      final now = DateTime.now().millisecondsSinceEpoch;
      // 「上次同步」表示上次和其他设备合并后再上传的时间，过期保护靠它；只上传、只拉取都不算
      if (upload && pull && !expired && failed.isEmpty) await _box.put('sync:last', now);
      lastDiag = (at: now, merged: merged, skipped: List.unmodifiable(stale), failed: List.unmodifiable(failed), error: null);
      if (expired) throw const LocalSyncExpiredException();
      if (failed.isNotEmpty) throw SyncException('已合并 $merged 台设备，这些文件读不了，跳过了：${failed.join('、')}');
      return merged;
    } catch (e, st) {
      DiagLog.record('sync', e, st);
      lastDiag = (at: DateTime.now().millisecondsSinceEpoch, merged: merged, skipped: List.unmodifiable(stale), failed: List.unmodifiable(failed), error: '$e');
      rethrow;
    } finally {
      client?.close();
      _running = false;
    }
  }

  /// [lastSkipped] 的说明，没有跳过的返回 null。
  static String? get skippedNote => lastSkipped.isEmpty
      ? null
      : '${lastSkipped.join('、')} 超过 ${SyncMerge.tombDays} 天没同步，没有合并（合并会把那之后删掉的内容加回来）。这台设备不用了的话，可以在网盘里删掉这个文件';

  /// 自动同步用：没配置、正在同步、距上次不到 [minGap]（默认 10 分钟）就跳过；无实质变化时跳过冗余 PUT；出错不打扰用户。
  static Future<void> auto({Duration minGap = const Duration(minutes: 10), HttpClientAdapter? adapter}) async {
    if (!configured || _running || DateTime.now().millisecondsSinceEpoch - lastSync < minGap.inMilliseconds) return;
    try {
      await run(adapter: adapter, skipUnchangedUpload: true);
    } catch (e) {
      debugPrint('自动同步失败：$e');
    }
  }
}

/// 同步页用：手动同步的状态，同步完成后让用到统计的界面重新读取。
class SyncStatus {
  const SyncStatus({this.busy = false, this.message, this.expired = false});

  final bool busy;
  final String? message;

  /// 这次因为本机太久没同步而没有上传，界面上给出「仍然上传本机」
  final bool expired;
}

class SyncController extends Notifier<SyncStatus> {
  @override
  SyncStatus build() => const SyncStatus();

  /// [allowExpired]：用户确认后，即使本机太久没同步也上传（见 [Sync.run]）。
  Future<void> run({bool allowExpired = false, bool forceRefresh = false}) async {
    if (state.busy) return;
    state = const SyncStatus(busy: true);
    try {
      HttpClientAdapter? shared;
      try {
        shared = ref.read(sharedHttpAdapterProvider);
      } catch (_) {}
      final n = await Sync.run(adapter: shared, allowExpired: allowExpired, forceRefresh: forceRefresh);
      final done = n == 0 ? '已同步（还没有别的设备的数据）' : '已同步，合并了 $n 台设备的数据';
      state = SyncStatus(message: [done, ?Sync.skippedNote].join('\n'));
    } on LocalSyncExpiredException catch (e) {
      state = SyncStatus(message: '$e', expired: true);
    } catch (e) {
      final raw = e is FormatException ? e.message : (e is StateError ? e.message : '$e');
      state = SyncStatus(message: e is DioException ? '网络连接失败，请检查 WebDAV 地址或网络状态' : raw);
    }
  }
}

final syncProvider = NotifierProvider<SyncController, SyncStatus>(SyncController.new);
