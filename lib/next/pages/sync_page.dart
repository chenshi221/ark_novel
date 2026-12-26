import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../app_prefs.dart';
import '../diag_log.dart';
import '../motion.dart';
import '../sync.dart';
import '../widgets.dart';
import '../x_list.dart';
import '../text.dart';

/// 同步设置：坚果云（或其他 WebDAV）。应用密码在坚果云网页端"账户信息 → 安全选项 → 第三方应用管理"里生成。
class SyncPage extends ConsumerStatefulWidget {
  const SyncPage({super.key, this.onBack, @visibleForTesting this.readPassword});

  final VoidCallback? onBack;
  final Future<String> Function()? readPassword;

  @override
  ConsumerState<SyncPage> createState() => _SyncPageState();
}

enum _PasswordLoad { loading, loaded, empty, failed }

// 退场动画和窗口切换会让新旧页面短暂共存。只共享尚未落盘的编辑，不缓存从安全存储读出的密码。
final _syncDraftProvider = Provider((_) => _SyncDraft());
typedef _SyncFields = ({String url, String user, String folder, String? password});

class _SyncDraft {
  _SyncFields? fields;
  String? error;
  Future<void>? _saving;
  int _revision = 0;

  int edit(_SyncFields next) {
    fields = next;
    error = null;
    _saving = null;
    return ++_revision;
  }

  Future<void> save({int? revision}) {
    final data = fields;
    // 退场期间新页可能已经接着编辑，旧页不能替它提交输入中的内容。
    if (data == null || (revision != null && revision != _revision)) return Future.value();
    return _saving ??= _write(data, _revision);
  }

  Future<void> _write(_SyncFields data, int revision) async {
    try {
      // Sync.save 串行写入。保留密码时由它读取最新值，不能写回页面加载时的旧值。
      await Sync.save(url: data.url, user: data.user, folder: data.folder, pass: data.password);
      if (revision == _revision) {
        fields = null;
        error = null;
      }
    } catch (e) {
      if (revision == _revision) error = e is SyncException ? e.message : '保存同步设置失败，请重试';
      rethrow;
    } finally {
      if (revision == _revision) _saving = null;
    }
  }
}

class _SyncPageState extends ConsumerState<SyncPage> {
  late final _SyncDraft _draft;
  late final TextEditingController _url, _user, _pass, _folder;
  ScaffoldMessengerState? _messenger;
  String? _note;
  bool _busy = false;
  bool _showPass = false;
  late final Future<void> _passwordReady;
  _PasswordLoad _passLoad = _PasswordLoad.loading;
  bool _passEdited = false;
  int? _lastEdit;

  @override
  void initState() {
    super.initState();
    _draft = ref.read(_syncDraftProvider);
    final fields = _draft.fields;
    _url = TextEditingController(text: fields?.url ?? Sync.url);
    _user = TextEditingController(text: fields?.user ?? Sync.user);
    _folder = TextEditingController(text: fields?.folder ?? Sync.folder);
    _pass = TextEditingController(text: fields?.password);
    _passEdited = fields?.password != null;
    _note = _draft.error;
    _passwordReady = _loadPassword();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.maybeOf(context);
  }

  Future<void> _loadPassword() async {
    final hasDraftPassword = _pass.text.isNotEmpty;
    try {
      final password = await (widget.readPassword ?? Sync.password)();
      if (!mounted) return;
      setState(() {
        // 快速重开时可能先读到旧空值，仍要允许用户主动清空继承的输入。
        _passLoad = password.isEmpty && !hasDraftPassword ? _PasswordLoad.empty : _PasswordLoad.loaded;
        if (!_passEdited) _pass.text = password;
      });
    } catch (_) {
      if (mounted) setState(() => _passLoad = _PasswordLoad.failed);
    }
  }

  void _changed(TextEditingController controller) {
    var password = _draft.fields?.password;
    if (controller == _pass) {
      _passEdited = true;
      // null 表示保留存储中的值，空串仅代表读取成功后主动清空。
      password = _pass.text.isNotEmpty || _passLoad == _PasswordLoad.loaded ? _pass.text : null;
    }
    _lastEdit = _draft.edit((url: _url.text, user: _user.text, folder: _folder.text, password: password));
  }

