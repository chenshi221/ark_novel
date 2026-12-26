import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:path/path.dart' as p;

enum AppPackage {
  android('android-arm64.apk'),
  macos('macos-arm64.dmg'),
  windows('windows-x64.zip');

  const AppPackage(this.suffix);
  final String suffix;
}

class ReleaseError implements Exception {
  const ReleaseError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 只接受本仓库 release-please 生成的正式版本号。构建号只供界面展示。
final _version = RegExp(r'^(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})\.(0|[1-9]\d{0,8})$');
final _digest = RegExp(r'^[a-f0-9]{64}$');
const _releases = 'https://github.com/chenshi221/ark_novel/releases';
final releasesPage = Uri.parse(_releases);

// 缓存根目录在 macOS 等系统上可能有路径别名，只有其直属的普通目录可用于更新。
Future<bool> _safeDirectory(Directory dir, {bool create = false}) async {
  var type = await FileSystemEntity.type(dir.path, followLinks: false);
  if (create && type == FileSystemEntityType.notFound) {
    await dir.create(recursive: true);
    type = await FileSystemEntity.type(dir.path, followLinks: false);
  }
  if (type != FileSystemEntityType.directory) return false;
  final root = await dir.parent.resolveSymbolicLinks();
  return p.equals(await dir.resolveSymbolicLinks(), p.join(root, 'ark_updates'));
}

Future<bool> _regularFile(File file) async =>
    await _safeDirectory(file.parent) && await FileSystemEntity.type(file.path, followLinks: false) == FileSystemEntityType.file;

class AppRelease {
  AppRelease(this.version, this.platform, this.checksum) {
    if (!_version.hasMatch(version) || !_digest.hasMatch(checksum)) throw const ReleaseError('版本或校验信息不正确');
  }

  final String version;
  final AppPackage platform;
  final String checksum;

  String get fileName => 'ArkNovel-$version-${platform.suffix}';
  File fileIn(Directory cache) => File(p.join(cache.path, 'ark_updates', fileName));
  Uri get details => Uri.parse('$_releases/tag/ark_novel-v$version');
  Uri get _url => Uri.parse('$_releases/download/ark_novel-v$version/$fileName');

  bool isNewerThan(String installed) {
    if (!_version.hasMatch(installed)) throw const ReleaseError('无法识别当前应用版本');
    final current = installed.split('.').map(int.parse).toList();
    final next = version.split('.').map(int.parse).toList();
    for (var i = 0; i < 3; i++) {
      if (next[i] != current[i]) return next[i] > current[i];
    }
    return false;
  }

  Future<bool> matches(File file) async {
    if (!await _regularFile(file)) return false;
    // 大文件的 SHA-256 计算放在后台，下载结束和交给系统打开前分别校验。
    final path = file.path;
    final digest = await Isolate.run(() async => (await sha256.bind(File(path).openRead()).first).toString());
    return checksum == digest && await _regularFile(file);
  }

  Future<void> discard(File file) async {
    if (p.basename(file.path) == fileName && await _regularFile(file)) await file.delete();
  }
}

/// 只保存代理快照。每次检查或下载独立持有连接，不携带文库 Cookie 或 WebDAV 凭据。
class AppReleaseClient {
  AppReleaseClient({this._proxy = '', this._adapter});

  final String _proxy;
  final HttpClientAdapter? _adapter;

  Future<T> _withClient<T>(Future<T> Function(Dio) operation) async {
    final dio = Dio(BaseOptions(
      headers: {'User-Agent': 'ArkNovel-Update', 'Accept-Encoding': 'identity'},
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 30),
      responseType: ResponseType.stream,
      followRedirects: false,
      validateStatus: (_) => true,
    ));
    dio.httpClientAdapter = _adapter ?? IOHttpClientAdapter(
      createHttpClient: () => HttpClient()..findProxy = (_) => _proxy.isEmpty ? 'DIRECT' : 'PROXY $_proxy',
    );
    try {
      return await operation(dio);
    } finally {
      // 外部注入的适配器可在多次调用之间复用，由 close 统一释放。
      if (_adapter == null) dio.close();
    }
  }

  void close() => _adapter?.close();

  static const _manifestPrefix = '$_releases/download/ark_novel-v';
  static const _manifestSuffix = '/SHA256SUMS';
  static const _maxBytes = 512 * 1024 * 1024;
  static const _maxManifestBytes = 16 * 1024;

  // Dio 的包装流不会把订阅取消传给源流。每个请求单独中止，不能反向取消用户令牌。
  Future<Response<ResponseBody>> _get(Dio dio, Uri uri, CancelToken token) {
    if (token.isCancelled) throw token.cancelError!;
    final request = CancelToken();
    unawaited(token.whenCancel.then((_) => request.cancel()));
    return dio.getUri<ResponseBody>(uri, cancelToken: request);
  }

  Future<void> _abort(Response<ResponseBody> response) async {
    final request = response.requestOptions.cancelToken!;
    request.cancel();
    await request.whenCancel;
  }

