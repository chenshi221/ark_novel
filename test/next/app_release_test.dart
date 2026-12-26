import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ark_novel/next/app_release.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

const _base = 'https://github.com/chenshi221/ark_novel/releases';
const _version = '1.13.0';
const _asset = '$_base/download/ark_novel-v$_version';
const _cdn = 'https://release-assets.githubusercontent.com';
final _bytes = utf8.encode('sample release');
final _hash = sha256.convert(_bytes).toString();

class _GitHub implements HttpClientAdapter {
  _GitHub(this.respond);

  final ResponseBody Function(String url) respond;
  final requests = <String>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    expect(options.method, 'GET');
    expect(options.followRedirects, isFalse);
    expect(options.headers.keys.map((h) => h.toLowerCase()), isNot(contains('cookie')));
    final url = options.uri.toString();
    requests.add(url);
    return respond(url);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _redirect(String url) => ResponseBody.fromString('', 302, headers: {'location': [url]});

class _TestFile extends Fake implements File {
  _TestFile(this.file, this.writer);

  final File file;
  final StreamConsumer<List<int>> writer;
  @override
  String get path => file.path;
  @override
  Directory get parent => file.parent;
  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) => file.create(recursive: recursive, exclusive: exclusive);
  @override
  Future<bool> exists() => file.exists();
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) => file.delete(recursive: recursive);
  @override
  IOSink openWrite({FileMode mode = FileMode.write, Encoding encoding = utf8}) => IOSink(writer);
}

class _Writer implements StreamConsumer<List<int>> {
  _Writer({required this.fail});
  final bool fail;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    if (!fail) return stream.drain();
    await stream.first;
    throw const FileSystemException('disk full');
  }

  @override
  Future<void> close() async {
    if (fail) throw const FileSystemException('File closed');
  }
}

