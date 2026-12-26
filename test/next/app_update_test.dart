import 'dart:async';
import 'dart:io';

import 'package:ark_novel/next/app_prefs.dart';
import 'package:ark_novel/next/app_release.dart';
import 'package:ark_novel/next/app_update.dart';
import 'package:ark_novel/next/meta_cache.dart';
import 'package:ark_novel/next/pages/app_update_panel.dart';
import 'package:ark_novel/next/session.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:package_info_plus/package_info_plus.dart';

const _payload = [1, 2, 3, 4];
const _install = MethodChannel('ark/app_update');
final _installed = PackageInfo(appName: 'Ark Novel', packageName: 'ark_novel', version: '1.13.0', buildNumber: '57');

class _Proxy extends HttpProxyController {
  @override
  String build() => 'first:80';

  @override
  Future<void> set(String proxy) async => state = proxy;
}

// 在 HttpClient 边界暂停 I/O，让代理、Dio 以及 Riverpod 的生命周期都走生产路径。
class _Http extends Fake implements HttpClient {
  _Http(this.respond);
  final Future<HttpClientResponse> Function(Uri) respond;
  final proxies = <String>[];
  bool closed = false;
  @override
  Duration? connectionTimeout;
  @override
  String Function(Uri)? findProxy;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    if (closed) throw StateError('closed');
    proxies.add(findProxy!(url));
    return _Request(() => respond(url));
  }

  @override
  void close({bool force = false}) => closed = true;
}

class _Headers extends Fake implements HttpHeaders {
  _Headers([this.location]);
  final String? location;
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
  @override
  void forEach(void Function(String, List<String>) action) {
    if (location != null) action('location', [location!]);
  }
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.respond);
  final Future<HttpClientResponse> Function() respond;
  @override
  final headers = _Headers();
  @override
  bool followRedirects = false;
  @override
  int maxRedirects = 0;
  @override
  bool persistentConnection = true;
  @override
  Future<HttpClientResponse> close() => respond();
  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}
}

class _Response extends StreamView<List<int>> with Fake implements HttpClientResponse {
  _Response(super.stream, {String? location}) : headers = _Headers(location);
  @override
  final _Headers headers;
  @override
  int get statusCode => isRedirect ? 302 : 200;
  @override
  bool get isRedirect => headers.location != null;
  @override
  List<RedirectInfo> get redirects => [];
  @override
  String get reasonPhrase => '';
}

class _Releases extends AppReleaseClient {
  int checks = 0;
  int downloads = 0;
  String version = '1.14.0';
  bool offline = false;
  Completer<AppRelease>? pendingCheck;
  final checking = Completer<void>();
  Completer<void>? wait;
  var started = Completer<void>();

  @override
  Future<AppRelease> latest(AppPackage platform, CancelToken token) async {
    checks++;
    if (!checking.isCompleted) checking.complete();
    if (pendingCheck != null) return pendingCheck!.future;
    if (offline) throw const SocketException('offline');
    return AppRelease(version, platform, sha256.convert(_payload).toString());
  }

  @override
  Future<File> download(
    AppRelease release,
    Directory cache,
    CancelToken token, {
    required void Function(int received, int? total) onProgress,
    required void Function() onVerify,
  }) async {
    downloads++;
    onProgress(1, 4);
    if (!started.isCompleted) started.complete();
    if (wait != null) await wait!.future;
    if (token.isCancelled) throw token.cancelError!;
    onVerify();
    final file = release.fileIn(cache);
    await file.parent.create(recursive: true);
    return file.writeAsBytes(_payload);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late _Releases client;

  setUpAll(() async {
    root = Directory.systemTemp.createTempSync('ark_app_update_test');
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => root.path);
    Hive.init(root.path);
    await Hive.openBox('session');
    await MetaCache.open();
  });

  setUp(() async {
    client = _Releases();
    final cache = Directory('${root.path}/ark_updates');
    if (cache.existsSync()) cache.deleteSync(recursive: true);
    await Hive.box('session').clear();
    await MetaCache.deleteMetaOnly('app:release');
  });

  tearDown(() {
    client.close();
    messenger.setMockMethodCallHandler(_install, null);
  });

  tearDownAll(() async {
    await Hive.close();
    root.deleteSync(recursive: true);
  });

