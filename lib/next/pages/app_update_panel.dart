import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_prefs.dart';
import '../app_release.dart';
import '../app_update.dart';
import '../text.dart';
import '../x_list.dart';

/// 和「章节更新」使用不同的版本来源、检查频率与状态。
class AppUpdatePanel extends ConsumerStatefulWidget {
  const AppUpdatePanel({super.key});

  @override
  ConsumerState<AppUpdatePanel> createState() => _AppUpdatePanelState();
}

class _AppUpdatePanelState extends ConsumerState<AppUpdatePanel> {
  @override
  void initState() {
    super.initState();
    unawaited(ref.read(appUpdateProvider.notifier).restoreDownload());
  }

  static String _size(int n) => '${(n / 1048576).toStringAsFixed(1)} MB';

  Future<void> _openRelease(BuildContext context, Uri url) async {
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
    } catch (_) {}
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('无法打开浏览器，请稍后再试')));
  }

  @override
  Widget build(BuildContext context) {
    final platform = ref.watch(appPackageProvider);
    final installed = ref.watch(installedAppProvider);
    final state = ref.watch(appUpdateProvider);
    final controller = ref.read(appUpdateProvider.notifier);
    final colors = Theme.of(context).colorScheme;
    final phase = state.phase;
    final release = state.release;
    final total = state.total;
    final ready = state.file != null;
    final downloading = phase == UpdatePhase.downloading;
    final status = switch (phase) {
      UpdatePhase.idle => platform == null ? '此设备暂不支持应用内更新' : null,
      UpdatePhase.checking => '正在检查新版本…',
      UpdatePhase.current => '已是最新版本',
      UpdatePhase.available => '发现新版本 v${release!.version}',
      UpdatePhase.downloading => '正在下载 v${release!.version}',
      UpdatePhase.verifying => '正在验证 SHA-256…',
      UpdatePhase.ready => 'v${release!.version} 已通过 SHA-256 校验',
      UpdatePhase.opening => '正在检查安装包…',
      UpdatePhase.permission => '请允许 Ark Novel 安装应用，返回后点「继续安装」',
      UpdatePhase.blocked => '无法安装 v${release!.version}',
    };
    final action = switch (platform) {
      AppPackage.android => phase == UpdatePhase.permission ? '继续安装' : '安装更新',
      AppPackage.macos => '打开磁盘映像',
      AppPackage.windows => '打开便携包',
      null => '',
    };
    final hint = switch (platform) {
      AppPackage.android => '由系统确认安装。签名不同的版本无法覆盖升级，请保留原应用和数据。',
      AppPackage.macos => '打开 DMG 后退出 Ark Novel，将新版拖到「应用程序」替换旧版。此版本未经 Apple 公证。',
      AppPackage.windows => '打开 ZIP 后退出 Ark Novel，将整个目录解压到新文件夹，再运行 ark_novel.exe。此版本未做代码签名。',
      null => '',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 18),
          child: Column(
            children: [
              Image.asset('assets/images/logo.png', width: 64, height: 64, excludeFromSemantics: true),
              const SizedBox(height: 12),
              Text('Ark Novel', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text(
                installed.when(
                  skipLoadingOnRefresh: false,
                  data: (info) => '当前版本 v${info.version}${info.buildNumber.isEmpty ? '' : ' (${info.buildNumber})'}',
                  loading: () => '正在读取版本…',
                  error: (_, _) => '无法读取本机版本',
                ),
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
              if (status != null) ...[
                const SizedBox(height: 16),
                Semantics(
                  liveRegion: true,
                  child: Text(status, textAlign: TextAlign.center, style: TextStyle(color: colors.primary, fontWeight: FontWeight.w600)),
                ),
              ],
              if (state.busy) ...[
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 360),
                  child: LinearProgressIndicator(value: downloading && total != null ? state.received / total : null),
                ),
                if (downloading) ...[
                  const SizedBox(height: 6),
                  Text(total == null ? _size(state.received) : '${_size(state.received)} / ${_size(total)} · ${(state.received * 100 / total).floor()}%'),
                ],
              ],
              if (state.error case final message?) ...[
                const SizedBox(height: 12),
                Semantics(liveRegion: true, child: Text(message, style: TextStyle(color: colors.error), textAlign: TextAlign.center)),
              ],
              if (platform != null) ...[
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (downloading) OutlinedButton(onPressed: controller.cancelDownload, child: const Text('取消下载')),
                    if (phase == UpdatePhase.available || ready && !state.busy)
                      FilledButton.icon(
                        onPressed: ready ? controller.open : controller.download,
                        icon: Icon(ready ? Icons.open_in_new : Icons.download_rounded, size: 18),
                        label: Text(ready ? action : (state.error == null ? '下载更新' : '重新下载')),
                      ),
                    if (!state.busy && release == null)
                      FilledButton.icon(onPressed: () => controller.check(), icon: const Icon(Icons.refresh, size: 18), label: const Text('检查更新')),
                    if (!state.busy && release != null) TextButton(onPressed: () => controller.check(), child: const Text('重新检查')),
                  ],
                ),
              ],
            ],
          ),
        ),
        if (release != null) ...[
          XNote(release.fileName),
          if (ready) XNote(hint),
        ],
        const XDivider(),
        if (platform != null)
          XSwitch(
            title: '每天自动检查应用更新',
            subtitle: '打开应用或回到前台时检查，只提示新版本，下载前由你确认',
            value: ref.watch(appPref(P.appUpdateAuto, true)),
            onChanged: (v) => ref.read(appPrefsProvider.notifier).set(P.appUpdateAuto, v),
          ),
        XTile(
          title: '在 GitHub 查看版本说明',
          subtitle: 'chenshi221/ark_novel',
          trailing: const Icon(Icons.open_in_new, size: 18),
          onTap: () => _openRelease(context, release?.details ?? releasesPage),
        ),
      ],
    );
  }
}