void main() {
  AppReleaseClient client(_GitHub adapter) {
    final result = AppReleaseClient(adapter: adapter);
    addTearDown(result.close);
    return result;
  }

  Directory temp() {
    final dir = Directory.systemTemp.createTempSync('ark-update-');
    addTearDown(() => dir.deleteSync(recursive: true));
    return dir;
  }

  final release = AppRelease(_version, AppPackage.android, _hash);

  Future<File> download(AppReleaseClient source, Directory cache, {CancelToken? token, void Function(int, int?)? progress}) =>
      source.download(release, cache, token ?? CancelToken(), onProgress: progress ?? (_, _) {}, onVerify: () {});

  test('正式版本按数字比较，不降级，不把预发布或路径片段当作正式版本', () {
    expect(release.isNewerThan('1.9.99'), isTrue);
    expect(release.isNewerThan('1.13.0'), isFalse);
    expect(release.isNewerThan('1.13.1'), isFalse);
    expect(release.isNewerThan('2.0.0'), isFalse);
    expect(AppRelease('1.13.10', AppPackage.macos, _hash).isNewerThan('1.13.9'), isTrue);
    for (final version in ['1.13', 'v1.13.0', '1.13.0-rc.1', '1.13.0+57', '../1.13.0', '01.02.03']) {
      expect(() => AppRelease(version, AppPackage.android, _hash), throwsA(isA<ReleaseError>()));
    }
  });

  for (final platform in AppPackage.values) {
    test('从固定仓库解析 ${platform.name} 正式包，锁定具体版本并验证内容', () async {
      final name = 'ArkNovel-$_version-${platform.suffix}';
      final adapter = _GitHub((url) {
        if (url == '$_base/latest/download/SHA256SUMS') return _redirect('$_asset/SHA256SUMS');
        if (url == '$_asset/SHA256SUMS') return _redirect('$_cdn/sums');
        if (url == '$_cdn/sums') return ResponseBody.fromString('$_hash  $name\n', 200);
        if (url == '$_asset/$name') return _redirect('$_cdn/package');
        expect(url, '$_cdn/package');
        return ResponseBody.fromBytes(_bytes, 200, headers: {'content-length': ['${_bytes.length}']});
      });
      final source = client(adapter);
      final token = CancelToken();
      final info = await source.latest(platform, token);
      expect(info.details.toString(), '$_base/tag/ark_novel-v$_version');
      expect(info.fileName, name);
      expect(adapter.requests, hasLength(3), reason: '检查更新不预下载');
      var verified = false;
      final file = await source.download(info, temp(), token, onProgress: (n, total) {
        expect(n, _bytes.length);
        expect(total, _bytes.length);
      }, onVerify: () => verified = true);
      expect(verified, isTrue);
      expect(await file.readAsBytes(), _bytes);
      expect(file.parent.listSync(), hasLength(1));
      await file.writeAsString('changed');
      expect(await info.matches(file), isFalse);
    });
  }

  test('成功下载后只清理本平台旧包，保留无关文件与解压目录', () async {
    final dir = temp();
    final old = AppRelease('1.12.0', AppPackage.android, _hash).fileIn(dir);
    final mac = AppRelease('1.12.0', AppPackage.macos, _hash).fileIn(dir);
    final newer = AppRelease('1.14.0', AppPackage.android, _hash).fileIn(dir);
    final other = File('${old.parent.path}/ArkNovel-android-arm64.apk');
    final folder = Directory('${old.parent.path}/ArkNovel-1.9.1-android-arm64.apk');
    await folder.create(recursive: true);
    for (final file in [old, mac, newer, other]) {
      await file.create();
    }
    final source = client(_GitHub((_) => ResponseBody.fromBytes(_bytes, 200)));
    final file = await source.download(release, dir, CancelToken(), onProgress: (_, _) {}, onVerify: () {});
    expect(await file.readAsBytes(), _bytes);
    expect(old.existsSync(), isFalse);
    expect([mac, newer, other, folder].every((entry) => entry.existsSync()), isTrue);
  });

  test('外部仓库、HTTP、非 GitHub 重定向在发出下一次请求前拦截', () async {
    for (final bad in [
      'https://github.com/other/project/releases/download/ark_novel-v1.13.0/SHA256SUMS',
      'http://github.com/chenshi221/ark_novel/releases/download/ark_novel-v1.13.0/SHA256SUMS',
      '$_base/download/ark_novel-v1.13.0-alpha/SHA256SUMS',
    ]) {
      final adapter = _GitHub((_) => _redirect(bad));
      await expectLater(client(adapter).latest(AppPackage.android, CancelToken()), throwsA(isA<ReleaseError>()));
      expect(adapter.requests, hasLength(1));
    }
    for (final bad in ['http://release-assets.githubusercontent.com/file', 'https://example.org/file', '$_cdn:8443/file']) {
      final adapter = _GitHub((url) => _redirect(url.contains('/latest/') ? '$_asset/SHA256SUMS' : bad));
      await expectLater(client(adapter).latest(AppPackage.android, CancelToken()), throwsA(isA<ReleaseError>()));
      expect(adapter.requests, hasLength(2));
    }
  });

  test('缺少本平台文件、摘要无效、同名冲突或清单过大均失败', () async {
    final name = release.fileName;
    for (final manifest in ['$_hash  other.apk', 'broken  $name', '$_hash  $name\n$_hash  $name', 'x' * 16385]) {
      final adapter = _GitHub((url) => url.contains('/latest/') ? _redirect('$_asset/SHA256SUMS') : ResponseBody.fromString(manifest, 200));
      await expectLater(client(adapter).latest(AppPackage.android, CancelToken()), throwsA(isA<ReleaseError>()));
    }
  });

  for (final failure in ['声明超限', '流超出声明长度', '流超出总上限', '清单超限', '拒收状态码', '写盘失败']) {
    test('$failure 立即取消底层响应流，保留首个错误和用户令牌', () async {
      final token = CancelToken();
      final dir = temp();
      var cancelled = false;
      final body = StreamController<Uint8List>(onCancel: () => cancelled = true);
      addTearDown(body.close);
      final manifest = failure == '清单超限';
      final adapter = _GitHub((url) {
        if (url.contains('/latest/')) return _redirect('$_asset/SHA256SUMS');
        final headers = <String, List<String>>{
          if (failure == '声明超限') 'content-length': ['536870913'],
          if (failure == '流超出声明长度') 'content-length': ['1'],
        };
        return ResponseBody(body.stream, failure == '拒收状态码' ? 403 : 200, headers: headers);
      });
      final source = client(adapter);
      if (failure == '流超出总上限') {
        // 反复发送同一块内存，丢弃写入，避免创建 512 MiB 测试文件。
        final block = Uint8List(1024 * 1024);
        for (var i = 0; i < 513; i++) {
          body.add(block);
        }
      } else {
        body.add(manifest ? Uint8List(16385) : _bytes);
      }
      final parent = Zone.current;
      final task = IOOverrides.runZoned(
        () => manifest ? source.latest(AppPackage.android, token) : download(source, dir, token: token),
        createFile: (path) {
          final file = parent.run(() => File(path));
          if (path.endsWith('.part') && (failure == '写盘失败' || failure == '流超出总上限')) {
            return _TestFile(file, _Writer(fail: failure == '写盘失败'));
          }
          return file;
        },
      );
      final error = switch (failure) {
        '写盘失败' => isA<FileSystemException>().having((e) => e.message, '首个错误', 'disk full'),
        '清单超限' => isA<ReleaseError>().having((e) => e.message, '错误', contains('校验文件过大')),
        '拒收状态码' => isA<ReleaseError>().having((e) => e.message, '错误', contains('限制访问')),
        _ => isA<ReleaseError>().having((e) => e.message, '错误', contains('大小异常')),
      };
      await expectLater(task.timeout(const Duration(seconds: 3)), throwsA(error));
      expect(cancelled, isTrue);
      expect(token.isCancelled, isFalse);
      expect(dir.listSync(recursive: true).whereType<File>(), isEmpty);
    });
  }

  test('收到第一块后断网，关闭文件不会把网络异常改成存储异常', () async {
    const failure = SocketException('disconnected');
    final body = StreamController<Uint8List>()
      ..add(_bytes)
      ..addError(failure);
    addTearDown(body.close);
    final source = client(_GitHub((_) => ResponseBody(body.stream, 200)));
    await expectLater(download(source, temp()), throwsA(same(failure)));
  });

  test('两个任务交错下载同一版本，后者取消不影响前者的临时文件和校验', () async {
    final dir = temp();
    final token = CancelToken();
    final first = StreamController<Uint8List>();
    final second = StreamController<Uint8List>();
    addTearDown(first.close);
    addTearDown(second.close);
    final started = Completer<void>();
    final a = download(client(_GitHub((_) => ResponseBody(first.stream, 200))), dir, progress: (_, _) {
      if (!started.isCompleted) started.complete();
    });
    first.add(_bytes.sublist(0, 2));
    await started.future;
    second.add(_bytes);
    final b = download(client(_GitHub((_) => ResponseBody(second.stream, 200))), dir, token: token, progress: (_, _) => token.cancel());
    await expectLater(b, throwsA(isA<DioException>().having((e) => e.type, '类型', DioExceptionType.cancel)));
    first.add(_bytes.sublist(2));
    await first.close();
    final file = await a;
    expect(file.readAsBytesSync(), _bytes);
    expect(file.parent.listSync().map((e) => e.path), [file.path]);
  });

  test('更新目录为符号链接时拒绝下载和清理，保留链接目标中的旧包', () async {
    final dir = temp();
    final external = temp();
    final old = File('${external.path}/ArkNovel-1.12.0-android-arm64.apk')..writeAsStringSync('keep');
    await Link(release.fileIn(dir).parent.path).create(external.path);
    final adapter = _GitHub((_) => ResponseBody.fromBytes(_bytes, 200));
    await expectLater(download(client(adapter), dir), throwsA(isA<ReleaseError>()));
    expect(adapter.requests, isEmpty);
    expect(old.readAsStringSync(), 'keep');
    expect(external.listSync(), hasLength(1));
  }, skip: Platform.isWindows);

  for (final failure in ['错误摘要', '取消下载', '内容截断', '超过上限', '未完成发布']) {
    test('$failure 不留下安装包或临时文件', () async {
      final dir = temp();
      final token = CancelToken();
      final source = client(_GitHub((_) {
        if (failure == '未完成发布') return ResponseBody.fromString('', 404);
        if (failure == '错误摘要') return ResponseBody.fromString('wrong digest', 200);
        final length = failure == '超过上限' ? 1024 * 1024 * 1024 : _bytes.length + (failure == '内容截断' ? 1 : 0);
        return ResponseBody.fromBytes(_bytes, 200, headers: {'content-length': ['$length']});
      }));
      await expectLater(
        source.download(release, dir, token, onProgress: (_, _) {
          if (failure == '取消下载') token.cancel();
        }, onVerify: () {}),
        throwsA(failure == '取消下载' ? isA<DioException>() : isA<ReleaseError>()),
      );
      expect(dir.listSync(recursive: true).whereType<File>(), isEmpty);
    });
  }
}