  ProviderContainer container({AppPackage? platform = AppPackage.android, Future<PackageInfo> Function()? installed, bool realClient = false}) {
    final scope = ProviderContainer(retry: (_, _) => null, overrides: [
      appPackageProvider.overrideWithValue(platform),
      installedAppProvider.overrideWith((_) async => installed == null ? _installed : await installed()),
      if (realClient) proxyProvider.overrideWith(_Proxy.new) else appReleaseClientProvider.overrideWithValue(client),
    ]);
    addTearDown(scope.dispose);
    return scope;
  }

  test('检查重定向和下载接收中切换代理，当前任务继续，新任务使用新代理，结束即关闭连接', () async {
    final scope = container(realClient: true);
    final proxy = scope.read(proxyProvider.notifier);
    final controller = scope.read(appUpdateProvider.notifier);
    final clients = <_Http>[];
    final redirect = Completer<HttpClientResponse>();
    final requested = Completer<void>();
    final downloading = Completer<void>();
    final stream = StreamController<Uint8List>(onListen: downloading.complete);
    addTearDown(() => stream.close().ignore());
    Future<HttpClientResponse> respond(Uri uri) async {
      if (uri.path.contains('/latest/')) {
        requested.complete();
        return redirect.future;
      }
      if (uri.path.endsWith('/SHA256SUMS')) {
        final manifest = '${sha256.convert(_payload)}  ArkNovel-1.14.0-android-arm64.apk';
        return _Response(Stream.value(Uint8List.fromList(manifest.codeUnits)));
      }
      return _Response(stream.stream);
    }

    await HttpOverrides.runZoned(() async {
      final checking = controller.check();
      await requested.future.timeout(const Duration(seconds: 3));
      await proxy.set('second:80');
      redirect.complete(_Response(const Stream.empty(), location: '/chenshi221/ark_novel/releases/download/ark_novel-v1.14.0/SHA256SUMS'));
      expect(await checking, '1.14.0');
      expect(clients.single.proxies, ['PROXY first:80', 'PROXY first:80']);
      expect(clients.single.closed, isTrue);
      final task = controller.download();
      await downloading.future.timeout(const Duration(seconds: 3));
      stream.add(Uint8List.fromList([1, 2]));
      await proxy.set('third:80');
      expect(clients.last.closed, isFalse);
      stream.add(Uint8List.fromList([3, 4]));
      await stream.close();
      await task;
      expect(scope.read(appUpdateProvider).phase, UpdatePhase.ready);
      expect(clients.last.proxies, ['PROXY second:80']);
      expect(clients.last.closed, isTrue);
    }, createHttpClient: (_) {
      final http = _Http(respond);
      clients.add(http);
      return http;
    });
  });