  @override
  void dispose() {
    if (_lastEdit != null && _draft.fields != null) unawaited(_saveOnExit());
    _url.dispose();
    _user.dispose();
    _pass.dispose();
    _folder.dispose();
    super.dispose();
  }

  Future<void> _saveOnExit() async {
    try {
      if (_passLoad == _PasswordLoad.loading) await _passwordReady;
      await _draft.save(revision: _lastEdit);
    } catch (_) {
      final message = _draft.error;
      final messenger = _messenger;
      if (message != null && messenger != null && messenger.mounted) messenger.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _save() async {
    if (_passLoad == _PasswordLoad.loading) await _passwordReady;
    final password = _draft.fields?.password;
    await _draft.save();
    if (mounted && password != null) _passLoad = password.isEmpty ? _PasswordLoad.empty : _PasswordLoad.loaded;
  }

  Future<void> _test() async {
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      await _save();
      await Sync.test();
      _note = '连接成功';
    } catch (e) {
      _note = '$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  /// 导出：把本机同步快照存成一个 JSON 交给系统分享（发给自己、存到文件都行）。
  Future<void> _export() async {
    final file = File('${(await getTemporaryDirectory()).path}/ark_novel_sync_snapshot.json');
    await file.writeAsString(await Sync.exportJson());
    await SharePlus.instance.share(ShareParams(files: [XFile(file.path)]));
  }

  /// 导入：选一个导出的 JSON，按同步规则并入本机（不会覆盖）。
  Future<void> _import() async {
    try {
      final picked = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['json']);
      if (picked == null) return;
      final merged = await Sync.importBackup(utf8.decode(await File(picked.path!).readAsBytes()));
      if (!mounted) return;
      setState(() => _note = merged ? '已导入备份' : '这是本机导出的备份，不需要导入');
    } catch (e) {
      if (mounted) setState(() => _note = '导入失败：$e');
    }
  }

  Future<void> _pullOnly() async {
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      await _save();
      final n = await Sync.pullOnly(forceRefresh: true);
      _note = n == 0 ? '拉取完成，暂无其他设备快照' : '已拉取并合并 $n 台设备的数据';
    } catch (e) {
      _note = '拉取失败：$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _pushOnly() async {
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      await _save();
      await Sync.pushOnly();
      _note = '已上传本机快照';
    } on LocalSyncExpiredException catch (e) {
      _note = '$e';
    } catch (e) {
      _note = '上传失败：$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  /// 本机太久没同步时，用户确认后仍然上传（其他设备删过的内容可能会重新出现）。
  Future<void> _uploadExpired() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('仍然上传本机数据？'),
        content: const Text('其他设备在这段时间里删掉的书、书签、规则等，如果本机还留着，上传后会在所有设备上重新出现。建议先在「设置 → 数据与存储」导出一份完整备份。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('上传')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _sync(allowExpired: true);
  }

  Future<void> _sync({bool allowExpired = false}) async {
    setState(() {
      _busy = true;
      _note = null;
    });
    try {
      await _save();
      if (mounted) await ref.read(syncProvider.notifier).run(allowExpired: allowExpired, forceRefresh: true);
    } on SyncException catch (e) {
      _note = e.message;
    } catch (_) {
      _note = '保存同步设置失败，请重试';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyDiagnostics() async {
    final local = Sync.localDiagnostics();
    final last = Sync.lastDiag;
    final report = DiagLog.dump(
      meta: {
        'SyncConfigured': Sync.configured,
        'DeviceId': local.deviceId,
        'LastSyncMs': local.lastSync,
        'PendingShelfOps': local.pendingOps,
        'Tombstones': local.tombCount,
        if (last != null) ...{
          'LastRunMerged': last.merged,
          'LastRunSkipped': last.skipped.join(', '),
          'LastRunFailed': last.failed.join(', '),
          if (last.error != null) 'LastRunError': last.error,
        },
      },
    );
    await Clipboard.setData(ClipboardData(text: report));
    if (mounted) setState(() => _note = '已复制脱敏同步诊断信息');
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(syncProvider);
    ref.watch(appPrefsProvider);
    final prefs = ref.read(appPrefsProvider.notifier);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final cardRadius = (theme.cardTheme.shape as RoundedRectangleBorder?)?.borderRadius ?? BorderRadius.circular(16);
    final last = Sync.lastSync;
    final busy = _busy || status.busy || _passLoad == _PasswordLoad.loading;
    final lastText = last > 0 ? '上次同步：${'${DateTime.fromMillisecondsSinceEpoch(last)}'.split('.').first.substring(0, 16)}' : '尚未同步';
    // 顶上一块状态卡：图标、是否已配置、上次同步时间；测试 / 同步的结果也显示在这里
    final message = _note ?? status.message;
    final card = Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: scheme.surfaceContainer, borderRadius: cardRadius),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          XLeading(icon: Sync.configured ? Icons.cloud_done_outlined : Icons.cloud_off_outlined, color: Sync.configured ? scheme.primary : null),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(Sync.configured ? '已配置 WebDAV 同步' : '未配置同步', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: scheme.onSurface)),
                const SizedBox(height: 2),
                Text(lastText, style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
                AppCollapse(
                  visible: message != null,
                  duration: AppMotion.standard,
                  reverseDuration: AppMotion.fast,
                  child: message == null
                      ? const SizedBox.shrink()
                      : Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(message, style: TextStyle(fontSize: 13, height: 1.4, color: message == '连接成功' ? scheme.primary : scheme.onSurface)),
                        ),
                ),
                if (_note == null ? status.expired : _note == const LocalSyncExpiredException().toString())
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: OutlinedButton(onPressed: busy ? null : _uploadExpired, child: const Text('仍然上传本机')),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    Widget field(TextEditingController c, String label, IconData icon, {String? helper, bool secret = false, TextInputType? type}) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
      child: TextField(
        controller: c,
        obscureText: secret && !_showPass,
        enableInteractiveSelection: true,
        autocorrect: false,
        keyboardType: type,
        onChanged: (_) => _changed(c),
        decoration: InputDecoration(
          label: Text(label),
          helper: helper == null ? null : Text(helper),
          helperMaxLines: 2,
          prefixIcon: Icon(icon, size: 20),
          suffixIcon: secret
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: hz(context, '粘贴'),
                      icon: const Icon(Icons.content_paste_outlined, size: 19),
                      onPressed: () async {
                        final data = await Clipboard.getData(Clipboard.kTextPlain);
                        final t = data?.text?.trim();
                        if (mounted && t != null && t.isNotEmpty) {
                          c.text = t;
                          c.selection = TextSelection.collapsed(offset: t.length);
                          _changed(c);
                        }
                      },
                    ),
                    IconButton(
                      tooltip: hz(context, _showPass ? '隐藏密码' : '显示密码'),
                      icon: AppIconSwap(child: Icon(_showPass ? Icons.visibility_off_outlined : Icons.visibility_outlined, key: ValueKey(_showPass), size: 19)),
                      onPressed: () => setState(() => _showPass = !_showPass),
                    ),
                  ],
                )
              : null,
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(leading: widget.onBack == null ? null : BackButton(onPressed: widget.onBack), title: const Text('同步')),
      body: contentWidth(ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          card,
          const XDivider(),
          const XGroupTitle('WebDAV 账号'),
          field(_url, 'WebDAV 地址', Icons.link, type: TextInputType.url),
          field(_user, '账号', Icons.person_outline, helper: '坚果云填写注册邮箱'),
          field(_pass, '应用密码', Icons.key_outlined, secret: true, helper: '不是登录密码。坚果云在网页端「账户信息 → 安全选项 → 第三方应用管理」中生成'),
          if (_passLoad == _PasswordLoad.failed) const XNote('未能读取应用密码，已保留原密码。可重新输入。'),
          field(_folder, '同步文件夹', Icons.folder_outlined, helper: '将在 WebDAV 根目录下自动创建'),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
            child: Row(
              children: [
                Expanded(child: OutlinedButton(onPressed: busy ? null : _test, child: const Text('测试连接'))),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: busy ? null : _sync,
                    child: AppCrossfade(
                      duration: AppMotion.fast,
                      child: status.busy
                          ? SizedBox(key: const ValueKey('sync-spin'), width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: scheme.onPrimary))
                          : const Text('立即同步', key: ValueKey('sync-lbl')),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const XNote('配置后会在启动、切到后台及退出阅读时自动同步（间隔至少 10 分钟）。多台设备的数据按最新进度合并、阅读时长按设备累加，不会互相覆盖。'),
          const XDivider(),
          const XGroupTitle('可选同步项'),
          XSwitch(
            title: '同步也走网络代理',
            subtitle: '只在登录页填了 HTTP 代理时有用。坚果云等国内网盘建议关闭，直连更快',
            value: Hive.box('session').get(webDavViaProxyKey) as bool? ?? false,
            onChanged: (v) async {
              await Hive.box('session').put(webDavViaProxyKey, v);
              if (mounted) setState(() {});
            },
          ),
          XSwitch(
            title: '同步自定义头像',
            value: prefs.get(P.syncAvatar, true),
            onChanged: (v) => prefs.set(P.syncAvatar, v),
          ),
          XSwitch(
            title: '同步书架与更新偏好',
            value: prefs.get(P.syncShelfPrefs, false),
            onChanged: (v) => prefs.set(P.syncShelfPrefs, v),
          ),
          XSwitch(
            title: '同步阅读器设置',
            value: prefs.get(P.syncReaderPrefs, false),
            onChanged: (v) => prefs.set(P.syncReaderPrefs, v),
          ),
          XSwitch(
            title: '同步外观与主题',
            value: prefs.get(P.syncAppearance, false),
            onChanged: (v) => prefs.set(P.syncAppearance, v),
          ),
          const XDivider(),
          const XGroupTitle('手动同步快照'),
          XTile(leading: const XLeading(icon: Icons.upload_outlined), title: '导出同步快照（JSON）', subtitle: '不含离线正文与扩展包；完整备份请到「设置 → 数据与存储」', onTap: _export),
          XTile(leading: const XLeading(icon: Icons.download_outlined), title: '导入同步快照', subtitle: '合并到本机，不覆盖现有进度和统计', onTap: _import),
          const XDivider(),
          const XGroupTitle('同步诊断与修复'),
          () {
            final d = Sync.localDiagnostics();
            final ld = Sync.lastDiag;
            final summary = [
              '设备编号：${d.deviceId.isEmpty ? '首次同步时生成' : (d.deviceId.length > 10 ? '${d.deviceId.substring(0, 10)}…' : d.deviceId)}',
              '待回放书架操作：${d.pendingOps}',
              '删除墓碑：${d.tombCount}',
              if (ld != null) '最近结果：合并 ${ld.merged} 台${ld.skipped.isNotEmpty ? ' · 跳过 ${ld.skipped.length}' : ''}${ld.failed.isNotEmpty ? ' · 失败 ${ld.failed.length}' : ''}',
            ].join('  ·  ');
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                XNote(summary),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                  child: Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: busy || !Sync.configured ? null : _pullOnly,
                        icon: const Icon(Icons.cloud_download_outlined, size: 17),
                        label: const Text('仅拉取合并'),
                      ),
                      OutlinedButton.icon(
                        onPressed: busy || !Sync.configured ? null : _pushOnly,
                        icon: const Icon(Icons.cloud_upload_outlined, size: 17),
                        label: const Text('仅上传本机'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _copyDiagnostics,
                        icon: const Icon(Icons.bug_report_outlined, size: 17),
                        label: const Text('复制诊断信息'),
                      ),
                    ],
                  ),
                ),
              ],
            );
          }(),
        ],
      )),
    );
  }
}
