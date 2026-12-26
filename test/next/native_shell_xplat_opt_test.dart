import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ark_novel/models/common/wenku8_node.dart';
import 'package:ark_novel/next/app_prefs.dart';
import 'package:ark_novel/next/cache.dart';
import 'package:ark_novel/next/history.dart';
import 'package:ark_novel/next/image_cache.dart';
import 'package:ark_novel/next/pages/home_shell.dart';
import 'package:ark_novel/next/pages/login_page.dart';
import 'package:ark_novel/next/pages/login_webview_page.dart';
import 'package:ark_novel/next/pages/settings_page.dart';
import 'package:ark_novel/next/pages/storage_page.dart';
import 'package:ark_novel/next/pages/sync_page.dart';
import 'package:ark_novel/next/reading_widget.dart';
import 'package:ark_novel/next/routes.dart';
import 'package:ark_novel/next/security.dart';
import 'package:ark_novel/next/session.dart';
import 'package:ark_novel/next/sync.dart';
import 'package:ark_novel/next/theme.dart';
import 'package:ark_novel/next/volume_covers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';

class _Session extends SessionController {
  @override
  SessionState build() => const SessionLoggedOut();

  @override
  Future<void> get ready => Future.value();

  @override
  Future<void> loginWithCookie(String cookies, {String? userAgent, String? origin}) async {}
}

class _DelayedLogin extends Fake implements SessionStore {
  final load = Completer<(String, String)?>();
  final proxySaved = Completer<void>();
  (String?, String?)? saved;

  @override
  String get proxy => '';

  @override
  bool get nativeNet => true;

  @override
  Wenku8Node get node => Wenku8Node.wwwWenku8Net;

  @override
  int get keepSeconds => 86400;

  @override
  Future<void> setKeepSeconds(int value) async {}

  @override
  Future<void> setProxy(String value) => proxySaved.future;

  @override
  Future<(String, String)?> loadLogin() => load.future;

  @override
  Future<void> saveLogin(String? user, String? pass) async => saved = (user, pass);
}

// 只截获路线参数，测试不创建平台 WebView，也不请求网站。
class _WebViewObserver extends NavigatorObserver {
  MaterialPageRoute<WebSessionResult>? login;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is MaterialPageRoute<WebSessionResult>) login = route;
  }
}

class _Sync extends SyncController {
  int runs = 0;
  bool refreshed = false;

  @override
  Future<void> run({bool allowExpired = false, bool forceRefresh = false}) async {
    runs++;
    refreshed = forceRefresh;
  }
}

class _Covers extends Fake implements VolumeCoverQueue {
  @override
  String bookCover(String aid, String fallback) => fallback;
}

class _Images extends Fake implements ImageStore {
  final pathReady = Completer<String>();
  int measurements = 0;
  bool failFirst = true;

  @override
  Future<String> path(String rawUrl) => pathReady.future;

  @override
  Future<int> diskBytes() async {
    measurements++;
    if (failFirst && measurements == 1) throw const FileSystemException('模拟统计失败');
    return 2 << 20;
  }
}

class _ListedDirectory extends Fake implements Directory {
  _ListedDirectory(this.files);

  final List<File> files;

  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) => Stream.fromIterable(files);
}

Future<void> _waitForIo(WidgetTester tester, bool Function() done) async {
  final watch = Stopwatch()..start();
  while (!done() && watch.elapsed < const Duration(seconds: 5)) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }
  expect(done(), isTrue);
  await tester.pump();
}