  test('每天检查一次，重启沿用当日结果，手动检查始终可以刷新', () async {
    final scope = container();
    final action = scope.read(appUpdateProvider.notifier);
    expect(await action.check(automatic: true), '1.14.0');
    expect(await action.check(automatic: true), isNull);
    await Hive.lazyBox(MetaCache.boxName).flush();
    final restarted = container();
    expect(await restarted.read(appUpdateProvider.notifier).check(automatic: true), isNull);
    expect(restarted.read(appUpdateProvider).phase, UpdatePhase.available);
    expect(client.checks, 1);
    expect(client.downloads, 0);
    client.version = '1.13.0';
    await action.check();
    expect(client.checks, 2);
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.current);
    expect(Hive.box('session').get('sync:prefsTs'), isNull);
  });

  test('自动检查关闭后不联网，手动检查可用，不支持的平台不获取其他平台安装包', () async {
    await AppPrefs.write(P.appUpdateAuto, false);
    final scope = container();
    final action = scope.read(appUpdateProvider.notifier);
    await action.check(automatic: true);
    await container(platform: null).read(appUpdateProvider.notifier).check();
    expect(client.checks, 0);
    await action.check();
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.available);
    expect(client.checks, 1);
  });

  test('后台网络错误静默处理，手动检查显示原因，恢复网络后可以重试', () async {
    final scope = container();
    final action = scope.read(appUpdateProvider.notifier);
    client.offline = true;
    await action.check(automatic: true);
    expect(scope.read(appUpdateProvider).error, isNull);
    await action.check();
    expect(scope.read(appUpdateProvider).error, contains('网络'));
    client.offline = false;
    await action.check();
    expect(scope.read(appUpdateProvider).error, isNull);
    expect(client.downloads, 0);
  });

  test('首次读取本机版本失败单独提示，手动重试刷新失败的 Provider', () async {
    var attempts = 0;
    final scope = container(installed: () async {
      if (++attempts == 1) throw PlatformException(code: 'unavailable');
      return _installed;
    });
    final action = scope.read(appUpdateProvider.notifier);
    await action.check();
    expect(scope.read(appUpdateProvider).error, contains('本机'));
    expect(scope.read(appUpdateProvider).error, isNot(contains('GitHub')));
    expect(client.checks, 0);
    expect(await action.check(), '1.14.0');
    expect(scope.read(installedAppProvider).requireValue, _installed);
    await action.check();
    expect(attempts, 2);
    expect(client.checks, 2);
  });

  test('刷新后旧检查迟到，不更改新版本、提醒和缓存', () async {
    final scope = container();
    final action = scope.read(appUpdateProvider.notifier);
    final old = client.pendingCheck = Completer<AppRelease>();
    final checking = action.check();
    await client.checking.future;
    expect(scope.refresh(appUpdateProvider).phase, UpdatePhase.idle);
    client.pendingCheck = null;
    client.version = '1.15.0';
    expect(await scope.read(appUpdateProvider.notifier).check(), '1.15.0');
    old.complete(AppRelease('1.14.0', AppPackage.android, sha256.convert(_payload).toString()));
    expect(await checking, isNull);
    expect(scope.read(appUpdateProvider).release?.version, '1.15.0');
    await Hive.lazyBox(MetaCache.boxName).flush();
    expect((await MetaCache.getMetaOnlyMap('app:release'))?['version'], '1.15.0');
  });

  test('同步监听器在检查完成时立刻下载，检查收尾不清除新下载的取消令牌', () async {
    final scope = container();
    final action = scope.read(appUpdateProvider.notifier);
    final wait = client.wait = Completer<void>();
    Future<void>? task;
    final listener = scope.listen(appUpdateProvider, (_, next) {
      if (next.phase == UpdatePhase.available) task ??= action.download();
    });
    await action.check();
    await client.started.future;
    listener.close();
    action.cancelDownload();
    wait.complete();
    await task;
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.available);
    expect(scope.read(appUpdateProvider).file, isNull);
  });

  test('刷新后旧下载迟到，不能覆盖新任务或清除它的取消令牌', () async {
    final scope = container();
    final first = scope.read(appUpdateProvider.notifier);
    await first.check();
    final old = client.wait = Completer<void>();
    final oldTask = first.download();
    await client.started.future;
    expect(scope.refresh(appUpdateProvider).phase, UpdatePhase.idle);
    final current = scope.read(appUpdateProvider.notifier);
    client.version = '1.15.0';
    await current.check();
    client.started = Completer<void>();
    final wait = client.wait = Completer<void>();
    final newTask = current.download();
    await client.started.future;
    old.complete();
    await oldTask;
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.downloading);
    expect(scope.read(appUpdateProvider).release?.version, '1.15.0');
    current.cancelDownload();
    wait.complete();
    await newTask;
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.available);
    expect(scope.read(appUpdateProvider).error, isNull);
  });

  for (final handedOff in [false, true]) {
    test('安装${handedOff ? '交接后' : '校验中'}刷新，不再交接或写入旧状态', () async {
      final scope = container();
      final action = scope.read(appUpdateProvider.notifier);
      await action.check();
      await action.download();
      final called = Completer<void>();
      final result = Completer<bool>();
      messenger.setMockMethodCallHandler(_install, (_) {
        called.complete();
        return result.future;
      });
      final opening = action.open();
      if (handedOff) await called.future;
      expect(scope.refresh(appUpdateProvider).phase, UpdatePhase.idle);
      result.complete(false);
      await opening;
      expect(called.isCompleted, handedOff);
      expect(scope.read(appUpdateProvider).phase, UpdatePhase.idle);
    });
  }

  test('下载中保留进度、防重复触发并可取消，下载完成后不自动安装', () async {
    final scope = container();
    final action = scope.read(appUpdateProvider.notifier);
    await action.check();
    client.wait = Completer<void>();
    final task = action.download();
    await client.started.future;
    await action.download();
    await action.check();
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.downloading);
    expect(scope.read(appUpdateProvider).received, 1);
    expect(scope.read(appUpdateProvider).total, 4);
    action.cancelDownload();
    client.wait!.complete();
    await task;
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.available);
    expect(scope.read(appUpdateProvider).error, isNull);
    expect(client.downloads, 1);
    expect(client.checks, 1);
    await action.download();
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.ready);
  });

  test('Android 授权后需主动继续安装，交接前文件变动时拒绝打开', () async {
    final scope = container();
    final action = scope.read(appUpdateProvider.notifier);
    var calls = 0;
    messenger.setMockMethodCallHandler(_install, (call) async {
      expect(call.method, 'install');
      expect(call.arguments, '1.14.0');
      return ++calls > 1;
    });
    await action.check();
    await action.download();
    expect(calls, 0);
    await action.open();
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.permission);
    await action.open();
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.ready);
    final file = scope.read(appUpdateProvider).file!;
    await file.writeAsString('changed');
    await action.open();
    expect(calls, 2);
    expect(file.existsSync(), isFalse);
    expect(scope.read(appUpdateProvider).error, contains('校验失败'));
  });

  for (final platform in [AppPackage.macos, AppPackage.windows]) {
    test('${platform.name} 只在点击打开后将本地文件交给系统，打开失败可重试', () async {
      const launcher = MethodChannel('plugins.flutter.io/url_launcher');
      final scope = container(platform: platform);
      final action = scope.read(appUpdateProvider.notifier);
      final urls = <String>[];
      messenger.setMockMethodCallHandler(launcher, (call) async {
        urls.add(call.arguments['url'] as String);
        return urls.length > 1;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
      await action.check();
      await action.download();
      final file = scope.read(appUpdateProvider).file!;
      expect(urls, isEmpty);
      await action.open();
      expect(scope.read(appUpdateProvider).error, contains('系统无法打开'));
      expect(scope.read(appUpdateProvider).phase, UpdatePhase.ready);
      await action.open();
      expect(scope.read(appUpdateProvider).error, isNull);
      expect(urls, [file.uri.toString(), file.uri.toString()]);
      expect(file.path, endsWith(platform.suffix));
      expect(client.downloads, 1);
    });
  }

  test('断网保留已验证的包，重启后用缓存摘要复核，损坏后需重新下载', () async {
    final scope = container();
    final action = scope.read(appUpdateProvider.notifier);
    await action.check();
    await action.download();
    final file = scope.read(appUpdateProvider).file!;
    client.offline = true;
    await action.check();
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.ready);
    expect(scope.read(appUpdateProvider).error, contains('网络'));
    await Hive.lazyBox(MetaCache.boxName).flush();
    final restarted = container();
    await restarted.read(appUpdateProvider.notifier).check(automatic: true);
    expect(restarted.read(appUpdateProvider).phase, UpdatePhase.ready);
    expect(restarted.read(appUpdateProvider).file?.path, file.path);
    await file.writeAsString('changed');
    final again = container();
    await again.read(appUpdateProvider.notifier).check(automatic: true);
    expect(again.read(appUpdateProvider).phase, UpdatePhase.available);
    expect(again.read(appUpdateProvider).file, isNull);
    expect(client.checks, 2);
    expect(client.downloads, 1);
  });

  test('本地恢复只接受适用且校验通过的新版本，过期摘要不延后正常的联网检查', () async {
    final release = AppRelease('1.14.0', AppPackage.android, sha256.convert(_payload).toString());
    final file = release.fileIn(root);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(_payload);
    await MetaCache.putMetaOnlyMap('app:release', {
      'ts': DateTime.now().subtract(const Duration(days: 2)).millisecondsSinceEpoch,
      'platform': release.platform.name,
      'version': release.version,
      'sha256': release.checksum,
    });
    final scope = container();
    final current = container(installed: () async => PackageInfo(appName: 'Ark Novel', packageName: 'ark_novel', version: '1.14.0', buildNumber: '60'));
    final other = container(platform: AppPackage.macos);
    for (final invalid in [current, other]) {
      await invalid.read(appUpdateProvider.notifier).restoreDownload();
      expect(invalid.read(appUpdateProvider).phase, UpdatePhase.idle);
    }
    await scope.read(appUpdateProvider.notifier).restoreDownload();
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.ready);
    expect(scope.read(appUpdateProvider).file?.path, file.path);
    await file.writeAsString('changed');
    final damaged = container();
    await damaged.read(appUpdateProvider.notifier).restoreDownload();
    expect(damaged.read(appUpdateProvider).phase, UpdatePhase.idle);
    expect(client.checks, 0);
    expect(client.downloads, 0);
    await scope.read(appUpdateProvider.notifier).check(automatic: true);
    expect(client.checks, 1);
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.available);
  });

  test('本地恢复期间发起手动检查，以新检查结果为准', () async {
    final first = container().read(appUpdateProvider.notifier);
    await first.check();
    await first.download();
    await Hive.lazyBox(MetaCache.boxName).flush();
    final read = Completer<void>();
    final version = Completer<PackageInfo>();
    final scope = container(installed: () {
      read.complete();
      return version.future;
    });
    final action = scope.read(appUpdateProvider.notifier);
    final restore = action.restoreDownload();
    await read.future;
    client.version = '1.15.0';
    final check = action.check();
    version.complete(_installed);
    await restore;
    expect(await check, '1.15.0');
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.available);
    expect(scope.read(appUpdateProvider).release?.version, '1.15.0');
  });

  test('校验后更新目录换成符号链接，不从链接恢复、打开或删除外部文件', () async {
    final scope = container();
    final action = scope.read(appUpdateProvider.notifier);
    await action.check();
    await action.download();
    await Hive.lazyBox(MetaCache.boxName).flush();
    final file = scope.read(appUpdateProvider).file!;
    final outside = await Directory.systemTemp.createTemp('ark-update-other-');
    final moved = await file.parent.rename('${outside.path}/files');
    final link = await Link(file.parent.path).create(moved.path);
    addTearDown(() async {
      await link.delete();
      await outside.delete(recursive: true);
    });
    var installs = 0;
    messenger.setMockMethodCallHandler(_install, (_) async => ++installs > 0);
    final restarted = container();
    await restarted.read(appUpdateProvider.notifier).restoreDownload();
    expect(restarted.read(appUpdateProvider).phase, UpdatePhase.idle);
    await action.open();
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.available);
    expect(installs, 0);
    expect(file.readAsBytesSync(), _payload);
  }, skip: Platform.isWindows);

  test('安装前整个缓存目录被回收，提示重新下载', () async {
    final scope = container();
    final action = scope.read(appUpdateProvider.notifier);
    await action.check();
    await action.download();
    await scope.read(appUpdateProvider).file!.parent.delete(recursive: true);
    await action.open();
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.available);
    expect(scope.read(appUpdateProvider).error, contains('重新下载'));
  });

  test('Android 签名不同不提供继续安装或重复下载，新版发布后可再次下载', () async {
    final scope = container();
    final action = scope.read(appUpdateProvider.notifier);
    messenger.setMockMethodCallHandler(_install, (_) async => throw PlatformException(code: 'wrong_signature'));
    await action.check();
    await action.download();
    await action.open();
    expect(scope.read(appUpdateProvider).error, contains('签名'));
    expect(scope.read(appUpdateProvider).file, isNull);
    await action.check();
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.blocked);
    await action.download();
    expect(client.downloads, 1);
    client.version = '1.14.1';
    await action.check();
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.available);
  });

  test('Android 交接时 APK 被清理，同版本可重新下载', () async {
    final scope = container();
    final action = scope.read(appUpdateProvider.notifier);
    await action.check();
    await action.download();
    final file = scope.read(appUpdateProvider).file!;
    messenger.setMockMethodCallHandler(_install, (_) async {
      await file.delete();
      throw PlatformException(code: 'missing_apk');
    });
    await action.open();
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.available);
    expect(scope.read(appUpdateProvider).file, isNull);
    expect(scope.read(appUpdateProvider).error, contains('重新下载'));
    await action.download();
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.ready);
    expect(client.downloads, 2);
  });

  for (final code in ['wrong_package', 'invalid_apk', 'old_apk']) {
    test('Android 确定性包校验错误 $code 持续阻止同一安装包', () async {
      final scope = container();
      final action = scope.read(appUpdateProvider.notifier);
      messenger.setMockMethodCallHandler(_install, (_) async => throw PlatformException(code: code));
      await action.check();
      await action.download();
      await action.open();
      expect(scope.read(appUpdateProvider).phase, UpdatePhase.blocked);
      await action.check();
      expect(scope.read(appUpdateProvider).phase, UpdatePhase.blocked);
      expect(scope.read(appUpdateProvider).file, isNull);
    });
  }

  for (final (code, hint) in [('read_failed', '读取安装包'), ('permission_unavailable', '安装未知应用')]) {
    test('Android $code 保留已校验文件并提供操作指引，用户可主动重试', () async {
      final scope = container();
      final action = scope.read(appUpdateProvider.notifier);
      var attempts = 0;
      messenger.setMockMethodCallHandler(_install, (_) async {
        if (++attempts == 1) throw PlatformException(code: code);
        return true;
      });
      await action.check();
      await action.download();
      await action.open();
      expect(scope.read(appUpdateProvider).phase, UpdatePhase.ready);
      expect(scope.read(appUpdateProvider).error, contains(hint));
      await action.open();
      expect(attempts, 2);
      expect(scope.read(appUpdateProvider).error, isNull);
      expect(client.downloads, 1);
    });
  }

  testWidgets('关闭自动检查，授权时进程被回收，离线打开面板只复核缓存，不自动安装', (tester) async {
    var installs = 0;
    messenger.setMockMethodCallHandler(_install, (_) async => ++installs > 1);
    final restarted = container();
    await tester.runAsync(() async {
      await AppPrefs.write(P.appUpdateAuto, false);
      final previous = container();
      final action = previous.read(appUpdateProvider.notifier);
      await action.check();
      await action.download();
      await action.open();
      expect(previous.read(appUpdateProvider).phase, UpdatePhase.permission);
      // 重开磁盘缓存，避免在 Widget 测试的虚拟时钟中持有 LazyBox 的文件读锁。
      await Hive.lazyBox(MetaCache.boxName).close();
      await Hive.openBox(MetaCache.boxName);
      addTearDown(() async {
        await Hive.box(MetaCache.boxName).close();
        await MetaCache.open();
      });
      client.offline = true;
      await restarted.read(installedAppProvider.future);
    });
    await tester.pumpWidget(UncontrolledProviderScope(
      container: restarted,
      child: const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: AppUpdatePanel()))),
    ));
    for (var i = 0; i < 50 && restarted.read(appUpdateProvider).phase != UpdatePhase.ready; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump();
    }
    expect(restarted.read(appUpdateProvider).phase, UpdatePhase.ready);
    await tester.pumpAndSettle();
    expect(find.text('安装更新'), findsOneWidget);
    expect(client.checks, 1);
    expect(client.downloads, 1);
    expect(installs, 1);
  });

  testWidgets('应用更新展示本机版本、手动检查和下载操作，支持小屏和关闭每日检查', (tester) async {
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final scope = container(platform: AppPackage.macos);
    await tester.runAsync(() => scope.read(installedAppProvider.future));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope,
      child: const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: AppUpdatePanel()))),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('1.13.0'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.byType(Switch));
      await Hive.box('session').flush();
      final result = Completer<void>();
      final listener = scope.listen(appUpdateProvider, (_, next) {
        if (!next.busy && !result.isCompleted) result.complete();
      });
      await tester.tap(find.text('检查更新'));
      await result.future.timeout(const Duration(seconds: 5));
      listener.close();
      await Hive.lazyBox(MetaCache.boxName).flush();
    });
    expect(scope.read(appUpdateProvider).phase, UpdatePhase.available);
    await tester.pumpAndSettle();
    expect(AppPrefs.read(P.appUpdateAuto, true), isFalse);
    expect(find.text('发现新版本 v1.14.0'), findsOneWidget);
    expect(find.text('ArkNovel-1.14.0-macos-arm64.dmg'), findsOneWidget);
    expect(find.text('下载更新'), findsOneWidget);
    expect(client.downloads, 0);
    expect(tester.takeException(), isNull);
  });
}