  // latest/download 会先指向带版本号的地址，再跳到 GitHub 的附件服务器。
  // 检查和下载始终使用该版本，即使用户点下载前又发布了一版也不会串包。
  Future<AppRelease> latest(AppPackage platform, CancelToken token) => _withClient((dio) async {
    final response = await _get(dio, Uri.parse('$_releases/latest/download/SHA256SUMS'), token);
    final location = await _redirect(response);
    final url = location.toString();
    if (!url.startsWith(_manifestPrefix) || !url.endsWith(_manifestSuffix)) throw const ReleaseError('无法识别正式版标签');
    final version = url.substring(_manifestPrefix.length, url.length - _manifestSuffix.length);
    if (!_version.hasMatch(version)) throw const ReleaseError('无法识别正式版标签');

    final manifest = await _asset(dio, location, token);
    final bytes = <int>[];
    try {
      final body = manifest.data!;
      if (body.contentLength > _maxManifestBytes) throw const ReleaseError('校验文件过大');
      await for (final chunk in body.stream) {
        if (bytes.length + chunk.length > _maxManifestBytes) throw const ReleaseError('校验文件过大');
        bytes.addAll(chunk);
      }
    } catch (_) {
      await _abort(manifest);
      rethrow;
    }
    final name = 'ArkNovel-$version-${platform.suffix}';
    final lines = const LineSplitter().convert(ascii.decode(bytes));
    final matches = lines.where((line) => line.endsWith('  $name')).toList();
    if (matches.length != 1) throw const ReleaseError('未找到适合此设备的安装包，请稍后再试');
    final line = matches.single;
    return AppRelease(version, platform, line.substring(0, line.length - name.length - 2));
  });

  Future<Uri> _redirect(Response<ResponseBody> response) async {
    await _abort(response);
    final status = response.statusCode;
    if (status == 404) throw const ReleaseError('安装包尚未发布完成，请稍后再试');
    if (status == 403 || status == 429) throw const ReleaseError('GitHub 暂时限制访问，请稍后再试');
    final location = response.headers.value(HttpHeaders.locationHeader);
    if (!const {301, 302, 303, 307, 308}.contains(status) || location == null) throw const ReleaseError('无法获取发布文件，请稍后重试');
    return response.requestOptions.uri.resolve(location);
  }

  Future<Response<ResponseBody>> _asset(Dio dio, Uri uri, CancelToken token) async {
    for (var i = 0; i < 4; i++) {
      final response = await _get(dio, uri, token);
      if (response.statusCode == 200) return response;
      uri = await _redirect(response);
      if (uri.scheme != 'https' || uri.port != 443 || uri.userInfo.isNotEmpty ||
          !const {'release-assets.githubusercontent.com', 'objects.githubusercontent.com'}.contains(uri.host)) {
        throw const ReleaseError('下载地址异常，已停止更新');
      }
    }
    throw const ReleaseError('下载重定向次数过多');
  }

  Future<File> download(
    AppRelease release,
    Directory cache,
    CancelToken token, {
    required void Function(int received, int? total) onProgress,
    required void Function() onVerify,
  }) => _withClient((dio) async {
    final target = release.fileIn(cache);
    if (!await _safeDirectory(target.parent, create: true)) throw const ReleaseError('更新缓存目录异常，请清理缓存后重试');
    final random = Random.secure();
    final id = base64Url.encode(List.generate(12, (_) => random.nextInt(256)));
    final temp = File(p.join(target.parent.path, '.$id.part'));
    await temp.create(exclusive: true);
    try {
      final response = await _asset(dio, release._url, token);
      IOSink? sink;
      var received = 0;
      final int length;
      try {
        final body = response.data!;
        length = body.contentLength;
        if (length == 0 || length > _maxBytes) throw const ReleaseError('安装包大小异常');
        if (!await _regularFile(temp)) throw const ReleaseError('临时文件已丢失，请重新下载');
        sink = temp.openWrite();
        await sink.addStream(body.stream.map((bytes) {
          if (token.isCancelled) throw token.cancelError!;
          received += bytes.length;
          if (received > _maxBytes || (length > 0 && received > length)) throw const ReleaseError('安装包大小异常');
          onProgress(received, length > 0 ? length : null);
          return bytes;
        }));
      } catch (_) {
        await _abort(response);
        // addStream 失败时文件可能已经关闭，保留第一次异常及其堆栈。
        try {
          await sink?.close();
        } catch (_) {}
        rethrow;
      }
      await sink.close();
      if (token.isCancelled) throw token.cancelError!;
      if (received == 0 || (length > 0 && received != length)) throw const ReleaseError('下载不完整，请重新下载');
      onVerify();
      if (!await release.matches(temp)) throw const ReleaseError('安装包 SHA-256 校验失败，已删除文件');
      if (token.isCancelled) throw token.cancelError!;
      final file = await temp.rename(target.path);
      await _clearOlderPackages(file, release);
      return file;
    } catch (_) {
      try {
        if (await _regularFile(temp)) await temp.delete();
      } catch (_) {}
      rethrow;
    }
  });

  // 只清理更新缓存内本平台旧版安装包，不碰解压目录或用户另存的文件。
  Future<void> _clearOlderPackages(File current, AppRelease release) async {
    const prefix = 'ArkNovel-';
    final suffix = '-${release.platform.suffix}';
    try {
      if (!await _safeDirectory(current.parent)) return;
      await for (final entry in current.parent.list(followLinks: false)) {
        if (entry is! File) continue;
        final name = p.basename(entry.path);
        if (name.length <= prefix.length + suffix.length || !name.startsWith(prefix) || !name.endsWith(suffix)) continue;
        final version = name.substring(prefix.length, name.length - suffix.length);
        if (_version.hasMatch(version) && release.isNewerThan(version) && await _regularFile(entry)) await entry.delete();
      }
    } on FileSystemException {
      // Windows 的旧安装包可能仍被占用，清理失败不影响本次更新。
    }
  }
}