GoRouter _shellRouter() => GoRouter(
  initialLocation: '/tab0',
  routes: [
    StatefulShellRoute.indexedStack(
      builder: (_, _, shell) => HomeShell(shell: shell),
      branches: [
        for (var i = 0; i < 5; i++)
          StatefulShellBranch(routes: [GoRoute(path: '/tab$i', builder: (_, _) => Center(child: Text('tab$i')))]),
      ],
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const widgetChannel = MethodChannel('ark/widget');
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  const secureChannel = MethodChannel('ark/secure');
  const authChannel = MethodChannel('plugins.flutter.io/local_auth');
  late Directory dir;
  late SessionStore store;
  late Box box;
  var nextLaunchId = 0;

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('ark_native_shell');
    messenger.setMockMethodCallHandler(pathChannel, (_) async => dir.path);
    store = await SessionStore.open();
    await ChapterCache.open();
    box = Hive.box('session');
  });

  setUp(() async {
    await box.clear();
  });

  tearDown(() {
    ReadingWidget.supportedOverride = null;
    for (final channel in [widgetChannel, secureChannel, authChannel]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  tearDownAll(() async {
    messenger.setMockMethodCallHandler(pathChannel, null);
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Widget wrap(Widget page, {SessionStore? login, _Images? images, _Sync? sync, GoRouter? router}) => ProviderScope(
    overrides: [
      sessionStoreProvider.overrideWithValue(login ?? store),
      sessionProvider.overrideWith(_Session.new),
      if (images != null) imageStoreProvider.overrideWithValue(images),
      if (sync != null) syncProvider.overrideWith(() => sync),
    ],
    child: router == null ? MaterialApp(home: page) : MaterialApp.router(routerConfig: router),
  );

  testWidgets('Android 复用引擎时即使未启用应用锁，恢复前台也重发防截屏，通道临时断开可恢复', variant: TargetPlatformVariant.only(TargetPlatform.android), (tester) async {
    await tester.runAsync(() => AppPrefs.write(P.secure, 1));
    final calls = <bool>[];
    messenger.setMockMethodCallHandler(secureChannel, (call) async {
      expect(call.method, 'setSecure');
      calls.add((call.arguments as Map)['secure'] as bool);
      if (calls.length == 2) throw MissingPluginException();
      return null;
    });
    await tester.pumpWidget(wrap(const AppGuard(child: SizedBox())));
    const codec = StandardMethodCodec();
    await messenger.handlePlatformMessage(secureChannel.name, codec.encodeMethodCall(const MethodCall('onWindowAttached')), (_) {});
    await tester.pump();
    expect(calls, [true, true]);
    for (var i = 0; i < 2; i++) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
    }
    expect(calls, [true, true, true, true]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Windows Hello 检查设备能力，允许 PIN，验证失败继续锁定，窗口失焦重新上锁', variant: TargetPlatformVariant.only(TargetPlatform.windows), (tester) async {
    expect(lockSupported, isTrue);
    expect(secureScreenSupported, isFalse);
    var supported = false, allow = false;
    final prompts = <MethodCall>[];
    messenger.setMockMethodCallHandler(authChannel, (call) async {
      if (call.method == 'isDeviceSupported') return supported;
      prompts.add(call);
      return allow;
    });
    expect(await authenticate('测试'), isFalse);
    expect(prompts, isEmpty);
    supported = true;
    await tester.runAsync(() => AppPrefs.write(P.lock, true));
    await tester.pumpWidget(wrap(const AppGuard(child: SizedBox())));
    await tester.pumpAndSettle();
    expect(find.text('Ark Novel 已锁定'), findsOneWidget);
    expect(prompts, hasLength(1));
    allow = true;
    await tester.tap(find.text('解锁'));
    await tester.pumpAndSettle();
    expect(find.text('Ark Novel 已锁定'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.text('Ark Novel 已锁定'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(prompts, hasLength(3));
    expect(prompts.map((c) => c.method), everyElement('authenticate'));
    expect(prompts.map((c) => (c.arguments as Map)['biometricOnly']), everyElement(isFalse));
    expect(find.text('Ark Novel 已锁定'), findsNothing);
  });

  testWidgets('Windows 登录页、设置、搜索隐藏系统网络栈，保留 HTTP 代理说明和应用锁', variant: TargetPlatformVariant.only(TargetPlatform.windows), (tester) async {
    expect(nativeNetworkSupported, isFalse);
    expect(webViewUsesSystemProxy, isTrue);
    expect(SettingsSection.network.summary, isNot(contains('网络栈')));
    await tester.pumpWidget(wrap(const LoginPage()));
    await tester.pump();
    expect(find.text('系统网络栈'), findsNothing);
    expect(find.text('HTTP 代理（可选）'), findsOneWidget);
    expect(find.textContaining('使用系统代理'), findsOneWidget);
    await tester.pumpWidget(wrap(const SettingsSectionPage(section: SettingsSection.network)));
    await tester.pump();
    expect(find.text('系统网络栈'), findsNothing);
    expect(find.text('HTTP 代理'), findsOneWidget);
    expect(find.text(webViewProxyNote), findsOneWidget);
    await tester.pumpWidget(wrap(const SettingsSectionPage(section: SettingsSection.security)));
    expect(find.textContaining('Windows Hello'), findsOneWidget);
    await tester.pumpWidget(wrap(const SettingsPage()));
    await tester.enterText(find.byType(TextField), '网络栈');
    await tester.pump();
    expect(find.text('没有匹配的设置'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'proxy');
    await tester.pump();
    expect(find.text('HTTP 代理'), findsOneWidget);
  });

  test('小组件点击在界面拒收时保留，重复通知只打开一次，相同 URI 的下一次点击可再次打开', () async {
    ReadingWidget.supportedOverride = true;
    final acknowledgements = <int>[];
    const uri = 'ark://reader/7/8';
    var id = ++nextLaunchId;
    messenger.setMockMethodCallHandler(widgetChannel, (call) async {
      if (call.method == 'getInitialUri') return {'id': id, 'uri': uri};
      expect(call.method, 'ackWidgetLaunch');
      acknowledgements.add(call.arguments as int);
      return null;
    });
    expect(await ReadingWidget.initialUri(accept: (_) => false), isNull);
    expect(acknowledgements, isEmpty);
    final opened = <Uri>[];
    Future<Uri?> receive() => ReadingWidget.initialUri(accept: (value) {
      opened.add(value);
      return true;
    });
    await Future.wait([receive(), receive()]);
    expect(opened, [Uri.parse(uri)]);
    expect(acknowledgements, contains(id));
    id = ++nextLaunchId;
    await receive();
    expect(opened, [Uri.parse(uri), Uri.parse(uri)]);
    expect(acknowledgements.last, id);
  });

  testWidgets('主界面首次没有链接，恢复前台和热启动点击仍能导航并确认', variant: TargetPlatformVariant.only(TargetPlatform.android), (tester) async {
    await tester.runAsync(() => store.setNativeNet(false));
    ReadingWidget.supportedOverride = true;
    final router = _shellRouter();
    addTearDown(router.dispose);
    Map<String, Object>? pending;
    final accepted = <int>[];
    messenger.setMockMethodCallHandler(widgetChannel, (call) async {
      if (call.method == 'getInitialUri') return pending;
      if (call.method == 'ackWidgetLaunch' && pending?['id'] == call.arguments) {
        accepted.add(call.arguments as int);
        pending = null;
      }
      return null;
    });
    await tester.pumpWidget(wrap(const SizedBox(), router: router));
    await tester.pumpAndSettle();
    expect(find.text('tab0'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    final first = ++nextLaunchId;
    pending = {'id': first, 'uri': 'ark://updates'};
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('tab2'), findsOneWidget);
    final second = ++nextLaunchId;
    pending = {'id': second, 'uri': 'ark://shelf'};
    const codec = StandardMethodCodec();
    await messenger.handlePlatformMessage(widgetChannel.name, codec.encodeMethodCall(const MethodCall('onWidgetClick', 'ark://shelf')), (_) {});
    await tester.pumpAndSettle();
    expect(find.text('tab0'), findsOneWidget);
    expect(accepted, [first, second]);
    await tester.pumpWidget(const SizedBox());
  });

  test('清空历史时旧的封面路径请求晚到，不能写回旧快照，防抖等待期间也生效', () async {
    ReadingWidget.supportedOverride = true;
    final writes = <MethodCall>[];
    messenger.setMockMethodCallHandler(widgetChannel, (call) async {
      writes.add(call);
      return null;
    });
    final palette = appPalettes.firstWhere((p) => p.art == null);
    for (final deferred in [false, true]) {
      writes.clear();
      final images = _Images();
      await ReadingHistory.record('7', '模拟书籍', 'https://example.org/cover', '8', '章节');
      final old = ReadingWidget.push(_Covers(), images, palette, ThemeMode.light);
      await ReadingHistory.clear();
      if (deferred) {
        ReadingWidget.invalidatePendingRefresh();
      } else {
        await ReadingWidget.push(_Covers(), images, palette, ThemeMode.dark);
      }
      images.pathReady.complete('/fake/cover');
      await old;
      if (deferred) {
        expect(writes, isEmpty);
      } else {
        expect(writes.map((c) => c.method), ['saveAll', 'updateWidget']);
        expect(jsonDecode((writes.first.arguments as Map)['books'] as String), isEmpty);
        expect((writes.first.arguments as Map)['mode'], 'dark');
      }
    }
  });

  for (final size in const [Size(800, 300), Size(900, 360), Size(1080, 300)]) {
    testWidgets('低窗口 ${size.width}×${size.height} 的侧栏可滚动，设置固定在底部且能打开', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final router = _shellRouter();
      addTearDown(router.dispose);
      await tester.pumpWidget(wrap(const SizedBox(), router: router));
      await tester.pumpAndSettle();
      final settings = find.byKey(const ValueKey('sidebar-settings'));
      final rect = tester.getRect(settings);
      expect(rect.bottom, lessThanOrEqualTo(size.height));
      expect(settings.hitTestable(), findsOneWidget);
      final list = find.descendant(of: find.byKey(const ValueKey('desktop-sidebar')), matching: find.byType(ListView));
      await tester.drag(list, const Offset(0, -260));
      await tester.pumpAndSettle();
      expect(find.text(size.width < 960 ? '我的' : '离线缓存').hitTestable(), findsOneWidget);
      expect(tester.getRect(settings), rect);
      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(find.text('tab4'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('账号和密码加载晚于手动编辑时保留编辑结果和用户的记住选项', (tester) async {
    final login = _DelayedLogin();
    await tester.pumpWidget(wrap(const LoginPage(), login: login));
    final username = find.widgetWithText(TextField, '用户名');
    final password = find.widgetWithText(TextField, '密码');
    await tester.enterText(username, 'edited-user');
    await tester.enterText(password, 'edited-input');
    final remember = find.byType(CheckboxListTile);
    await tester.ensureVisible(remember);
    await tester.pumpAndSettle();
    await tester.tap(remember);
    await tester.pumpAndSettle();
    await tester.tap(remember);
    await tester.pump();
    login.load.complete(('stored-user', 'stored-input'));
    await tester.pump();
    expect(tester.widget<TextField>(username).controller!.text, 'edited-user');
    expect(tester.widget<TextField>(password).controller!.text, 'edited-input');
    expect(tester.widget<CheckboxListTile>(remember).value, isFalse);
  });

  testWidgets('加载期间换了用户名，不把另一个账号的密码填进空白框', (tester) async {
    final login = _DelayedLogin();
    await tester.pumpWidget(wrap(const LoginPage(), login: login));
    await tester.enterText(find.widgetWithText(TextField, '用户名'), 'edited-user');
    login.load.complete(('stored-user', 'stored-input'));
    await tester.pump();
    expect(tester.widget<TextField>(find.widgetWithText(TextField, '密码')).controller!.text, isEmpty);
    expect(tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value, isFalse);
  });

  testWidgets('未编辑时正常回填，代理设置等待期间变动的表单不会混入网页或记住的登录信息', (tester) async {
    final login = _DelayedLogin();
    final observer = _WebViewObserver();
    final router = GoRouter(
      observers: [observer],
      initialLocation: Routes.login,
      routes: [
        GoRoute(path: Routes.login, builder: (_, _) => const LoginPage()),
        GoRoute(path: Routes.bookshelf, builder: (_, _) => const SizedBox()),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(wrap(const SizedBox(), login: login, router: router));
    login.load.complete(('stored-user', 'stored-input'));
    await tester.pumpAndSettle();
    final remember = tester.widget<CheckboxListTile>(find.byType(CheckboxListTile));
    expect(remember.value, isTrue);
    final username = tester.widget<TextField>(find.widgetWithText(TextField, '用户名')).controller!;
    final password = tester.widget<TextField>(find.widgetWithText(TextField, '密码')).controller!;
    expect((username.text, password.text), ('stored-user', 'stored-input'));
    final submit = tester.widget<FilledButton>(find.widgetWithText(FilledButton, '登录'));
    submit.onPressed!();
    username.text = 'later-user';
    password.text = 'later-input';
    remember.onChanged!(false);
    login.proxySaved.complete();
    await tester.idle();
    final route = observer.login!;
    final webView = route.builder(observer.navigator!.context) as LoginWebViewPage;
    expect((webView.username, webView.password, webView.keepSeconds), ('stored-user', 'stored-input', 86400));
    observer.navigator!.pop(const WebSessionResult('mock', null));
    await tester.idle();
    expect(login.saved, ('stored-user', 'stored-input'));
    await tester.pumpWidget(const SizedBox());
  });

  Future<_Sync> mountSync(WidgetTester tester, Future<String> Function() read) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final previous = Sync.testCredentialStore;
    String? stored;
    Sync.testCredentialStore = (read: () async => stored, write: (value) async => stored = value);
    addTearDown(() => Sync.testCredentialStore = previous);
    await tester.runAsync(() async {
      await Sync.save(url: 'https://dav.example', user: 'user', pass: 'original', folder: 'A');
      await box.putAll({'sync:last': 123, 'sync:avatarUp': 456});
    });
    final sync = _Sync();
    await tester.pumpWidget(wrap(SyncPage(readPassword: read), sync: sync));
    await tester.pump();
    return sync;
  }

  Future<void> runSync(WidgetTester tester, _Sync sync) async {
    final runs = sync.runs;
    final button = find.widgetWithText(FilledButton, '立即同步');
    await tester.pumpAndSettle();
    await tester.runAsync(tester.widget<FilledButton>(button).onPressed! as Future<void> Function());
    await tester.pumpAndSettle();
    expect(sync.runs, runs + 1);
    expect(sync.refreshed, isTrue);
  }

  // dispose 的保存从 FakeAsync 发起。让两个 zone 都能继续执行，等排在保存后的读取和 Hive 刷盘完成。
  Future<void> checkDisposedSave(WidgetTester tester) async {
    String? saved;
    await tester.runAsync(() async {
      unawaited(Sync.password().then((value) async {
        await box.flush();
        saved = value;
      }));
    });
    await _waitForIo(tester, () => saved != null);
    expect(saved, 'original');
  }

  testWidgets('WebDAV 读取失败后改目录、输入再清空并同步，不改旧密码，目录同步标记重置', (tester) async {
    final sync = await mountSync(tester, () async => throw StateError('模拟读取失败'));
    expect(find.textContaining('未能读取应用密码'), findsOneWidget);
    final password = find.widgetWithText(TextField, '应用密码');
    await tester.enterText(password, 'discarded');
    await tester.enterText(password, '');
    await tester.enterText(find.widgetWithText(TextField, '同步文件夹'), ' changed ');
    await runSync(tester, sync);
    expect(Sync.folder, 'changed');
    expect(await tester.runAsync(Sync.password), 'original');
    expect(box.get('sync:last'), isNull);
    expect(box.get('sync:avatarUp'), isNull);
  });

  testWidgets('WebDAV 空值兜底时测试连接也不得把未编辑的密码送往新来源', (tester) async {
    await mountSync(tester, () async => '');
    // 非网址在创建请求时就会被拒绝，不对外发请求。
    await tester.enterText(find.widgetWithText(TextField, 'WebDAV 地址'), 'invalid');
    final test = find.widgetWithText(OutlinedButton, '测试连接');
    await tester.pumpAndSettle();
    await tester.runAsync(tester.widget<OutlinedButton>(test).onPressed! as Future<void> Function());
    await tester.pumpAndSettle();
    expect(Sync.url, 'https://dav.example');
    expect(Sync.lastSync, 123);
    await tester.pumpWidget(const SizedBox());
    await checkDisposedSave(tester);
    expect(Sync.url, 'https://dav.example');
  });

  testWidgets('WebDAV 加载期间输入不被回填覆盖，成功保存后只有显式清空能删掉密码', (tester) async {
    final load = Completer<String>();
    final sync = await mountSync(tester, () => load.future);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, '立即同步')).onPressed, isNull);
    final password = find.widgetWithText(TextField, '应用密码');
    await tester.enterText(password, 'edited');
    load.complete('original');
    await tester.pump();
    expect(tester.widget<TextField>(password).controller!.text, 'edited');
    await runSync(tester, sync);
    expect(await tester.runAsync(Sync.password), 'edited');
    await tester.enterText(password, '');
    await runSync(tester, sync);
    expect(await tester.runAsync(Sync.password), isEmpty);
  });

  testWidgets('WebDAV 加载结束前清空后退出，只保存其他已改字段', (tester) async {
    final load = Completer<String>();
    await mountSync(tester, () => load.future);
    final password = find.widgetWithText(TextField, '应用密码');
    await tester.enterText(password, 'discarded');
    await tester.enterText(password, '');
    await tester.enterText(find.widgetWithText(TextField, '账号'), 'changed');
    await tester.pumpWidget(const SizedBox());
    load.complete('original');
    await _waitForIo(tester, () => box.get('sync:last') == null);
    await checkDisposedSave(tester);
    expect(Sync.user, 'changed');
    expect(tester.takeException(), isNull);
  });

  testWidgets('WebDAV 只改账号时不把之前读取的密码写回，保留存储中的新值', (tester) async {
    final sync = await mountSync(tester, () async => 'earlier');
    await tester.enterText(find.widgetWithText(TextField, '账号'), 'changed');
    await runSync(tester, sync);
    expect(Sync.user, 'changed');
    expect(await tester.runAsync(Sync.password), 'original');
  });

  testWidgets('存储页统计失败显示重试，再次测量恢复结果', (tester) async {
    final images = _Images();
    await tester.pumpWidget(wrap(const StoragePage(), images: images));
    await _waitForIo(tester, () => find.text('重试').evaluate().isNotEmpty);
    expect(find.text('存储空间计算失败'), findsOneWidget);
    expect(find.text('正在计算…'), findsNothing);
    await tester.tap(find.text('重试'));
    await _waitForIo(tester, () => find.text('图片').evaluate().isNotEmpty);
    expect(images.measurements, 2);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('目录列出后一个文件已被删掉，仍统计后续文件的真实大小', (tester) async {
    final images = _Images()..failFirst = false;
    final hiveDir = File(box.path!).parent.path;
    final removed = File('${dir.path}/removed.hive');
    final kept = File('${dir.path}/chapters.hive')..writeAsBytesSync(Uint8List(3072));
    final listed = _ListedDirectory([removed, kept]);
    final parentZone = Zone.current;
    await IOOverrides.runZoned(
      () => tester.pumpWidget(wrap(const StoragePage(), images: images)),
      createDirectory: (path) => path == hiveDir ? listed : parentZone.run(() => Directory(path)),
    );
    await _waitForIo(tester, () => images.measurements == 1);
    expect(find.text('3 KB'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('设置里的图片统计失败可单独重试，不触发清除', (tester) async {
    final images = _Images();
    await tester.pumpWidget(wrap(const SettingsSectionPage(section: SettingsSection.data), images: images));
    await tester.pumpAndSettle();
    expect(find.text('图片缓存大小计算失败'), findsOneWidget);
    expect(find.text('正在计算…'), findsNothing);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.textContaining('2.0 MB'), findsOneWidget);
    expect(images.measurements, 2);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('存储页扫描结束前离开页面，已捕获的图片存储仍可完成测量', (tester) async {
    final images = _Images()..failFirst = false;
    await tester.pumpWidget(wrap(const StoragePage(), images: images));
    await tester.pumpWidget(const SizedBox());
    await _waitForIo(tester, () => images.measurements == 1);
    expect(tester.takeException(), isNull);
  });
}
