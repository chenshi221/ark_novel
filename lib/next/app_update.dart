import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'app_prefs.dart';
import 'app_release.dart';
import 'app_update_target.dart' if (dart.library.js_interop) 'app_update_target_web.dart';
import 'meta_cache.dart';
import 'session.dart';

final appPackageProvider = Provider<AppPackage?>((_) => appUpdateTarget);
final installedAppProvider = FutureProvider<PackageInfo>((_) => PackageInfo.fromPlatform());

final appReleaseClientProvider = Provider<AppReleaseClient>((ref) => AppReleaseClient(proxy: ref.watch(proxyProvider)));

enum UpdatePhase { idle, checking, current, available, downloading, verifying, ready, opening, permission, blocked }

class AppUpdateState {
  const AppUpdateState(this.phase, {this.release, this.file, this.error, this.received = 0, this.total});

  final UpdatePhase phase;
  final AppRelease? release;
  final File? file;
  final String? error;
  final int received;
  final int? total;

  bool get busy => switch (phase) {
    UpdatePhase.checking || UpdatePhase.downloading || UpdatePhase.verifying || UpdatePhase.opening => true,
    _ => false,
  };
}

// 保留下载任务和已验证的包，切换页面或去系统授权时不丢失进度。
final appUpdateProvider = NotifierProvider<AppUpdateController, AppUpdateState>(AppUpdateController.new);

typedef _Operation = ({Ref generation, CancelToken token});

class AppUpdateController extends Notifier<AppUpdateState> {
  static const _channel = MethodChannel('ark/app_update');
  static const _cacheKey = 'app:release';
  CancelToken? _token;
  DateTime? _nextAuto;

  @override
  AppUpdateState build() {
    _nextAuto = null;
    ref.onDispose(() {
      _token?.cancel();
      _token = null;
    });
    return const AppUpdateState(UpdatePhase.idle);
  }

  // 刷新时 Notifier 实例可复用，但每次 build 的 Ref 不同。同步监听器也可能在一次 state 赋值中启动下一项任务。
  _Operation _begin() => (generation: ref, token: _token = CancelToken());

  bool _owns(_Operation op) => op.generation.mounted && identical(_token, op.token);

  void _finish(_Operation op) {
    if (identical(_token, op.token)) _token = null;
  }

  // 只缓存本机从 GitHub 取得的元数据，不写入用户备份和同步快照。
  Future<({AppRelease release, DateTime expires})?> _cached(AppPackage platform, DateTime now) async {
    final cached = await MetaCache.getMetaOnlyMap(_cacheKey);
    if (cached case {'ts': int ts, 'version': String version, 'platform': String name, 'sha256': String digest}) {
      if (name == platform.name && ts >= 0 && ts <= now.millisecondsSinceEpoch) {
        try {
          final release = AppRelease(version, platform, digest);
          return (release: release, expires: DateTime.fromMillisecondsSinceEpoch(ts).add(const Duration(days: 1)));
        } on ReleaseError {
          return null;
        }
      }
    }
    return null;
  }

  Future<PackageInfo> _installed({required bool retry}) async {
    try {
      if (retry && ref.read(installedAppProvider).hasError) return await ref.refresh(installedAppProvider.future);
      return await ref.read(installedAppProvider.future);
    } catch (_) {
      throw const ReleaseError('无法读取本机应用版本，请重新检查');
    }
  }

  // 授权时进程可能被回收。一天的时限只用于联网检查，离线恢复仍需复核版本和文件摘要。
  Future<void> restoreDownload() async {
    final platform = ref.read(appPackageProvider);
    if (platform == null || state.phase != UpdatePhase.idle || _token != null) return;
    final op = _begin();
    try {
      final release = (await _cached(platform, DateTime.now()))?.release;
      if (!_owns(op) || release == null) return;
      final installed = await _installed(retry: false);
      if (!_owns(op) || !release.isNewerThan(installed.version)) return;
      final file = await _verifiedDownload(release);
      if (!_owns(op) || file == null) return;
      state = AppUpdateState(UpdatePhase.ready, release: release, file: file);
    } on Exception {
      // 无可用缓存时保留手动检查入口，版本读取失败由面板显示。
    } finally {
      _finish(op);
    }
  }

  /// 返回本次新发现的版本，供首页提示。自动检查失败时不打扰阅读。
  Future<String?> check({bool automatic = false}) async {
    final platform = ref.read(appPackageProvider);
    if (platform == null || state.busy) return null;
    final now = DateTime.now();
    if (automatic && (!ref.read(appPref(P.appUpdateAuto, true)) || (_nextAuto?.isAfter(now) ?? false))) return null;
    final before = state;
    final op = _begin();
    try {
      final client = ref.read(appReleaseClientProvider);
      if (!_owns(op)) return null;
      state = const AppUpdateState(UpdatePhase.checking);
      if (!_owns(op)) return null;
      final installed = await _installed(retry: !automatic);
      if (!_owns(op)) return null;
      final meta = automatic ? await _cached(platform, now) : null;
      if (!_owns(op)) return null;
      final cached = meta != null && meta.expires.isAfter(now) ? meta : null;
      final release = cached?.release ?? await client.latest(platform, op.token);
      if (!_owns(op)) return null;
      final newer = release.isNewerThan(installed.version);
      _nextAuto = cached?.expires ?? now.add(const Duration(days: 1));
      if (cached == null) {
        MetaCache.putMetaOnlyMap(_cacheKey, {
          'ts': now.millisecondsSinceEpoch,
          'platform': platform.name,
          'version': release.version,
          'sha256': release.checksum,
        }).ignore();
      }
      final same = before.release?.version == release.version && before.release?.checksum == release.checksum;
      if (!newer) {
        state = const AppUpdateState(UpdatePhase.current);
      } else if (same && before.phase == UpdatePhase.blocked) {
        state = before;
      } else {
        final file = await _verifiedDownload(release);
        if (!_owns(op)) return null;
        final canContinue = same && before.phase == UpdatePhase.permission;
        final phase = file == null ? UpdatePhase.available : (canContinue ? UpdatePhase.permission : UpdatePhase.ready);
        state = AppUpdateState(phase, release: release, file: file);
      }
      if (_owns(op) && newer && cached == null && before.release?.version != release.version) return release.version;
    } catch (e) {
      if (!_owns(op)) return null;
      _nextAuto = now.add(const Duration(hours: 1));
      if (automatic || before.phase == UpdatePhase.blocked) {
        state = before;
      } else if (before.release == null) {
        state = AppUpdateState(UpdatePhase.idle, error: _message(e));
      } else {
        state = AppUpdateState(before.phase, release: before.release, file: before.file, error: _message(e));
      }
    } finally {
      _finish(op);
    }
    return null;
  }

