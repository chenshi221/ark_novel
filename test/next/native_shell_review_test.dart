import 'dart:async';
import 'dart:io';

import 'package:ark_novel/models/common/wenku8_node.dart';
import 'package:ark_novel/next/app_prefs.dart';
import 'package:ark_novel/next/cache.dart';
import 'package:ark_novel/next/image_cache.dart';
import 'package:ark_novel/next/pages/home_shell.dart';
import 'package:ark_novel/next/pages/login_page.dart';
import 'package:ark_novel/next/pages/login_webview_page.dart';
import 'package:ark_novel/next/pages/storage_page.dart';
import 'package:ark_novel/next/reading_widget.dart';
import 'package:ark_novel/next/routes.dart';
import 'package:ark_novel/next/security.dart';
import 'package:ark_novel/next/session.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;

class _Session extends SessionController {
  _Session(this.ready);

  @override
  final Future<void> ready;

  @override
  SessionState build() => const SessionLoggedOut();
}

class _LoginStore extends Fake implements SessionStore {
  final persisted = Completer<void>();
  final changes = <Wenku8Node>[];
  var proxyWrites = 0;

  @override
  Wenku8Node get node => Wenku8Node.wwwWenku8Net;

  @override
  Future<void> setNode(Wenku8Node node) {
    changes.add(node);
    return persisted.future;
  }

  @override
  String get proxy => '';

  @override
  bool get nativeNet => false;

  @override
  int get keepSeconds => 86400;

  @override
  Future<void> setKeepSeconds(int value) async {}

  @override
  Future<void> setProxy(String value) async => proxyWrites++;

  @override
  Future<(String, String)?> loadLogin() async => ('test-user', 'test-input');
}

class _LoginObserver extends NavigatorObserver {
  MaterialPageRoute<WebSessionResult>? page;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is MaterialPageRoute<WebSessionResult>) page = route;
  }
}

// 模拟阅读器的独占原生通道，记录旧页面是否在下一页初始化前真正销毁。
class _Reader extends StatefulWidget {
  const _Reader(this.id, this.events);

  final String id;
  final List<String> events;

  @override
  State<_Reader> createState() => _ReaderState();
}

class _ReaderState extends State<_Reader> {
  @override
  void initState() {
    super.initState();
    widget.events.add('open ${widget.id}');
  }

  @override
  void dispose() {
    widget.events.add('dispose ${widget.id}');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(body: Text('阅读 ${widget.id}'));
}

class _Images extends Fake implements ImageStore {
  @override
  Future<int> diskBytes() async => 9 * 1024;
}

class _Directory extends Fake implements Directory {
  _Directory(this.entries);

  final Stream<FileSystemEntity> Function() entries;

  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) => entries();
}

PathNotFoundException _gone(String path) => PathNotFoundException(path, const OSError('removed', 2));

class _File extends Fake implements File {
  _File(this.path, this.bytes);

  @override
  final String path;
  final Object bytes;

