import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File;
import 'dart:typed_data';

import 'package:ark_novel/data/wenku8/wenku8_client.dart';
import 'package:ark_novel/data/wenku8/wenku8_exceptions.dart';
import 'package:ark_novel/data/wenku8/wenku8_parser.dart';
import 'package:ark_novel/data/wenku8/wenku8_urls.dart';
import 'package:ark_novel/models/cat_chapter.dart';
import 'package:ark_novel/models/cat_volume.dart';
import 'package:ark_novel/models/common/charset_type.dart';
import 'package:ark_novel/models/content.dart';
import 'package:ark_novel/models/custom_exception.dart';
import 'package:ark_novel/next/bangumi.dart';
import 'package:ark_novel/next/cache.dart';
import 'package:ark_novel/next/data.dart';
import 'package:ark_novel/next/diag_log.dart';
import 'package:ark_novel/next/image_cache.dart';
import 'package:ark_novel/next/library.dart';
import 'package:ark_novel/next/net_io.dart';
import 'package:ark_novel/next/session.dart';
import 'package:ark_novel/next/unlock.dart';
import 'package:ark_novel/next/updates.dart';
import 'package:ark_novel/next/volume_covers.dart';
import 'package:ark_novel/next/volumes.dart';
import 'package:ark_novel/next/web_fetch.dart';
import 'package:dio/dio.dart';
import 'package:enough_convert/enough_convert.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as web;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

const _base = 'https://www.wenku8.net';
const _urls = Wenku8Urls(_base, CharsetType.gbk);
const _deadline = Duration(seconds: 3);
final _user = File('test/data/wenku8/fixtures/user_info.html').readAsStringSync();
final _uid = Wenku8Parser.userInfo(_user).uid;
final _cancelled = throwsA(isA<DioException>().having((e) => e.type, 'type', DioExceptionType.cancel));
final _invalidPage = throwsA(isA<Wenku8UnexpectedPageException>());

class _Network implements HttpClientAdapter {
  _Network(this.handle);