  Future<File?> _verifiedDownload(AppRelease release) async {
    try {
      final file = release.fileIn(await getApplicationCacheDirectory());
      return await release.matches(file) ? file : null;
    } on FileSystemException {
      return null;
    } on MissingPlatformDirectoryException {
      return null;
    }
  }

  static String _message(Object e) => switch (e) {
    ReleaseError() => e.message,
    FileSystemException() => '无法保存安装包，请检查可用空间后重试',
    FormatException() => '校验文件格式异常，请稍后重试',
    _ => '无法连接 GitHub，请检查网络或代理后重试',
  };

  Future<void> download() async {
    final release = state.release;
    if (state.phase != UpdatePhase.available || release == null) return;
    final op = _begin();
    final token = op.token;
    try {
      final client = ref.read(appReleaseClientProvider);
      if (!_owns(op)) return;
      state = AppUpdateState(UpdatePhase.downloading, release: release);
      if (!_owns(op)) return;
      final cache = await getApplicationCacheDirectory();
      if (!_owns(op)) return;
      if (token.isCancelled) throw token.cancelError!;
      final clock = Stopwatch()..start();
      final file = await client.download(
        release,
        cache,
        token,
        onProgress: (received, total) {
          if (!_owns(op) || token.isCancelled || (clock.elapsedMilliseconds < 80 && state.received > 0 && received != total)) return;
          clock.reset();
          state = AppUpdateState(UpdatePhase.downloading, release: release, received: received, total: total);
        },
        onVerify: () {
          if (_owns(op) && !token.isCancelled) state = AppUpdateState(UpdatePhase.verifying, release: release);
        },
      );
      if (!_owns(op)) return;
      if (token.isCancelled) throw token.cancelError!;
      state = AppUpdateState(UpdatePhase.ready, release: release, file: file);
    } catch (e) {
      if (_owns(op)) state = AppUpdateState(UpdatePhase.available, release: release, error: token.isCancelled ? null : _message(e));
    } finally {
      _finish(op);
    }
  }

  void cancelDownload() {
    if (state.phase == UpdatePhase.downloading) _token?.cancel();
  }

  Future<void> open() async {
    final release = state.release;
    final file = state.file;
    if (release == null || file == null || state.busy) return;
    final op = _begin();
    try {
      state = AppUpdateState(UpdatePhase.opening, release: release, file: file);
      if (!_owns(op)) return;
      final matches = await release.matches(file);
      if (!_owns(op)) return;
      if (!matches) {
        await release.discard(file);
        throw const ReleaseError('安装包已丢失或校验失败，请重新下载');
      }
      if (release.platform == AppPackage.android) {
        final opened = await _channel.invokeMethod<bool>('install', release.version);
        if (!_owns(op)) return;
        if (opened == null) throw PlatformException(code: 'unavailable');
        if (!opened) {
          state = AppUpdateState(UpdatePhase.permission, release: release, file: file);
          return;
        }
      } else if (!await launchUrl(file.uri, mode: LaunchMode.externalApplication)) {
        throw PlatformException(code: 'unavailable');
      }
      if (_owns(op)) state = AppUpdateState(UpdatePhase.ready, release: release, file: file);
    } catch (e) {
      if (!_owns(op)) return;
      final message = switch (e) {
        ReleaseError() => e.message,
        PlatformException(code: 'missing_apk') => '安装包已丢失，请重新下载',
        PlatformException(code: 'read_failed') => '暂时无法读取安装包，请稍后重试',
        PlatformException(code: 'permission_unavailable') => '请在系统设置中找到「安装未知应用」，允许 Ark Novel 安装应用后再重试',
        PlatformException(code: 'wrong_package') => '安装包的应用包名不匹配，已停止安装',
        PlatformException(code: 'wrong_signature') => '签名与当前应用不同，无法覆盖升级。请保留现有应用，可在「设置 → 数据与存储」导出完整备份。',
        PlatformException(code: 'old_apk') => '安装包的构建号没有更新，已停止安装',
        PlatformException(code: 'invalid_apk') => '安装包信息不匹配，已停止安装',
        FileSystemException() => '无法读取安装包，请重新下载',
        _ => '系统无法打开安装包，请重试或前往版本页手动下载',
      };
      final phase = switch (e) {
        PlatformException(code: 'wrong_package' || 'wrong_signature' || 'old_apk' || 'invalid_apk') => UpdatePhase.blocked,
        PlatformException(code: 'missing_apk') || ReleaseError() || FileSystemException() => UpdatePhase.available,
        _ => UpdatePhase.ready,
      };
      state = AppUpdateState(phase, release: release, file: phase == UpdatePhase.ready ? file : null, error: message);
    } finally {
      _finish(op);
    }
  }
}