  @override
  Future<int> length() async => bytes is int ? bytes as int : throw bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const widgetChannel = MethodChannel('ark/widget');
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  late Directory dir;
  late SessionStore store;
  var nextId = 0;

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('ark_native_review');
    messenger.setMockMethodCallHandler(pathChannel, (_) async => dir.path);
    store = await SessionStore.open();
    await ChapterCache.open();
  });

  setUp(() async {
    await Hive.box('session').clear();
    await store.setNativeNet(false);
  });

  tearDown(() {
    ReadingWidget.supportedOverride = null;
    messenger.setMockMethodCallHandler(widgetChannel, null);
  });

  tearDownAll(() async {
    messenger.setMockMethodCallHandler(pathChannel, null);
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<GoRouter> mountShell(WidgetTester tester, {Future<void>? ready, List<String>? events}) async {
    final router = GoRouter(
      initialLocation: '/tab0',
      routes: [
        GoRoute(path: '/reader/:aid/:cid', builder: (_, state) => _Reader(state.pathParameters['aid']!, events!)),
        GoRoute(path: '/details', builder: (_, _) => const Scaffold(body: Text('详情'))),
        StatefulShellRoute.indexedStack(
          builder: (_, _, shell) => HomeShell(shell: shell),
          branches: [
            for (var i = 0; i < 5; i++)
              StatefulShellBranch(routes: [GoRoute(path: '/tab$i', builder: (_, _) => Center(child: Text('tab$i')))]),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [sessionStoreProvider.overrideWithValue(store), sessionProvider.overrideWith(() => _Session(ready ?? Future.value()))],
      child: MaterialApp.router(routerConfig: router),
    ));
    await tester.pumpAndSettle();
    return router;
  }

  Future<void> notifyClick(String uri) => messenger.handlePlatformMessage(
    widgetChannel.name,
    const StandardMethodCodec().encodeMethodCall(MethodCall('onWidgetClick', uri)),
    (_) {},
  );

  testWidgets('Windows Hello 忙碌时冷启动和恢复前台都保持锁定，只有重试验证成功才放行', variant: TargetPlatformVariant.only(TargetPlatform.windows), (tester) async {
    await tester.runAsync(() => AppPrefs.write(P.lock, true));
    var available = false, approved = false;
    var prompts = 0;
    await tester.pumpWidget(ProviderScope(
      child: MaterialApp(
        home: AppGuard(
          canAuth: () async => available,
          onAuthenticate: (_) async {
            prompts++;
            return approved;
          },
          child: const SizedBox(),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final lock = find.text('Ark Novel 已锁定');
    expect(lock, findsOneWidget);
    expect(prompts, 0);
    available = true;
    await tester.tap(find.text('解锁'));
    await tester.pumpAndSettle();
    expect(lock, findsOneWidget);
    approved = true;
    await tester.tap(find.text('解锁'));
    await tester.pumpAndSettle();
    expect(lock, findsNothing);
    available = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(lock, findsOneWidget);
    expect(prompts, 2);
    available = true;
    await tester.tap(find.text('解锁'));
    await tester.pumpAndSettle();
    expect(prompts, 3);
    expect(lock, findsNothing);
  });

  test('异步接收时重复唤醒不会重入，确认失败后只补确认，不重复打开', () async {
    ReadingWidget.supportedOverride = true;
    final id = ++nextId;
    final accepting = Completer<bool>();
    final acknowledgements = <int>[];
    var opened = 0;
    messenger.setMockMethodCallHandler(widgetChannel, (call) async {
      if (call.method == 'getInitialUri') return {'id': id, 'uri': 'ark://reader/1/2'};
      acknowledgements.add(call.arguments as int);
      if (acknowledgements.length == 1) throw MissingPluginException();
      return null;
    });
    Future<Uri?> receive() => ReadingWidget.receiveLaunch((uri) {
      opened++;
      return accepting.future;
    });
    final first = receive();
    final next = receive();
    await Future<void>.delayed(Duration.zero);
    expect(opened, 1);
    expect(acknowledgements, isEmpty);
    accepting.complete(true);
    expect(await first, Uri.parse('ark://reader/1/2'));
    expect(await next, isNull);
    expect(opened, 1);
    expect(acknowledgements, [id, id]);
  });

  testWidgets('会话初始化时连点两本书，按编号依次确认，旧阅读器先销毁，返回时直接回到书架', (tester) async {
    ReadingWidget.supportedOverride = true;
    final ready = Completer<void>();
    final events = <String>[];
    final queue = [(++nextId, 'ark://reader/1/11'), (++nextId, 'ark://reader/2/22')];
    final ids = queue.map((item) => item.$1).toList();
    final accepted = <int>[];
    messenger.setMockMethodCallHandler(widgetChannel, (call) async {
      if (call.method == 'getInitialUri' && queue.isNotEmpty) return {'id': queue.first.$1, 'uri': queue.first.$2};
      if (call.method == 'ackWidgetLaunch' && queue.isNotEmpty && queue.first.$1 == call.arguments) {
        accepted.add(queue.removeAt(0).$1);
        if (queue.isNotEmpty) await notifyClick(queue.first.$2);
      }
      return null;
    });
    final router = await mountShell(tester, ready: ready.future, events: events);
    await notifyClick(queue.first.$2);
    await tester.pump();
    expect(accepted, isEmpty);
    expect(events, isEmpty);
    ready.complete();
    await tester.pumpAndSettle();
    expect(accepted, ids);
    expect(events, ['open 1', 'dispose 1', 'open 2']);
    expect(find.text('阅读 2'), findsOneWidget);
    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('tab0'), findsOneWidget);
    expect(router.canPop(), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('阅读器由详情页打开时，点击小组件换书仍保留详情页，等待换书期间不提前确认', (tester) async {
    ReadingWidget.supportedOverride = true;
    final id = ++nextId;
    final events = <String>[];
    var clicked = false;
    final accepted = <int>[];
    const uri = 'ark://reader/4/44';
    messenger.setMockMethodCallHandler(widgetChannel, (call) async {
      if (call.method == 'getInitialUri' && clicked) return {'id': id, 'uri': uri};
      if (call.method == 'ackWidgetLaunch') accepted.add(call.arguments as int);
      return null;
    });
    final router = await mountShell(tester, events: events);
    unawaited(router.push<void>('/details'));
    await tester.pumpAndSettle();
    unawaited(router.push<void>(Routes.reader('3', '33')));
    await tester.pumpAndSettle();
    clicked = true;
    await notifyClick(uri);
    await tester.pump();
    expect(accepted, isEmpty);
    await tester.pumpAndSettle();
    expect(events, ['open 3', 'dispose 3', 'open 4']);
    expect(accepted, [id]);
    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('详情'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  for (final width in [800.0, 1080.0]) {
    testWidgets('侧栏宽度计入左侧安全区，$width 宽窗口弹出键盘后可整栏滚动，收起后恢复固定设置', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 300);
      tester.view.padding = const FakeViewPadding(top: 24, left: 44);
      tester.view.viewPadding = const FakeViewPadding(top: 24, left: 44);
      addTearDown(tester.view.reset);
      await mountShell(tester);
      final rail = find.byKey(const ValueKey('desktop-sidebar'));
      final settings = find.byKey(const ValueKey('sidebar-settings'));
      final scroll = find.descendant(of: rail, matching: find.byType(SingleChildScrollView));
      expect(tester.getSize(rail).width, (width < 960 ? 78 : 200) + 44);
      expect(scroll, findsNothing);
      expect(settings.hitTestable(), findsOneWidget);
      final original = tester.getRect(settings);
      expect(original.left, greaterThanOrEqualTo(44));
      expect(original.right, lessThanOrEqualTo(tester.getRect(rail).right));
      tester.view.viewInsets = const FakeViewPadding(bottom: 200);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getSize(scroll).height, 76);
      await tester.ensureVisible(settings);
      await tester.pumpAndSettle();
      expect(settings.hitTestable(), findsOneWidget);
      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(find.text('tab4'), findsOneWidget);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(scroll, findsNothing);
      expect(tester.getRect(settings), original);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  Future<(_LoginStore, _LoginObserver)> switchNode(WidgetTester tester) async {
    final login = _LoginStore();
    final observer = _LoginObserver();
    await tester.pumpWidget(ProviderScope(
      overrides: [sessionStoreProvider.overrideWithValue(login), sessionProvider.overrideWith(() => _Session(Future.value()))],
      child: MaterialApp(navigatorObservers: [observer], home: const LoginPage()),
    ));
    await tester.pumpAndSettle();
    final nodes = find.byType(SegmentedButton<Wenku8Node>);
    tester.widget<SegmentedButton<Wenku8Node>>(nodes).onSelectionChanged!({Wenku8Node.wwwWenku8Cc});
    await tester.pump();
    final selector = tester.widget<SegmentedButton<Wenku8Node>>(nodes);
    expect(selector.selected, {Wenku8Node.wwwWenku8Cc});
    expect(selector.onSelectionChanged, isNull);
    expect(login.changes, [Wenku8Node.wwwWenku8Cc]);
    return (login, observer);
  }

  testWidgets('登录页切换线路后立即点登录，待写入后才把新线路交给 WebView', (tester) async {
    final (login, observer) = await switchNode(tester);
    tester.widget<FilledButton>(find.widgetWithText(FilledButton, '登录')).onPressed!();
    await tester.idle();
    expect(login.proxyWrites, 0);
    expect(observer.page, isNull);
    login.persisted.complete();
    await tester.idle();
    // 只检查路由参数，避免创建平台 WebView 或发出网络请求。
    final webView = observer.page!.builder(observer.navigator!.context) as LoginWebViewPage;
    expect(webView.url, '${Wenku8Node.wwwWenku8Cc.node}/login.php');
    expect(login.proxyWrites, 1);
    observer.navigator!.pop();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('切换线路写入失败时，键盘提交不会回退到旧线路登录，可重新选择', (tester) async {
    final (login, observer) = await switchNode(tester);
    tester.widget<TextField>(find.widgetWithText(TextField, '密码')).onSubmitted!('');
    await tester.idle();
    login.persisted.completeError(StateError('线路写入失败'));
    await tester.pumpAndSettle();
    expect(observer.page, isNull);
    expect(login.proxyWrites, 0);
    expect(find.text('线路写入失败'), findsOneWidget);
    final selector = tester.widget<SegmentedButton<Wenku8Node>>(find.byType(SegmentedButton<Wenku8Node>));
    expect(selector.selected, {Wenku8Node.wwwWenku8Net});
    expect(selector.onSelectionChanged, isNotNull);
    expect(tester.takeException(), isNull);
  });

  Future<void> scan(WidgetTester tester, Directory hive, {Directory? font, Future<void> Function()? retry}) async {
    final hiveDir = File(Hive.box('session').path!).parent.path;
    final parent = Zone.current;
    await IOOverrides.runZoned(
      () async {
        await tester.pumpWidget(ProviderScope(
          overrides: [imageStoreProvider.overrideWithValue(_Images())],
          child: const MaterialApp(home: StoragePage()),
        ));
        await tester.pumpAndSettle();
        await retry?.call();
      },
      createDirectory: (path) {
        if (path == hiveDir) return hive;
        if (path == p.join(dir.path, 'font') && font != null) return font;
        if (p.dirname(path) == dir.path) return _Directory(() => throw _gone(path));
        return parent.run(() => Directory(path));
      },
    );
  }

  testWidgets('目录枚举和文件长度读取期间条目消失，Hive 和自定义资源都继续统计剩余文件', (tester) async {
    _Directory listing(String filename) => _Directory(
      () => Stream.fromIterable([_File('removed', 0), _File(filename, _gone(filename)), _File(filename, 4096)]).map((file) {
        if (file.path == 'removed') throw _gone(file.path);
        return file;
      }),
    );
    await scan(tester, listing('chapters.hive'), font: listing('font.ttf'));
    expect(find.text('4 KB'), findsNWidgets(2));
    expect(find.text('9 KB'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('Hive 目录在开始枚举前被移除，仍统计图片', (tester) async {
    await scan(tester, _Directory(() => throw _gone('hive')));
    expect(find.text('9 KB'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
  });

  for (final list in [true, false]) {
    testWidgets('存储页${list ? "目录" : "文件"}权限错误展示重试，重试成功后恢复统计结果', (tester) async {
      var attempts = 0;
      final hive = _Directory(() {
        if (++attempts == 1) {
          const error = FileSystemException('无法访问');
          if (list) return Stream.error(error);
          return Stream.value(_File('chapters.hive', error));
        }
        return Stream.value(_File('chapters.hive', 8192));
      });
      await scan(tester, hive, retry: () async {
        // 等待 await for 在文件读取失败后完成流订阅取消。
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
        expect(find.text('存储空间计算失败'), findsOneWidget);
        await tester.tap(find.text('重试'));
        await tester.pumpAndSettle();
      });
      expect(attempts, 2);
      expect(find.text('8 KB'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
    });
  }
}