  final FutureOr<ResponseBody> Function(RequestOptions) handle;
  final sent = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? stream, Future<void>? cancelFuture) async {
    sent.add(options);
    return handle(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _page(String html, [int status = 200]) => ResponseBody.fromBytes(const GbkCodec(allowInvalid: true).encode(html), status);

Wenku8Client _client(HttpClientAdapter adapter, {Future<String> Function(String url, {String? referer})? fallback}) {
  final client = Wenku8Client(
    baseUrl: () => _base,
    charset: () => CharsetType.gbk,
    headers: const {},
    dio: Dio()..httpClientAdapter = adapter,
    rateLimitPause: Duration.zero,
    challengeFallback: fallback,
  );
  addTearDown(() => client.dio.close(force: true));
  return client;
}

class _Cookies extends Fake implements web.CookieManager {
  _Cookies(this.hangRead);

  final bool hangRead;
  final delayedRead = Completer<List<web.Cookie>>();
  final delayedDelete = Completer<bool>();
  final values = <String, String>{_base: 'old'};
  bool failDelete = false;
  bool ignoreDelete = false;
  int writes = 0, deletes = 0, reads = 0;

  @override
  dynamic noSuchMethod(Invocation call) {
    final args = call.namedArguments;
    final origin = (args[#url] as web.WebUri).origin;
    if (call.memberName == #getCookies) {
      if (reads++ == 0 && hangRead) return delayedRead.future;
      return Future.value([if (values[origin] case final value?) web.Cookie(name: 'jieqiUserInfo', value: value, domain: Uri.parse(origin).host)]);
    }
    if (call.memberName == #deleteCookie) {
      deletes++;
      return delayedDelete.future.then((_) {
        if (failDelete) return false;
        if (!ignoreDelete) values.remove(origin);
        return true;
      });
    }
    if (call.memberName == #setCookie) {
      writes++;
      values[origin] = args[#value] as String;
      return Future.value(true);
    }
    return super.noSuchMethod(call);
  }
}

class _Images extends Fake implements ImageStore {
  final started = Completer<void>();
  final bytes = Completer<Uint8List>();

  @override
  Future<Uint8List> load(String rawUrl) {
    if (!started.isCompleted) started.complete();
    return bytes.future;
  }

  @override
  Future<void> remove(Iterable<String> urls) async {}
}

class _Online extends SessionController {
  @override
  SessionState build() => SessionLoggedIn(Wenku8Parser.userInfo(_user));
}

class _Shelf extends Fake implements Api {
  final calls = <String>[];
  final first = Completer<void>(), release = Completer<void>(), second = Completer<void>();

  @override
  Future<void> addToBookshelf(String aid) async {
    calls.add(aid);
    if (aid == '1') {
      first.complete();
      await release.future;
      throw TimeoutException('提交结果未知');
    }
    second.complete();
  }
}

class _HangingApi extends Fake implements Api {
  final started = Completer<CancelToken>();
  final pending = Completer<Content>();

  @override
  Future<Content> fetchChapter(String aid, String cid, {CancelToken? cancelToken}) {
    started.complete(cancelToken);
    return pending.future;
  }
}

class _Series extends Fake implements BangumiCovers {
  final called = Completer<void>();

  @override
  Future<BgmSeries?> series(String aid) async {
    called.complete();
    return (id: 7, name: 'A', vols: <BgmVol>[], extras: <BgmExtra>[]);
  }
}

String _catalogue(List<String> cids) => '<table class="css"><tr><td class="vcss">vol</td></tr>'
    '<tr>${cids.map((c) => '<td class="ccss"><a href="?cid=$c">chapter$c</a></td>').join()}</tr></table>';

List<CatVolume> _volumes(List<String> cids) => [
  CatVolume(title: 'vol', chapters: [for (final c in cids) CatChapter(title: 'chapter$c', cid: c)]),
];

UnlockAddonConfig _addon(String name, {bool api = false}) => UnlockAddonConfig.fromJson({
  'schema': 1,
  'name': name,
  'match': {'equalsIgnoreCase': ['placeholder']},
  if (api)
    'api': {
      'endpoints': ['https://a.example.invalid', 'https://b.example.invalid', 'https://c.example.invalid'],
      'method': 'GET',
      'separatorPattern': r'^-+$',
    }
  else
    'fullText': {
      'urlTemplates': ['https://a.example.invalid/{{aid}}', 'https://b.example.invalid/{{aid}}'],
      'charset': 'utf-8',
    },
});

UnlockService _service(_Network network) {
  Dio build() => Dio()..httpClientAdapter = network;
  final container = ProviderContainer(overrides: [
    unlockServiceProvider.overrideWith((ref) => UnlockService(ref, apiDioBuilder: build, txtDioBuilder: build)),
  ]);
  addTearDown(container.dispose);
  final service = container.read(unlockServiceProvider);
  addTearDown(service.dispose);
  return service;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late SessionStore store;
  late Box box;
  const paths = MethodChannel('plugins.flutter.io/path_provider');

  setUp(() async {
    root = await Directory.systemTemp.createTemp('ark_network_cache');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(paths, (_) async => root.path);
    store = await SessionStore.open(openMetaCache: false);
    box = Hive.box('session');
    await ChapterCache.open();
    await ChapterCache.ensureTextReady();
    await ChapterCache.ensurePagesReady();
    DiagLog.clear();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(paths, null);
    await Hive.close();
    await root.delete(recursive: true);
  });

  ProviderContainer session(Wenku8Client client) {
    final c = ProviderContainer(overrides: [
      sessionStoreProvider.overrideWithValue(store),
      wenku8ClientProvider.overrideWithValue(client),
      sharedHttpAdapterProvider.overrideWithValue(client.dio.httpClientAdapter),
      clearWebLoginCookiesProvider.overrideWithValue(() async {}),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  Future<void> shelf(Iterable<String> ids, {String title = 'Book'}) =>
      box.put('lib:books', {for (final id in ids) id: LibBook(aid: id, title: title, img: '').toMap()});

  ProviderContainer updatesFor(Api api) {
    final c = ProviderContainer(overrides: [
      apiProvider.overrideWithValue(api),
      updateProvider.overrideWith(() => UpdateController(offline: () async => false)),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  test('旧账号 GET 返回的 Set-Cookie 不得改写新账号，跨会话同 URL 不合并', () async {
    await store.setCookie('jieqiUserInfo=initial');
    final started = Completer<void>(), release = Completer<void>();
    final network = _Network((o) async {
      if (o.uri.path != '/slow') return _page(_user);
      if (started.isCompleted) return _page('new');
      started.complete();
      await release.future;
      return ResponseBody.fromString('old', 200, headers: {
        'set-cookie': ['jieqiUserInfo=old; Path=/; Secure', 'jieqiOther=old; Path=/; Secure'],
      });
    });
    final client = _client(network);
    final auth = session(client).read(sessionProvider.notifier);
    await auth.shelfSession(_uid);
    final old = client.getPage('$_base/slow');
    await started.future;
    final newCookie = box.watch(key: 'cookie').first;
    final switching = auth.loginWithCookie('jieqiUserInfo=next');
    await newCookie.timeout(_deadline);
    final next = client.getPage('$_base/slow');
    release.complete();
    await Future.wait([old, switching]);
    expect(await next, 'new');
    expect(await client.exportCookies(_base), {'jieqiUserInfo': 'next'});
    expect(store.cookie, 'jieqiUserInfo=next');
  });

  test('账号切换后原始 Dio 响应不能写回，旧 POST 重定向不会借用新会话', () async {
    for (final redirect in [false, true]) {
      final started = Completer<void>(), release = Completer<void>();
      final net = _Network((o) async {
        if (o.uri.path != '/old') return _page('ok');
        started.complete();
        await release.future;
        return ResponseBody.fromString('old', redirect ? 302 : 200, headers: {
          'set-cookie': ['jieqiUserInfo=old; Path=/; Secure'],
          if (redirect) 'location': ['/follow'],
        });
      });
      final client = _client(net);
      final pending = redirect ? client.postForm('$_base/old', '') : client.dio.get('$_base/old');
      await started.future;
      await client.clearCookie();
      await client.restoreCookie('jieqiUserInfo=new', [_base]);
      release.complete();
      await expectLater(pending, redirect ? _cancelled : completes);
      expect(await client.exportCookies(_base), {'jieqiUserInfo': 'new'});
      expect(await client.getPage('$_base/next').timeout(_deadline), 'ok');
      expect(net.sent.map((r) => r.uri.path), ['/old', '/next']);
    }
  });

  test('换号时取消排队中的评论、回复及投票，旧 Api 不能借用新登录态', () async {
    await store.setCookie('jieqiUserInfo=initial');
    final started = Completer<void>(), release = Completer<void>();
    var page = _user;
    final network = _Network((options) async {
      if (options.uri.path == '/slow') {
        started.complete();
        await release.future;
      }
      return _page(page);
    });
    final client = _client(network);
    final c = session(client);
    final auth = c.read(sessionProvider.notifier);
    await auth.shelfSession(_uid);
    final api = c.read(apiProvider);
    final blocking = client.getPage('$_base/slow');
    await started.future;
    final writes = Future.wait([
      expectLater(api.sendComment('1', 'title', 'body'), _cancelled),
      expectLater(api.sendReply('1', '2', 'body'), _cancelled),
      expectLater(api.vote('1'), _cancelled),
    ]);
    await Future<void>.delayed(Duration.zero);
    page = _user.replaceFirst('>$_uid<', '>771<');
    final switching = auth.loginWithCookie('jieqiUserInfo=next');
    await writes.timeout(_deadline);
    release.complete();
    await Future.wait([blocking, switching]);
    await expectLater(api.vote('1'), _invalidPage);
    expect(network.sent.map((r) => r.uri.path), ['/userdetail.php', '/slow', '/userdetail.php']);
  });

  test('Dio 已准备 Cookie 后，最后一个拦截器内切换会话也不会发出请求', () async {
    final epoch = CancelToken();
    final network = _Network((_) => _page('ok'));
    final client = _client(network);
    client.dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) {
      epoch.cancel('切换');
      handler.next(options);
    }));
    final api = Api(client, _urls, _base, _uid, shelfSession: (_) async => epoch);
    await expectLater(api.sendReply('1', '2', 'body'), _cancelled);
    expect(network.sent, isEmpty);
  });

  test('图片验证只保留允许的 CF 字段，清理旧格式污染记录不延长有效期', () async {
    const dirty = 'jieqiUserInfo=bad; cf_clearance=ok; custom=bad; __cf_bm=two; PHPSESSID=bad; cf_unknown=bad';
    expect(cfCookieHeader(dirty), 'cf_clearance=ok;__cf_bm=two');
    await store.setCfCookie(_base, dirty);
    expect(box.get('cf:$_base'), 'cf_clearance=ok;__cf_bm=two');
    await box.delete('cf:ts:$_base'); // 模拟只有内嵌时间戳的旧格式。
    const image = 'https://images.example.invalid';
    final jar = session(_client(_Network((_) => fail('图床写入不应联网')))).read(imageCookieJarProvider);
    await store.acceptImageCookies(jar, image, dirty);
    expect({for (final c in await jar.loadForRequest(Uri.parse(image))) c.name: c.value}, {'cf_clearance': 'ok', '__cf_bm': 'two'});
    expect(box.get('cf:$image'), 'cf_clearance=ok;__cf_bm=two');
    final ts = DateTime.now().millisecondsSinceEpoch - 1000;
    await box.putAll({
      'cf:$_base': {'v': dirty, 'ts': ts},
      'cf:$image': 'jieqiUserInfo=bad',
    });
    expect(store.cfCookie(_base), 'cf_clearance=ok;__cf_bm=two');
    await store.pruneExpiredCfCookies();
    expect(box.get('cf:$_base'), 'cf_clearance=ok;__cf_bm=two');
    expect(store.cfCookieTimestamp(_base), ts);
    expect(box.containsKey('cf:$image'), isFalse);
  });

  for (final login in [false, true]) {
    test('注销等待私有页面写完时，${login ? '显式登录可以切换账号' : '后台恢复不能重新确认旧账号'}', () async {
      await store.setCookie('jieqiUserInfo=initial');
      final net = _Network((_) => _page(_user));
      final client = _client(net);
      final c = session(client);
      final auth = c.read(sessionProvider.notifier);
      await auth.shelfSession(_uid);
      final started = Completer<void>(), release = Completer<void>();
      final key = '$_uid|private';
      final write = PageStore.put(key, 'data', validatePrevious: (_) async {
        started.complete();
        await release.future;
      });
      await started.future;
      final logout = auth.logout();
      final restore = auth.restore(silent: true);
      if (login) await auth.loginWithCookie('jieqiUserInfo=new').timeout(_deadline);
      release.complete();
      await Future.wait([write, logout, restore]).timeout(_deadline);
      expect(await PageStore.get(key), isNull);
      if (login) {
        expect(c.read(sessionProvider), isA<SessionLoggedIn>());
        expect(store.cookie, 'jieqiUserInfo=new');
        expect(await client.exportCookies(_base), {'jieqiUserInfo': 'new'});
        expect(net.sent, hasLength(2));
      } else {
        expect(c.read(sessionProvider), isA<SessionLoggedOut>());
        expect(store.cookie, isNull);
        expect(store.cachedUser, isNull);
        expect(await client.exportCookies(_base), isEmpty);
        expect(net.sent, hasLength(1));
      }
    });
  }

  test('页面库不可用也能注销，重建请求 Cookie 时不会恢复旧的登录字段', () async {
    await store.setCookie('jieqiUserInfo=initial');
    final client = _client(_Network((_) => _page(_user)));
    final c = session(client);
    final auth = c.read(sessionProvider.notifier);
    await auth.shelfSession(_uid);
    await box.put('cf:$_base', 'cf_clearance=keep;jieqiUserInfo=bad');
    await Hive.lazyBox('pages').close();
    await auth.logout().timeout(_deadline);
    expect(c.read(sessionProvider), isA<SessionLoggedOut>());
    expect(store.cookie, isNull);
    expect(store.cachedUser, isNull);
    expect(await client.exportCookies(_base), {'cf_clearance': 'keep'});
    expect(box.get('cf:$_base'), 'cf_clearance=keep');
    expect(DiagLog.dump(), contains('session.logout.pages'));
  });

  for (final read in [true, false]) {
    test('WebView ${read ? '读取' : '删除'}超时后，原生操作排空再写新账号，最终保留新字段', () async {
      final cm = _Cookies(read);
      await expectLater(clearWebViewLoginCookies(manager: cm, timeout: const Duration(milliseconds: 20)), throwsA(isA<TimeoutException>()));
      final next = syncWebViewLoginCookies('jieqiUserInfo=new', [_base], manager: cm);
      await Future<void>.delayed(Duration.zero);
      final before = cm.writes;
      cm.delayedRead.complete([web.Cookie(name: 'jieqiUserInfo')]);
      cm.delayedDelete.complete(true);
      await next.timeout(_deadline);
      expect(before, 0);
      expect(cm.values, {_base: 'new'});
    });
  }

  test('注销清理失败后游客验证会重试并检查残留，绝不恢复旧登录', () async {
    final cm = _Cookies(false)..failDelete = true;
    cm.delayedDelete.complete(true);
    await expectLater(clearWebViewLoginCookies(manager: cm), throwsStateError);
    cm.failDelete = false;
    cm.ignoreDelete = true;
    await expectLater(syncWebViewLoginCookies(null, [_base], manager: cm), throwsStateError);
    cm.ignoreDelete = false;
    await syncWebViewLoginCookies(null, [_base], manager: cm);
    expect(cm.values, isEmpty);
    final network = _Network((_) => _page(_user));
    final client = _client(network);
    final c = session(client);
    final auth = c.read(sessionProvider.notifier);
    await auth.ready;
    await auth.afterVerify('jieqiUserInfo=old; cf_clearance=verified', origin: _base);
    expect(c.read(sessionProvider), isA<SessionLoggedOut>());
    expect(network.sent, isEmpty);
    expect(store.cookie, isNull);
    expect(await client.exportCookies(_base), {'cf_clearance': 'verified'});
  });

  test('页面和图床 WebView 队列真正启动时才读取代理', () async {
    var proxy = 'initial';
    final seen = <String>[];
    String read() {
      seen.add(proxy);
      throw StateError('停止于准备阶段');
    }

    final webPage = expectLater(webFetch(_base, currentProxy: read), throwsStateError);
    final image = expectLater(webFetchImage('$_base/image.png', currentProxy: read), throwsStateError);
    proxy = 'latest';
    await Future.wait([webPage, image]);
    expect(seen, ['latest', 'latest']);
  });

  test('Android WebView 不支持覆盖代理时明确失败', () async {
    await expectLater(applyWebViewProxy('127.0.0.1:7890', supportsProxyOverride: () async => false),
        throwsA(isA<StateError>().having((e) => e.message, 'message', contains('不支持设置代理'))));
  });

  test('搜索收到 502 后按网站冷却窗口重试，前台重试仍能过盾', () async {
    final sent = <DateTime>[];
    final client = _client(_Network((_) {
      sent.add(DateTime.now());
      return sent.length == 1 ? _page('bad gateway', 502) : _page('Just a moment', 403);
    }), fallback: (_, {referer}) async => '<div id="content"><table class="grid"></table></div>');
    final api = Api(client, _urls, _base, 'guest');
    expect((await api.search('a', byAuthor: false, page: 1)).items, isEmpty);
    expect(sent, hasLength(2));
    expect(sent.last.difference(sent.first), greaterThanOrEqualTo(const Duration(seconds: 5)));
    expect(client.fallbackCount, 1);
  });

  test('目录缺少结束标签或只剩末尾卷头时拒绝解析，不能被其他表格和注释蒙混过关', () {
    final full = _catalogue(['1', '2']);
    final cut = full.split('</table>').first;
    for (final bad in [cut, '<table></table>$cut', '$cut<!-- </table> -->', '$cut<tr><td class="vcss">new</td></tr></table>']) {
      expect(() => Wenku8Parser.catalogue(bad), _invalidPage);
    }
    expect(Wenku8Parser.catalogue(full).single.chapters, hasLength(2));
  });

  test('结构完整但明显缩水的目录也不覆盖先前的页面、已读日期及更新基准', () async {
    const aid = '11';
    final full = _catalogue(['1', '2', '3']);
    final partial = _catalogue(['1']);
    final url = _urls.catalogue(aid);
    await PageStore.put(url, full);
    final api = Api(_client(_Network((_) => _page(partial))), _urls, _base, 'guest');
    await expectLater(api.catalogue(aid, fresh: true), _invalidPage);
    expect(await PageStore.get(url), full);

    await shelf([aid]);
    await box.putAll({
      'read:$aid': ['1', '2', '3'],
      'vdone:$aid': {'vol': 123, 'missing': 456},
    });
    await Volumes.saveCatalogue(aid, Wenku8Parser.catalogue(full));
    await UpdateStore.save({aid: 3}, [], at: {});
    await Volumes.saveCatalogue(aid, Wenku8Parser.catalogue(partial));
    await UpdateStore.noteKnownCount(aid, 1);
    expect(UpdateStore.known(aid), 3);
    final c = ProviderContainer(overrides: [
      apiProvider.overrideWithValue(api),
      updateProvider.overrideWith(() => UpdateController(offline: () async => false)),
    ]);
    addTearDown(c.dispose);
    await c.read(updateProvider.notifier).refresh();
    expect(c.read(updateProvider).errorObject, isA<Wenku8UnexpectedPageException>());
    expect(UpdateStore.known(aid), 3);
    expect(Volumes.of(aid).single.cids, ['1', '2', '3']);
    expect(Volumes.done(aid), {'vol': 123, 'missing': 456});
    expect(await PageStore.get(url), full);
  });

  test('页面库故障不阻塞在线解析，离线回退失败时仍报告原始 HTTP 状态', () async {
    await Hive.lazyBox('pages').close();
    var status = 200;
    final api = Api(_client(_Network((_) => _page(_catalogue(['1']), status))), _urls, _base, 'guest');
    expect((await api.catalogue('1')).single.chapters.single.cid, '1');
    status = 522;
    await expectLater(api.catalogue('1'), throwsA(isA<Wenku8HttpException>().having((e) => e.status, 'status', 522)));
    expect(await api.saved('1'), isNull);
    expect(DiagLog.dump(), contains('api.pages.write'));
    expect(DiagLog.dump(), contains('api.pages.read'));
  });

  test('同步到的两卷目录不妨碍读取一卷本地备份，离线快照不能降低联网基准', () async {
    const aid = '24';
    await PageStore.put(_urls.catalogue(aid), _catalogue(['1']));
    await PageStore.put(_urls.novelDetail(aid), File('test/data/wenku8/fixtures/novel_detail.html').readAsStringSync());
    await Volumes.saveCatalogue(aid, [..._volumes(['1']), ..._volumes(['2'])]);
    final api = Api(_client(_Network((_) => _page('offline', 522))), _urls, _base, 'guest');
    final saved = await api.saved(aid);
    expect(saved!.catalogue.single.chapters.single.cid, '1');
    final offline = await api.catalogue(aid);
    expect(offline.single.chapters.single.cid, '1');
    for (final cat in [saved.catalogue, offline]) {
      await Volumes.saveCatalogue(aid, cat);
    }
    expect(Volumes.of(aid), hasLength(2));
    await expectLater(api.catalogue(aid, fresh: true), throwsA(isA<Wenku8HttpException>()));
  });

  for (final saved in [true, false]) {
    test('离线合卷目录（${saved ? '直接读取' : '网络回退'}）即使章号齐全也不能覆盖同步分卷和完读日期', () async {
      const aid = '25';
      final merged = _catalogue(['1', '2']);
      await PageStore.put(_urls.catalogue(aid), merged);
      await PageStore.put(_urls.novelDetail(aid), File('test/data/wenku8/fixtures/novel_detail.html').readAsStringSync());
      await box.putAll({
        'vols:$aid': [
          {'t': 'vol', 'c': ['1']},
          {'t': 'second', 'c': ['2']},
        ],
        'read:$aid': ['1'],
        'vdone:$aid': {'vol': 123},
      });
      var online = false;
      final api = Api(_client(_Network((_) => online ? _page(merged) : _page('offline', 522))), _urls, _base, 'guest');
      final cat = saved ? (await api.saved(aid))!.catalogue : await api.catalogue(aid);
      expect(cat.single.chapters, hasLength(2));
      await Volumes.saveCatalogue(aid, cat);
      expect(Volumes.of(aid).map((v) => v.title), ['vol', 'second']);
      expect(Volumes.done(aid), {'vol': 123});
      online = true;
      await Volumes.saveCatalogue(aid, await api.catalogue(aid, fresh: true));
      expect(Volumes.of(aid).single.cids, ['1', '2']);
      expect(Volumes.done(aid), isEmpty);
    });
  }

  test('合卷保留所有旧章节时直接通过，实质删章需两次独立联网确认', () async {
    const aid = '42';
    await shelf([aid]);
    await Volumes.saveCatalogue(aid, [..._volumes(['1', '2']), ..._volumes(['3'])]);
    await UpdateStore.save({aid: 3}, [], at: {});
    var cids = ['1', '2', '3', '4'];
    final api = Api(_client(_Network((_) => _page(_catalogue(cids)))), _urls, _base, 'guest');
    final c = updatesFor(api);
    final updates = c.read(updateProvider.notifier);
    await updates.refresh();
    expect(c.read(updateProvider).error, isNull);
    expect(Volumes.of(aid).single.cids, cids);
    expect(UpdateStore.feed().single.cid, '4');
    cids = ['1', '3'];
    await updates.refresh();
    expect(c.read(updateProvider).errorObject, isA<Wenku8UnexpectedPageException>());
    expect(UpdateStore.known(aid), 4);
    expect(Volumes.of(aid).single.cids, hasLength(4));
    cids = ['1', '3', '5'];
    await updates.refresh();
    expect(UpdateStore.known(aid), 4);
    await updates.refresh();
    expect(c.read(updateProvider).error, isNull);
    expect(Volumes.of(aid).single.cids, cids);
    expect(await PageStore.get(_urls.catalogue(aid)), _catalogue(cids));
    expect(UpdateStore.known(aid), 3);
    expect(UpdateStore.feed().map((e) => e.cid), ['5', '4']);
  });

  test('并发共用一个目录响应不能确认删章，详情页再次确认后不再被旧计数挡住', () async {
    const aid = '43';
    await Volumes.saveCatalogue(aid, _volumes(['1', '2']));
    await UpdateStore.save({aid: 2}, [], at: {});
    final net = _Network((_) => _page(_catalogue(['1'])));
    final api = Api(_client(net), _urls, _base, 'guest');
    await Future.wait([for (var i = 0; i < 2; i++) expectLater(api.catalogue(aid, fresh: true), _invalidPage)]);
    expect(net.sent, hasLength(1));
    expect(Volumes.of(aid).single.cids, ['1', '2']);
    await Volumes.saveCatalogue(aid, await api.catalogue(aid, fresh: true));
    expect(UpdateStore.known(aid), 1);
    expect((await api.catalogue(aid, fresh: true)).single.chapters.single.cid, '1');
  });

  test('第二本未返回时第一本的新增章节与目录已一起落盘，重启不会丢失或重复', () async {
    await shelf(['1', '2']);
    await Volumes.saveCatalogue('1', _volumes(['1', '3']));
    await box.putAll({'updates:known': {'1': 2}, 'updates:check': 42});
    final started = Completer<void>(), release = Completer<void>();
    final net = _Network((o) async {
      if (o.uri.queryParameters['aid'] == '2') {
        started.complete();
        await release.future;
      }
      return _page(_catalogue(['1', '2', '3']));
    });
    final api = Api(_client(net), _urls, _base, 'guest');
    final c = ProviderContainer(overrides: [
      apiProvider.overrideWithValue(api),
      updateProvider.overrideWith(() => UpdateController(offline: () async => false)),
    ]);
    final pending = c.read(updateProvider.notifier).refresh();
    await started.future.timeout(_deadline);
    c.dispose();
    release.complete();
    await pending;
    await box.close();
    box = await Hive.openBox('session');
    expect(Volumes.of('1').single.cids, ['1', '2', '3']);
    expect(UpdateStore.feed().single.cid, '2');
    expect(UpdateStore.known('1'), 3);
    expect(UpdateStore.lastCheck, 42);
    await updatesFor(api).read(updateProvider.notifier).refresh(only: {'1'});
    expect(UpdateStore.feed().single.cid, '2');
  });

  test('目录结构变化独立通知统计和对应书号，同名卷以实际读完的卷为准', () async {
    await box.put('read:1', ['2']);
    await Volumes.saveCatalogue('1', _volumes(['2']));
    final date = Volumes.done('1')['vol'];
    final c = ProviderContainer();
    addTearDown(c.dispose);
    var meta = 0, local = 0, other = 0;
    c.listen(volumeMetaChangesProvider, (_, _) => meta++);
    c.listen(volumeChangeForProvider('1'), (_, _) => local++);
    c.listen(volumeChangeForProvider('2'), (_, _) => other++);
    final edited = [..._volumes(['1']), ..._volumes(['2'])];
    await Volumes.saveCatalogue('1', edited);
    await c.pump();
    expect((meta, local, other), (1, 1, 0));
    expect(Volumes.allDone().single.$2, 1);
    expect(Volumes.allDone().single.$3.cids, ['2']);
    expect(Volumes.allDone().single.$4, date);
    await Volumes.saveCatalogue('1', edited);
    await c.pump();
    expect((meta, local, other), (1, 1, 0));
  });

  test('检查更新按 CID 识别中间插入、重排和等长替换，不把目录末尾旧章算成新增', () async {
    await shelf(['7']);
    var cids = ['1', '3'];
    final api = Api(_client(_Network((_) => _page(_catalogue(cids)))), _urls, _base, 'guest');
    final c = ProviderContainer(overrides: [
      apiProvider.overrideWithValue(api),
      updateProvider.overrideWith(() => UpdateController(offline: () async => false)),
    ]);
    addTearDown(c.dispose);
    final updates = c.read(updateProvider.notifier);
    await updates.refresh();
    expect(UpdateStore.known('7'), 2);
    expect(UpdateStore.feed(), isEmpty);
    cids = ['1', '2', '3'];
    await updates.refresh();
    expect(UpdateStore.feed().map((e) => e.cid), ['2']);
    cids = ['3', '4', '2'];
    await updates.refresh();
    expect(UpdateStore.feed().map((e) => e.cid), ['4', '2']);
  });

  test('下一本书撞上验证时，已写入目录的新增章节仍在动态中，检查时间保持不变', () async {
    await shelf(['1', '2']);
    await Volumes.saveCatalogue('1', _volumes(['1', '3']));
    await box.putAll({'updates:known': {'1': 2}, 'updates:check': 42});
    final net = _Network((o) => o.uri.queryParameters['aid'] == '1' ? _page(_catalogue(['1', '2', '3'])) : _page('Just a moment', 403));
    final c = ProviderContainer(overrides: [
      apiProvider.overrideWithValue(Api(_client(net), _urls, _base, 'guest')),
      updateProvider.overrideWith(() => UpdateController(offline: () async => false)),
    ]);
    addTearDown(c.dispose);
    await c.read(updateProvider.notifier).refresh();
    expect(c.read(updateProvider).errorObject, isA<CloudflareChallengeException>());
    expect(UpdateStore.feed().single.cid, '2');
    expect(UpdateStore.known('1'), 3);
    expect(UpdateStore.lastCheck, 42);
  });

  test('维护页与损坏的列表和首页不取代上次成功的缓存，合法空搜索仍可用', () async {
    const good = '<div id="content"><a href="/book/12.htm">A</a></div>';
    const broken = '<div id="content">maintenance</div>';
    var body = good;
    final api = Api(_client(_Network((_) => _page(body))), _urls, _base, 'guest');
    expect((await api.ranking('all', 1)).items.single.aid, '12');
    body = broken;
    await expectLater(api.fetchRanking('all', 1, fresh: true), _invalidPage);
    expect((await api.ranking('all', 1)).items.single.aid, '12');
    await PageStore.put(_urls.home(), 'original');
    await expectLater(api.recommend(), _invalidPage);
    expect(await PageStore.get(_urls.home()), 'original');
    await expectLater(api.search('test', byAuthor: false, page: 1), _invalidPage);
    expect(api.lastFailedSearchHtml, broken);
    expect(Wenku8Parser.novelList('<div id="content"><table class="grid"></table></div>', baseUrl: _base), isEmpty);
  });

  test('列表只返回有效数字书号，单本搜索的 bid 不包含其他参数', () {
    String item(String href) => '<div style="width:373px;height:136px;float:left;margin:5px 0px 5px 5px;">'
        '<div><a href="$href" title="book"><img src="/images/noimg.jpg"></a></div></div>';
    final html = '<div id="content">${[
      '/book/abc.htm', '/book/27.htm', 'reader.php?bid=4&amp;aid=23', 'reader.php?aid=', 'articleinfo.php?x=b&amp;id=99', 'reader.php?aid=3x',
    ].map(item).join()}</div>';
    expect(Wenku8Parser.novelList(html, baseUrl: _base).map((e) => e.aid), ['27', '23', '99']);
    String single(String bid) => '<div id="content"><div><div style="margin:0px auto;overflow:hidden;">'
        '<span></span><span><a href="addbookcase.php?x=0&amp;bid=$bid&amp;foo=bar#p"></a></span></div></div>'
        '<table><tr><td><span><b>Book</b></span></td></tr></table><img src="/1.jpg"></div>';
    expect(Wenku8Parser.singleSearchResult(single('321'))?.aid, '321');
    expect(Wenku8Parser.singleSearchResult(single('321x')), isNull);
  });

  test('搜索只在实际发送后进入冷却，排在其他请求后面时取消不推进基准', () async {
    final started = Completer<void>(), release = Completer<void>(), searching = Completer<void>(), finish = Completer<void>();
    final network = _Network((o) async {
      if (o.uri.path == '/slow') {
        started.complete();
        await release.future;
        return _page('ok');
      }
      searching.complete();
      await finish.future;
      return _page('<div id="content"><table class="grid"></table></div>');
    });
    final client = _client(network);
    final api = Api(client, _urls, _base, 'guest');
    final slow = client.getPage('$_base/slow');
    await started.future;
    final token = CancelToken();
    final cancelled = expectLater(api.search('cancel', byAuthor: false, page: 1, cancelToken: token), _cancelled);
    await Future<void>.delayed(Duration.zero);
    expect(api.isSearchCoolingDown, isFalse);
    token.cancel();
    await cancelled;
    final next = api.search('next', byAuthor: false, page: 1);
    await Future<void>.delayed(Duration.zero);
    expect(api.isSearchCoolingDown, isFalse);
    release.complete();
    await slow;
    await searching.future.timeout(_deadline);
    expect(api.isSearchCoolingDown, isTrue);
    finish.complete();
    await next;
    expect(api.isSearchCoolingDown, isTrue);
    expect(network.sent.length, 2);
  });

  test('Apple 回落只重放允许的读取，书架 GET、投票、POST 和已取消请求各自只尝试一次', () async {
    const error = 'NSURLErrorDomain code=-1000';
    final primary = _Network((_) => throw StateError(error));
    final fallback = _Network((_) => _page('recovered'));
    final adapter = CupertinoFallbackAdapter(primary: primary, fallback: () => fallback);
    final client = _client(adapter);
    final api = Api(client, _urls, _base, 'user');
    await expectLater(api.vote('1'), throwsA(isA<DioException>()));
    await expectLater(api.addToBookshelf('1'), throwsA(isA<DioException>()));
    await expectLater(api.removeFromBookshelf('1'), throwsA(isA<DioException>()));
    await expectLater(api.sendComment('1', 'a', 'b'), throwsA(isA<DioException>()));
    expect(primary.sent, hasLength(4));
    expect(primary.sent.every((o) => o.extra['allowReplay'] == false), isTrue);
    final token = CancelToken()..cancel();
    final request = RequestOptions(path: '$_base/1', extra: {'allowReplay': true}, cancelToken: token);
    await expectLater(adapter.fetch(request, null, token.whenCancel), throwsStateError);
    expect(fallback.sent, isEmpty);
    expect(await client.getPage('$_base/read'), 'recovered');
    expect(fallback.sent.single.extra['allowReplay'], true);
  });

  test('前台加入排队中的静默预取会提升优先级，复用单个请求并允许前台验证', () async {
    final started = Completer<void>(), release = Completer<void>();
    final network = _Network((o) async {
      if (o.uri.path == '/slow') {
        started.complete();
        await release.future;
      }
      if (o.uri.path == '/target') return _page('Just a moment', 403);
      return _page('ok');
    });
    final client = _client(network, fallback: (_, {referer}) async => 'verified');
    final slow = client.getPage('$_base/slow');
    await started.future;
    final first = runInBackground(() => client.getPage('$_base/first', allowChallengeFallback: false));
    final background = runInBackground(() => client.getPage('$_base/target', allowChallengeFallback: false));
    await Future<void>.delayed(Duration.zero);
    final foreground = client.getPage('$_base/target');
    release.complete();
    await slow;
    expect(await foreground, 'verified');
    expect(await background, 'verified');
    expect(await first, 'ok');
    expect(network.sent.map((o) => o.uri.path), ['/slow', '/target', '/first']);
    expect(client.fallbackCount, 1);
  });

  for (final inChallenge in [false, true]) {
    test('合并请求的前台调用在验证${inChallenge ? '开始后' : '开始前'}取消时，剩余后台请求不占验证锁', () async {
      final sent = Completer<void>(), respond = Completer<void>(), started = Completer<void>();
      final network = _Network((o) async {
        sent.complete();
        await respond.future;
        return _page('Just a moment', 403);
      });
      final client = _client(network, fallback: (_, {referer}) {
        started.complete();
        return Completer<String>().future;
      });
      final silent = runInBackground(() => client.getPage('$_base/target', allowChallengeFallback: false));
      final checked = expectLater(silent.timeout(_deadline), inChallenge ? _cancelled : throwsA(isA<CloudflareChallengeException>()));
      await sent.future;
      final token = CancelToken();
      final reader = expectLater(client.getPage('$_base/target', cancelToken: token), _cancelled);
      if (inChallenge) {
        respond.complete();
        await started.future.timeout(_deadline);
      }
      token.cancel();
      await reader;
      if (!inChallenge) respond.complete();
      await checked;
      expect(client.fallbackCount, inChallenge ? 1 : 0);
      expect(client.activeChallengeCount, 0);
    });
  }

  test('后台下载和目录遇挑战直接暂停，不占用主站验证，前台可以继续阅读', () async {
    final network = _Network((o) => o.uri.queryParameters['cid'] == '2' ? _page('<div id="content">read</div>') : _page('Just a moment', 403));
    final client = _client(network, fallback: (_, {referer}) async => fail('后台不应该启动验证'));
    final api = Api(client, _urls, _base, 'guest');
    final c = ProviderContainer(overrides: [apiProvider.overrideWithValue(api), imageStoreProvider.overrideWithValue(_Images())]);
    addTearDown(c.dispose);
    await c.read(downloadProvider.notifier).start('1', 'Book', _volumes(['1']).single.chapters).timeout(_deadline);
    expect(c.read(downloadProvider)['1']?.running, isFalse);
    expect(c.read(downloadProvider)['1']?.error, isNotNull);
    await expectLater(runInBackground(() => api.catalogue('1')), throwsA(isA<CloudflareChallengeException>()));
    expect(client.activeChallengeCount, 0);
    expect(client.fallbackCount, 0);
    expect((await api.fetchChapter('1', '2')).text, 'read');
  });

  for (final denied in [false, true]) {
    test('下载遇到${denied ? '明确的 HTTP 403' : '验证挑战'}时，暂停队列和批量循环并区分提示', () async {
      final started = Completer<void>(), release = Completer<void>();
      var challenges = 0;
      final net = _Network((_) async {
        if (!started.isCompleted) {
          started.complete();
          await release.future;
          return _page(denied ? 'You have been blocked' : 'Just a moment', 403);
        }
        return _page('<div id="content">read</div>');
      });
      final api = Api(_client(net), _urls, _base, 'guest', onCloudflare: () => challenges++);
      final c = ProviderContainer(overrides: [apiProvider.overrideWithValue(api), imageStoreProvider.overrideWithValue(_Images())]);
      addTearDown(c.dispose);
      final ctrl = c.read(downloadProvider.notifier);
      Future<void> start(String aid) => ctrl.start(aid, 'Book', _volumes(['1']).single.chapters);
      final first = start('1');
      await started.future;
      final next = start('2');
      await Hive.box('chapter_index').flush();
      release.complete();
      await Future.wait([first, next]).timeout(_deadline);
      await start('3');
      expect(challenges, denied ? 0 : 1);
      expect(net.sent, hasLength(1));
      expect(ctrl.challengeBlocked, isTrue);
      expect(ctrl.accessBlocked, denied);
      for (final s in c.read(downloadProvider).values) {
        expect(s.challengeBlocked, isTrue);
        expect(s.running, isFalse);
        expect(s.error, denied ? contains('403') : contains('验证'));
        if (denied) expect(s.error, isNot(contains('验证')));
      }
      if (!denied) ctrl.resumeAfterVerification();
      await start('2');
      expect(ctrl.challengeBlocked, isFalse);
      expect(net.sent, hasLength(2));
      expect(ChapterCache.count('2'), 1);
    });
  }

  test('已有页面备份也要让后台批量下载收到明确的 403，前台仍能读备份', () async {
    await PageStore.put(_urls.novelDetail('1'), File('test/data/wenku8/fixtures/novel_detail.html').readAsStringSync());
    await PageStore.put(_urls.catalogue('1'), _catalogue(['1']));
    final net = _Network((_) => _page('Error 1020', 403));
    final api = Api(_client(net), _urls, _base, 'guest');
    await expectLater(runInBackground(() => api.novel('1')), throwsA(predicate(accessDenied)));
    expect(net.sent, hasLength(1));
    expect((await api.novel('1')).catalogue.single.chapters.single.cid, '1');
  });

  test('私有页首次写盘与注销串行，同账号才等待且正文和时间戳都被清除', () async {
    const key = 'account|https://example.invalid/private';
    final started = Completer<void>(), release = Completer<void>();
    final write = PageStore.put(key, 'data', validatePrevious: (previous) async {
      expect(previous, isNull);
      started.complete();
      await release.future;
    });
    await started.future;
    final removed = PageStore.removeScope('account');
    await PageStore.put('other|url', 'other').timeout(_deadline);
    release.complete();
    await Future.wait([write, removed]);
    expect(await PageStore.get(key), isNull);
    expect(Hive.box('chapter_index').containsKey('pt|$key'), isFalse);
    expect(await PageStore.get('other|url'), 'other');
    final writing = PageStore.put(key, 'data' * 50000);
    await Future.wait([writing, PageStore.removeScope('account')]);
    expect(await PageStore.get(key), isNull);
    expect(Hive.box('chapter_index').containsKey('pt|$key'), isFalse);
  });

  test('Hive 索引事件发出后再完成内存计数，每个写入和删除批次都通知最终值', () async {
    final observed = <(String, int)>[];
    final counted = ChapterCache.changes.listen((aid) => observed.add((aid, ChapterCache.count(aid))));
    addTearDown(counted.cancel);
    final started = Completer<void>(), release = Completer<void>();
    ChapterCache.indexWriter = (idx, rows) async {
      await idx.putAll(rows);
      started.complete();
      await release.future;
    };
    addTearDown(() => ChapterCache.indexWriter = null);
    final write = ChapterCache.put('a', '1', Content(text: 'ok', images: []));
    await started.future;
    expect(ChapterCache.has('a', '1'), isTrue);
    expect(ChapterCache.count('a'), 0);
    expect(observed, isEmpty);
    release.complete();
    await write;
    await ChapterCache.removeChapters('a', ['1', '1'], compact: false);
    await Future<void>.delayed(Duration.zero);
    expect(observed, [('a', 1), ('a', 0)]);
  });

  test('打开章节库时清除缺索引的正文与缺正文的索引，不动元数据和网页时间戳', () async {
    final text = Hive.lazyBox('chapters');
    final idx = Hive.box('chapter_index');
    await ChapterCache.put('a', '1', Content(text: 'ok', images: []));
    await text.put('a:2', {'t': 'orphan', 'i': <String>[]});
    await idx.putAll({
      'a:3': 11,
      'meta:a': {'title': 'book', 'total': 3},
      'oimg|a': ['offline'],
      'pt|https://test': 7,
    });
    await ChapterCache.open();
    await ChapterCache.ensureTextReady();
    await ChapterCache.ensurePagesReady();
    expect(text.containsKey('a:2'), isFalse);
    expect(idx.containsKey('a:3'), isFalse);
    expect(idx.get('pt|https://test'), 7);
    expect(ChapterCache.offlineImages(), ['offline']);
    expect(ChapterCache.offline('a'), isTrue);
    expect(ChapterCache.count('a'), 1);
    expect((await ChapterCache.get('a', '1'))?.text, 'ok');
    await ChapterCache.removeChapters('a', ['1', '1']);
    expect(ChapterCache.count('a'), 0);
    expect(ChapterCache.cachedBooks(), isEmpty);
  });

  test('删除索引失败时无提前扣减，整书、单章、清已读及清自动缓存都能恢复计数', () async {
    await ChapterCache.put('a', '1', Content(text: 'retained', images: []));
    await box.put('read:a', ['1']);
    addTearDown(() => ChapterCache.indexDeleter = null);
    for (final action in <Future<void> Function()>[
      () => ChapterCache.remove('a'),
      () => ChapterCache.removeChapters('a', ['1']),
      ChapterCache.clearRead,
      ChapterCache.clearAuto,
    ]) {
      int? during;
      ChapterCache.indexDeleter = (_, _) async {
        during = ChapterCache.count('a');
        throw StateError('磁盘不可用');
      };
      await expectLater(action(), throwsStateError);
      expect(during, 1);
      expect(ChapterCache.count('a'), 1);
      expect((await ChapterCache.get('a', '1'))?.text, 'retained');
    }
  });

  test('删除整本前发出的导入，在等待目录期间被删除时不再下载、不回写正文', () async {
    await UnlockAddonStore.save(_addon('one'));
    final net = _Network((_) => ResponseBody.fromString('vol chapter1\nold', 200));
    final service = _service(net);
    final started = Completer<void>(), release = Completer<void>();
    final attempt = service.chapter('9', '1', (_) async {
      started.complete();
      await release.future;
      return _volumes(['1']);
    });
    await started.future;
    await ChapterCache.remove('9');
    release.complete();
    await expectLater(attempt, throwsA(isA<ChapterLockedException>()));
    expect(net.sent, isEmpty);
    expect(ChapterCache.count('9'), 0);
    expect(box.get('unlock:txt:9'), isNull);
  });

  test('主站正文尚未返回时清书，迟到的锁章不能启动整书导入', () async {
    await UnlockAddonStore.save(_addon('one'));
    final started = Completer<void>(), release = Completer<void>();
    final site = _Network((o) async {
      if (o.uri.queryParameters['cid'] == null) return _page(_catalogue(['1']));
      started.complete();
      await release.future;
      return _page('<div id="content">placeholder</div>');
    });
    final net = _Network((_) => ResponseBody.fromString('vol chapter1\nold', 200));
    final api = Api(_client(site), _urls, _base, 'guest', unlock: _service(net));
    final pending = api.chapter('9', '1');
    await started.future.timeout(_deadline);
    await ChapterCache.remove('9');
    release.complete();
    await expectLater(pending, throwsA(isA<ChapterLockedException>()));
    expect(site.sent, hasLength(1));
    expect(net.sent, isEmpty);
    expect(ChapterCache.count('9'), 0);
    expect(box.get('unlock:txt:9'), isNull);
  });

  test('整书导入等待目录时删掉另一章，仍可导入目标章且不复活被删章', () async {
    await UnlockAddonStore.save(_addon('one'));
    await ChapterCache.put('9', '2', Content(text: 'old', images: []));
    final started = Completer<void>(), release = Completer<void>();
    final service = _service(_Network((_) => ResponseBody.fromString('vol chapter1\nfirst\nvol chapter2\nsecond', 200)));
    final pending = service.chapter('9', '1', (_) async {
      started.complete();
      await release.future;
      return _volumes(['1', '2']);
    });
    await started.future;
    final cids = ['2'];
    final removed = ChapterCache.removeChapters('9', cids, compact: false);
    cids
      ..clear()
      ..add('1');
    await removed;
    release.complete();
    expect((await pending).text, 'first');
    expect(ChapterCache.has('9', '2'), isFalse);
    expect(ChapterCache.count('9'), 1);
  });

  test('整书导入等目录时删章并立即重下，新请求等待旧导入后共享一次新导入', () async {
    await UnlockAddonStore.save(_addon('one'));
    await ChapterCache.put('9', '2', Content(text: 'old', images: []));
    final started = Completer<void>(), release = Completer<void>();
    var requests = 0;
    final net = _Network((_) => ResponseBody.fromString('vol chapter1\nfirst\nvol chapter2\ncopy${++requests}', 200));
    final service = _service(net);
    final first = service.chapter('9', '1', (_) async {
      started.complete();
      await release.future;
      return _volumes(['1', '2']);
    });
    await started.future;
    await ChapterCache.removeChapters('9', ['2'], compact: false);
    final retries = [for (var i = 0; i < 2; i++) service.chapter('9', '2', (_) async => _volumes(['1', '2']))];
    await Future<void>.delayed(Duration.zero);
    expect(net.sent, isEmpty);
    release.complete();
    final result = await Future.wait([first, ...retries]).timeout(_deadline);
    expect(result.map((c) => c.text), ['first', 'copy2', 'copy2']);
    expect(net.sent, hasLength(2));
    expect((await ChapterCache.get('9', '2'))?.text, 'copy2');
  });

  test('共享导入的第一个节点缺一名等待者要求的章节，会补试下一节点', () async {
    await UnlockAddonStore.save(_addon('one'));
    final started = Completer<void>(), release = Completer<void>();
    final net = _Network((o) async {
      if (o.uri.host.startsWith('a.')) {
        started.complete();
        await release.future;
        return ResponseBody.fromString('vol chapter1\nfirst', 200);
      }
      return ResponseBody.fromString('vol chapter1\nfirst\nvol chapter2\nsecond', 200);
    });
    final service = _service(net);
    Future<List<CatVolume>> cat(CancelToken _) async => _volumes(['1', '2']);
    final first = service.chapter('9', '1', cat);
    await started.future;
    final second = service.chapter('9', '2', cat);
    await Future<void>.delayed(Duration.zero);
    release.complete();
    expect((await Future.wait([first, second])).map((c) => c.text), ['first', 'second']);
    expect(net.sent, hasLength(2));
    expect(ChapterCache.count('9'), 2);
  });

  test('只取过第一节点时未请求的章节不记为缺章', () async {
    await UnlockAddonStore.save(_addon('one'));
    final net = _Network((o) => ResponseBody.fromString(o.uri.host.startsWith('a.') ? 'vol chapter1\nfirst' : 'vol chapter2\nsecond', 200));
    final service = _service(net);
    Future<List<CatVolume>> cat(CancelToken _) async => _volumes(['1', '2']);
    expect((await service.chapter('9', '1', cat)).text, 'first');
    expect((await service.chapter('9', '2', cat)).text, 'second');
    expect(ChapterCache.count('9'), 2);
  });

  for (final remove in [true, false]) {
    test('${remove ? '移除' : '更换'}扩展使等目录的旧任务失效，清理所有书的缺章记录', () async {
      await UnlockAddonStore.save(_addon('one'));
      await box.putAll({
        'unlock:txt:old': {'ts': 1},
        'unlock:txt:other': {'ts': 1},
        'other': 'keep',
      });
      final service = _service(_Network((_) => fail('旧配置继续下载')));
      final started = Completer<CancelToken>();
      final release = Completer<List<CatVolume>>();
      final result = expectLater(service.chapter('9', '1', (token) {
        started.complete(token);
        return release.future;
      }), _cancelled);
      final token = await started.future;
      if (remove) {
        await UnlockAddonStore.clear();
      } else {
        await UnlockAddonStore.save(_addon('two'));
      }
      await result.timeout(_deadline);
      expect(token.isCancelled, isTrue);
      release.complete(_volumes(['1']));
      await Future<void>.delayed(Duration.zero);
      expect(box.keys.whereType<String>().where((k) => k.startsWith('unlock:txt:')), isEmpty);
      expect(box.get('other'), 'keep');
      expect(ChapterCache.count('9'), 0);
    });
  }

  test('写入索引期间切换扩展，旧批次回滚并恢复之前的正文和计数', () async {
    await UnlockAddonStore.save(_addon('one'));
    final service = _service(_Network((_) => ResponseBody.fromString('vol chapter1\nnew\nvol chapter2\nsecond', 200)));
    await ChapterCache.put('9', '1', Content(text: 'placeholder', images: []));
    final writing = Completer<void>(), finish = Completer<void>();
    ChapterCache.indexWriter = (box, rows) async {
      writing.complete();
      await finish.future;
      await box.putAll(rows);
    };
    addTearDown(() => ChapterCache.indexWriter = null);
    final result = expectLater(service.chapter('9', '2', (_) async => _volumes(['1', '2'])), _cancelled);
    await writing.future.timeout(_deadline);
    await UnlockAddonStore.save(_addon('two'));
    finish.complete();
    await result;
    ChapterCache.evictMemory();
    expect((await ChapterCache.get('9', '1'))?.text, 'placeholder');
    expect(await ChapterCache.get('9', '2'), isNull);
    expect(ChapterCache.length('9', '1'), 'placeholder'.length);
    expect(ChapterCache.count('9'), 1);
    expect(box.containsKey('unlock:txt:9'), isFalse);
  });

  test('备用 API 过滤后为空或仍为占位符时继续尝试健康节点', () async {
    await UnlockAddonStore.save(_addon('one', api: true));
    final net = _Network((o) => ResponseBody.fromString(switch (o.uri.host[0]) {
      'a' => '---',
      'b' => 'placeholder',
      _ => 'usable',
    }, 200));
    expect((await _service(net).chapter('1', '1', (_) async => [])).text, 'usable');
    expect(net.sent, hasLength(3));
  });

  test('第一个整书节点有数据但拆章失败，继续选择第二个可用节点', () async {
    await UnlockAddonStore.save(_addon('one'));
    final net = _Network((o) => ResponseBody.fromString(o.uri.host.startsWith('a.') ? 'unmatched' : 'vol chapter1\nusable', 200));
    expect((await _service(net).chapter('1', '1', (_) async => _volumes(['1']))).text, 'usable');
    expect(net.sent, hasLength(2));
    expect(ChapterCache.count('1'), 1);
  });

  test('整书内容匹配目录但全是占位符时也继续尝试其他节点', () async {
    await UnlockAddonStore.save(_addon('one'));
    final net = _Network((o) => ResponseBody.fromString(o.uri.host.startsWith('a.') ? 'vol chapter1\nplaceholder' : 'vol chapter1\nusable', 200));
    expect((await _service(net).chapter('1', '1', (_) async => _volumes(['1']))).text, 'usable');
    expect(net.sent, hasLength(2));
  });

  test('下载控制器销毁时同时释放运行中和排队的 start，即使请求不响应取消', () async {
    final api = _HangingApi();
    final c = ProviderContainer(overrides: [apiProvider.overrideWithValue(api), imageStoreProvider.overrideWithValue(_Images())]);
    final ctrl = c.read(downloadProvider.notifier);
    final a = ctrl.start('11', 'A', _volumes(['1']).single.chapters);
    final token = await api.started.future;
    final b = ctrl.start('12', 'B', _volumes(['2']).single.chapters);
    await Hive.box('chapter_index').flush();
    await Future<void>.delayed(Duration.zero);
    c.dispose();
    await Future.wait([a, b]).timeout(_deadline);
    expect(token.isCancelled, isTrue);
    api.pending.complete(Content(text: 'late', images: []));
    await Future<void>.delayed(Duration.zero);
    expect(ChapterCache.count('11'), 0);
  });

  test('下载依赖初始化失败时完成 start 并继续处理下一本书', () async {
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [apiProvider.overrideWith((_) => throw StateError('api init failed'))],
    );
    addTearDown(c.dispose);
    final ctrl = c.read(downloadProvider.notifier);
    await Future.wait([for (final aid in ['11', '12']) ctrl.start(aid, aid, _volumes(['1']).single.chapters)]).timeout(_deadline);
    for (final aid in ['11', '12']) {
      final state = c.read(downloadProvider)[aid]!;
      expect(state.running, isFalse);
      expect(state.error, contains('api init failed'));
    }
  });

  test('书架推送进行中新增的操作会补推，前一条结果不明的操作不会重试', () async {
    await box.putAll({'lib:imported': _uid, 'lib:opsFor': _uid});
    final api = _Shelf();
    final c = ProviderContainer(overrides: [sessionProvider.overrideWith(_Online.new), apiProvider.overrideWithValue(api)]);
    addTearDown(c.dispose);
    final library = c.read(libraryProvider.notifier);
    await library.add('1', 'one', '');
    await api.first.future.timeout(_deadline);
    await library.add('2', 'two', '');
    api.release.complete();
    await api.second.future.timeout(_deadline);
    await Future<void>.delayed(Duration.zero);
    await box.flush();
    expect(api.calls, ['1', '2']);
    final ops = box.get('lib:ops') as Map;
    expect(ops.keys, ['1']);
    expect(ops['1']['phase'], 'sent');
  });

  test('Bangumi 没有书名时不记七天未命中，只有空白的书名允许回退到 fallbackTitle', () async {
    await shelf(['1'], title: '　 ');
    final net = _Network((_) => ResponseBody.fromString('{"data":[]}', 200, headers: {'content-type': ['application/json']}));
    final bgm = BangumiCovers(Dio()..httpClientAdapter = net);
    expect(await bgm.subjectInfo('1'), isNull);
    expect(await bgm.subjectInfo('1', fallbackTitle: ' '), isNull);
    expect(box.get('bgm_info:1'), isNull);
    expect(box.get('bgm:1'), isNull);
    expect(net.sent, isEmpty);
    expect(await bgm.subjectInfo('1', fallbackTitle: '  valid  '), isNull);
    expect(net.sent.single.data['keyword'], 'valid');
    expect(box.get('bgm_info:1')['id'], 0);
  });

  test('用户查看预取中的卷时提升到前台，暂停的其他后台卷保持等待', () async {
    await shelf(['1', '2']);
    for (final aid in ['1', '2']) {
      await Volumes.saveCatalogue(aid, _volumes(['1']));
    }
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final queue = c.read(volumeCoverQueueProvider)..pauseBackground();
    await queue.prefetchAll(['1', '2']);
    expect(Volumes.cover('2', 'vol'), isNull);
    queue.get('2', Volumes.of('2').first);
    await Future<void>.delayed(Duration.zero);
    await box.flush();
    expect(Volumes.cover('2', 'vol'), '');
    expect(Volumes.cover('1', 'vol'), isNull);
  });

  for (final change in ['manual', 'illus']) {
    test('自动封面处理中 ${change == 'manual' ? '用户手选封面' : '插图 cid 变动'}，丢弃迟到的结果', () async {
      await shelf(['1']);
      Future<void> volume(String cid) => box.put('vols:1', [
        {'t': 'vol', 'c': [cid], 'i': cid},
      ]);
      await volume('i');
      await ChapterCache.put('1', 'i', Content(text: '', images: ['https://image.example.invalid/cover.png']));
      final images = _Images();
      final c = ProviderContainer(overrides: [imageStoreProvider.overrideWithValue(images)]);
      addTearDown(c.dispose);
      final queue = c.read(volumeCoverQueueProvider);
      final job = queue.prefetchAll(['1']);
      await images.started.future.timeout(_deadline);
      if (change == 'manual') {
        await Volumes.setCover('1', 'vol', 'manual', picked: true);
      } else {
        await volume('new');
      }
      images.bytes.complete(base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M/wHwAF/gL+Xw8Z9QAAAABJRU5ErkJggg=='));
      await job.timeout(_deadline);
      expect(Volumes.cover('1', 'vol'), change == 'manual' ? 'manual' : isNull);
      expect(Volumes.isManualCover('1', 'vol'), change == 'manual');
      if (change == 'illus') {
        const fresh = 'https://image.example.invalid/new.png';
        await ChapterCache.put('1', 'new', Content(text: '', images: [fresh]));
        final updated = box.watch(key: 'vcover2:1').first;
        queue.get('1', Volumes.of('1').single);
        await updated.timeout(_deadline);
        await box.flush();
        expect(Volumes.cover('1', 'vol'), startsWith(fresh));
      }
    });
  }

  test('超过 512 卷没有 Bangumi 匹配时，单次任务能结束并归还事件循环', () async {
    await shelf(['1']);
    final titles = [for (var i = 1; i <= 540; i++) 'extra$i'];
    await box.putAll({
      'vols:1': [for (final title in titles) {'t': title, 'c': <String>[]}],
      'vcover2:1': {for (final title in titles) title: ''},
    });
    final bgm = _Series();
    final c = ProviderContainer(overrides: [bangumiProvider.overrideWithValue(bgm)]);
    addTearDown(c.dispose);
    c.read(volumeCoverQueueProvider).get('1', Volumes.of('1').first);
    await bgm.called.future.timeout(_deadline);
    await Future<void>.delayed(Duration.zero);
    expect(Volumes.covers('1').values.every((cover) => cover.isEmpty), isTrue);
  });

  test('诊断导出按字段名遮盖元数据，Cookie 整行及带转义的 JSON 密钥不会残留值', () {
    DiagLog.info('http', 'Cookie: plain=firstSecret; second=secondSecret\nX-Test: keep');
    DiagLog.record('json', r'{"password":"embedded \"thirdSecret\" value","access_token":"fourthSecret","cookie":"a=fifthSecret; b=sixthSecret","n":7}');
    final report = DiagLog.dump(meta: {'Authorization': 'seventhSecret', 'WebDAV password': 'eighthSecret', 'sync:pass': 'ninthSecret', 'device': 'ok'});
    expect(report, isNot(contains('Secret')));
    expect(report, contains('"n":7'));
    expect(report, contains('X-Test: keep'));
    expect(report, contains('device: ok'));
    expect(report, contains('[REDACTED]'));
  });

  test('诊断日志按完整值遮盖混合 Map 中的引号、转义和嵌套容器', () {
    for (final raw in [
      r'{token: "a,syntheticPart", n: 7}',
      r"{token: 'a,\'}syntheticPart', n: 7}",
      r'{token: "a\",}syntheticPart", n: 7}',
      r'{token: [1, {"key": ["a,]", "syntheticPart"]}], n: 7}',
      r'{user: me, "password": {a: "}", b: ["syntheticPart"]}, n: 7}',
    ]) {
      final clean = sanitizeDiagnosticText(raw);
      expect(clean, isNot(contains('syntheticPart')), reason: raw);
      expect(clean, contains('[REDACTED]'));
      expect(clean, contains('n: 7'));
    }
  });

  test('诊断日志过滤数组、转义键、折行头、嵌套对象和带空格的凭据', () {
    DiagLog.record('json', r'{"Cookie":["a=Secret1","b=Secret2"],"pa\u0073sword":{"value":"Secret3"},"n":7}', StackTrace.current);
    DiagLog.info('http', 'Cookie: a=Secret4;\r\n b=Secret5;\r\n\tc=Secret6\r\nX-Status: ok');
    DiagLog.record('map', {'rows': [{'password': 'two words Secret7'}]});
    DiagLog.info('embedded', r'payload: {"head":{"Authoriz\u0061tion":["Secret8"]}}');
    DiagLog.info('escaped', r'payload: {\"Cookie\":[\"a=Secret11\",\"b=Secret12\"]}');
    DiagLog.info('map', 'headers: {user: test, nested: {password: more words Secret13}}');
    final report = DiagLog.dump(meta: {'config': {'access_token': 'two words Secret9'}}, extraError: {'secret': 'other Secret10'});
    expect(report, isNot(contains('Secret')));
    expect(report, contains('X-Status: ok'));
    expect(report, contains('"n":7'));
  });
}
