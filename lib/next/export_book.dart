import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show Uint8List, compute, kIsWeb, visibleForTesting;
import 'package:flutter/material.dart' hide Text;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../models/cat_chapter.dart';
import '../models/cat_volume.dart';
import '../models/content.dart';
import 'cache.dart';
import 'data.dart' show NovelPage;
import 'epub_codec.dart';
import 'image_cache.dart';
import 'library.dart' show LibraryStore;
import 'text.dart';
import 'volume_covers.dart';

enum ExportFormat { epub, txt }

typedef ExportResult = ({Uint8List bytes, String fileName, String mimeType, int chapterCount, int imageCount});
typedef ExportFileResult = ({String filePath, String fileName, String mimeType, int chapterCount, int imageCount});

Uint8List _encodeInIsolate(
  ({
    ExportFormat format,
    String title,
    String author,
    String description,
    Uint8List? coverBytes,
    List<EpubVolumeData> volumes,
  })
  args,
) {
  if (args.format == ExportFormat.epub) {
    return EpubBuilder.build(
      title: args.title,
      author: args.author,
      description: args.description,
      coverBytes: args.coverBytes,
      volumes: args.volumes,
    );
  }
  return TxtBuilder.build(
    title: args.title,
    author: args.author,
    description: args.description,
    volumes: args.volumes,
  );
}

String _missingChapters(List<String> missing) => '无法读取以下已缓存章节，请重新缓存后再导出：${missing.join('、')}';

/// 导出范围在开始时确定。之后索引仍在但正文丢失、损坏或无法解压，均须在替换目标前报错。
Future<Content?> _readChapter(String aid, CatChapter chapter) async {
  try {
    final content = await ChapterCache.get(aid, chapter.cid);
    if (content == null || content.text.trim().isEmpty && content.images.isEmpty) return null;
    // 缓存里的图片列表是惰性 cast，在这里发现损坏，才能把错误归到这章。
    return content.images.isEmpty ? content : Content(text: content.text, images: List<String>.of(content.images));
  } catch (_) {
    return null;
  }
}

String _chapterLabel(String volume, CatChapter chapter) => '$volume · ${chapter.title.isEmpty ? chapter.cid : chapter.title}';

/// 写完一章后编码器才请求下一章，限制解压正文和内存插图的在途大小。
class _RequestedVolume implements ExportVolumeSource {
  const _RequestedVolume(this.title, this.chapterCount, this.index, this.requests);

  @override
  final String title;
  @override
  final int chapterCount;
  final int index;
  final SendPort requests;

  @override
  Stream<EpubChapterData> readChapters() async* {
    final missing = <String>[];
    for (var i = 0; i < chapterCount; i++) {
      final reply = ReceivePort();
      try {
        requests.send((index, i, reply.sendPort));
        final chapter = await reply.first;
        if (chapter is String) throw FormatException(chapter);
        if (chapter case (String label,)) {
          missing.add(label);
        } else {
          yield chapter as EpubChapterData;
        }
      } finally {
        reply.close();
      }
    }
    if (missing.isNotEmpty) throw FormatException(_missingChapters(missing));
  }
}

Future<int> _encodeToFileInIsolate(
  ({
    ExportFormat format,
    String outputPath,
    String title,
    String author,
    String description,
    String? coverPath,
    Uint8List? coverBytes,
    List<({String title, int count})> directory,
    SendPort requests,
  })
  args,
) async {
  final volumes = [
    for (var i = 0; i < args.directory.length; i++)
      _RequestedVolume(args.directory[i].title, args.directory[i].count, i, args.requests),
  ];
  if (args.format == ExportFormat.epub) {
    return EpubBuilder.buildToFile(
      args.outputPath,
      title: args.title,
      author: args.author,
      description: args.description,
      coverPath: args.coverPath,
      coverBytes: args.coverBytes,
      volumes: volumes,
    );
  }
  await TxtBuilder.buildToFile(
    args.outputPath,
    title: args.title,
    author: args.author,
    description: args.description,
    volumes: volumes,
  );
  return 0;
}

/// 只在完整写入并关闭临时文件后替换目标。
Future<void> saveExportStream(Stream<List<int>> source, Uri destination) async {
  if (!destination.isScheme('file')) throw const FormatException('无法写入这个位置，请选择本机文件夹');
  final target = File.fromUri(destination);
  final temp = File(p.join(target.parent.path, '.ark-export-${DateTime.now().microsecondsSinceEpoch}-${math.Random.secure().nextInt(1 << 30)}'));
  await temp.create(exclusive: true);
  try {
    final writer = await temp.open(mode: FileMode.write);
    try {
      await for (final chunk in source) {
        await writer.writeFrom(chunk);
      }
      await writer.flush();
    } finally {
      await writer.close();
    }
    await temp.rename(target.path);
  } finally {
    await _deleteQuietly(temp.path);
  }
}

Future<Uri?> _pickExportTarget(BuildContext context, String suggested) async {
  final folder = await FilePicker.getDirectoryPath(dialogTitle: hz(context, '选择导出文件夹'));
  if (folder == null || !context.mounted) return null;
  final uri = Uri.tryParse(folder);
  if (!p.isAbsolute(folder) && uri?.hasScheme == true && !uri!.isScheme('file')) {
    throw const FormatException('无法写入这个位置，请选择本机文件夹');
  }
  final directory = uri?.isScheme('file') == true ? uri!.toFilePath() : folder;
  var name = suggested;
  final chosen = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
    title: const Text('另存为'),
    content: TextFormField(initialValue: suggested, onChanged: (v) => name = v, decoration: const InputDecoration(labelText: '文件名')),
    actions: [
      TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
      FilledButton(onPressed: () => Navigator.pop(ctx, name == suggested ? suggested : ExportBook.sanitizeFileName(name, fallback: suggested)), child: const Text('保存')),
    ],
  ));
  if (chosen == null) return null;
  final target = File(p.join(directory, chosen));
  if (await target.exists()) {
    if (!context.mounted) return null;
    final replace = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('替换已有文件？'),
      content: Text(target.path),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('替换')),
      ],
    ));
    if (replace != true) return null;
  }
  return target.uri;
}

/// 导出到临时目录时每次用一个单独的子目录：文件名保持书名（分享出去别人看到的就是书名），
/// 同一本书同时导出两次也不会互相覆盖。顺手删掉一小时前留下的导出：分享出去的文件接收方可能
/// 在分享框关掉后才去读，不能分享完立刻删。
@visibleForTesting
Future<String> exportTempPath(String tempRoot, String fileName, {DateTime? now}) async {
  final root = Directory(p.join(tempRoot, 'exports'));
  final at = now ?? DateTime.now();
  if (await root.exists()) {
    await for (final e in root.list()) {
      try {
        if (e is Directory && at.difference((await e.stat()).modified) > const Duration(hours: 1)) await e.delete(recursive: true);
      } catch (_) {}
    }
  }
  await root.create(recursive: true);
  final dir = await root.createTemp('book_');
  return p.join(dir.path, ExportBook.sanitizeFileName(fileName));
}

Future<void> _deleteQuietly(String path) async {
  try {
    final file = File(path);
    if (await file.exists()) await file.delete();
  } catch (_) {}
}

/// 导出已缓存书籍为 EPUB 或 TXT。
class ExportBook {
  ExportBook._();

  /// 返回该书当前可供导出的已缓存章节数。
  static int availableCount(String aid, List<CatVolume> catalogue, {Set<String>? onlyCids}) {
    var count = 0;
    for (final v in catalogue) {
      for (final c in v.chapters) {
        if (onlyCids != null && !onlyCids.contains(c.cid)) continue;
        if (ChapterCache.has(aid, c.cid)) count++;
      }
    }
    return count;
  }

  static final _reservedName = RegExp(r'^(?:CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|(?:COM|LPT)[1-9¹²³]) *($|\.)', caseSensitive: false);

  static String sanitizeFileName(String raw, {String fallback = 'book'}) {
    String clean(String s) => s.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]+'), '_').trim().replaceFirst(RegExp(r'[.\s]+$'), '');
    var name = clean(raw);
    if (name.isEmpty) name = clean(fallback);
    if (name.isEmpty) return 'book';
    if (_reservedName.hasMatch(name)) name = '_$name';
    // 为扩展名预留空间。桌面另存为传入的可能已经是完整文件名。
    final extension = RegExp(r'\.(epub|txt)$', caseSensitive: false).firstMatch(name)?.group(0) ?? '';
    final stem = name.substring(0, name.length - extension.length);
    var bytes = 0, end = 0;
    for (final rune in stem.runes) {
      bytes += rune <= 0x7f ? 1 : (rune <= 0x7ff ? 2 : (rune <= 0xffff ? 3 : 4));
      if (bytes > 240) break;
      end += rune > 0xffff ? 2 : 1;
    }
    final truncated = stem.substring(0, end).replaceFirst(RegExp(r'[.\s]+$'), '');
    return '${truncated.isEmpty ? 'book' : truncated}$extension';
  }

  /// 与 [ImageStore] 保持一致的规范 URL 磁盘文件名计算（双 32 位 FNV-1a）。
  static String _imageCacheFileName(String normUrl) {
    final bytes = utf8.encode(normUrl);
    String hash(int seed) {
      var h = seed;
      for (final b in bytes) {
        h = ((h ^ b) * 0x01000193) & 0xFFFFFFFF;
      }
      return h.toRadixString(16).padLeft(8, '0');
    }

    return hash(0x811c9dc5) + hash(0x9747b28c);
  }

  static String _normImageUrl(String rawUrl) => splitCrop(rawUrl).url.replaceFirst('http://', 'https://');

  /// 纯插图章必须有可显示内容。在主 isolate 用原生解码器验证首帧，磁盘图片不进入 Dart 字节缓存。
  /// SVG 由 EPUB 阅读器渲染，使用与打包时相同的文档检查。
  static Future<bool> _decodable({File? file, Uint8List? bytes}) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      buffer = file == null ? await ui.ImmutableBuffer.fromUint8List(bytes!) : await ui.ImmutableBuffer.fromFilePath(file.path);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      if (descriptor.width <= 0 || descriptor.height <= 0 || descriptor.width * descriptor.height > 64 << 20) return false;
      codec = await descriptor.instantiateCodec(targetWidth: 1, targetHeight: 1);
      (await codec.getNextFrame()).image.dispose();
      return true;
    } catch (_) {
      return (file == null ? epubImageFormat(bytes!) : detectImageFormatFromFile(file))?.ext == '.svg';
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  static Future<bool> _usableBytes(Uint8List? bytes, {bool illustrationOnly = false}) async {
    if (bytes == null || epubImageFormat(bytes, illustrationOnly: illustrationOnly) == null) return false;
    return !illustrationOnly || await _decodable(bytes: bytes);
  }

  /// 优先传磁盘路径；缺失或损坏时尝试内存缓存，不触发联网。
  static Future<({String? path, Uint8List? bytes})?> _resolveCachedImage(
    ImageStore imageStore,
    Directory? imgCacheDir,
    String rawUrl, {
    bool illustrationOnly = false,
  }) async {
    if (rawUrl.isEmpty) return null;
    final norm = _normImageUrl(rawUrl);
    if (!kIsWeb && imgCacheDir != null) {
      final file = File(p.join(imgCacheDir.path, _imageCacheFileName(norm)));
      final stat = await file.stat();
      if (stat.type == FileSystemEntityType.file && stat.size > 0 && (!illustrationOnly || await _decodable(file: file))) {
        return (path: file.path, bytes: null);
      }
    }
    final mem = imageStore.peek(norm);
    if (await _usableBytes(mem, illustrationOnly: illustrationOnly)) {
      return (path: null, bytes: mem);
    }
    if (imageStore.runtimeType != ImageStore) {
      final fallback = await imageStore.cached(rawUrl);
      if (await _usableBytes(fallback, illustrationOnly: illustrationOnly)) {
        return (path: null, bytes: fallback);
      }
    }
    return null;
  }

  /// 原生端边读边写，主 Isolate 只保留目录和当前请求的章节，后台 Isolate 编码输出文件。
  static Future<ExportFileResult> buildToFile({
    required String aid,
    required NovelPage novel,
    required ExportFormat format,
    required ImageStore imageStore,
    String? outputPath,
    String? coverUrl,
    Set<String>? onlyCids,
    void Function(String stage, double? progress)? onProgress,
  }) async {
    final shownTitle = LibraryStore.shown(aid, novel.detail.title);
    final volumes = <({String title, List<CatChapter> chapters})>[];
    for (final volume in novel.catalogue) {
      final chapters = volume.chapters.where((c) => (onlyCids == null || onlyCids.contains(c.cid)) && ChapterCache.has(aid, c.cid)).toList();
      if (chapters.isNotEmpty) volumes.add((title: volume.title, chapters: chapters));
    }
    final total = volumes.fold<int>(0, (sum, v) => sum + v.chapters.length);
    if (total == 0) {
      throw const FormatException('所选范围内没有可导出的已缓存章节');
    }

    onProgress?.call('正在准备封面…', 0);
    final Directory? imgCacheDir = (!kIsWeb && format == ExportFormat.epub)
        ? Directory(p.join((await getApplicationSupportDirectory()).path, 'imgcache'))
        : null;

    String? coverPath;
    Uint8List? coverBytes;
    if (format == ExportFormat.epub) {
      for (final candidate in [?coverUrl, novel.detail.imgUrl]) {
        if (candidate.isEmpty) continue;
        final resolved = await _resolveCachedImage(imageStore, imgCacheDir, candidate);
        if (resolved != null) {
          coverPath = resolved.path;
          coverBytes = resolved.bytes;
          break;
        }
      }
    }

    var collected = 0;
    final progressClock = Stopwatch()..start();
    var lastProgressMs = -100;
    final requests = ReceivePort();
    requests.listen((message) async {
      final (vi, ci, reply) = message as (int, int, SendPort);
      try {
        final chapter = volumes[vi].chapters[ci];
        final content = await _readChapter(aid, chapter);
        if (content == null) {
          reply.send((_chapterLabel(volumes[vi].title, chapter),));
          return;
        }
        final images = <EpubImageFile>[];
        final illustrationOnly = content.text.trim().isEmpty;
        if (format == ExportFormat.epub) {
          for (var i = 0; i < content.images.length; i++) {
            final resolved = await _resolveCachedImage(imageStore, imgCacheDir, content.images[i], illustrationOnly: illustrationOnly);
            if (resolved != null) images.add(EpubImageFile(name: 'img_$i', path: resolved.path, bytes: resolved.bytes));
          }
        }
        if (format == ExportFormat.epub && illustrationOnly && images.isEmpty) {
          reply.send((_chapterLabel(volumes[vi].title, chapter),));
          return;
        }
        collected++;
        final nowMs = progressClock.elapsedMilliseconds;
        if (collected == 1 || collected == total || nowMs - lastProgressMs >= 100) {
          lastProgressMs = nowMs;
          onProgress?.call('正在收集章节 $collected / $total…', collected / total);
        }
        reply.send(EpubChapterData(title: chapter.title, text: content.text, imageFiles: images));
      } catch (error) {
        reply.send(error is FormatException ? error.message : error.toString());
      }
    });
    final ext = format == ExportFormat.epub ? 'epub' : 'txt';
    final mime = format == ExportFormat.epub ? 'application/epub+zip' : 'text/plain';
    final fileName = '${sanitizeFileName(shownTitle)}.$ext';
    try {
      final targetPath = outputPath ?? await exportTempPath((await getTemporaryDirectory()).path, fileName);
      final imageCount = await compute(
        _encodeToFileInIsolate,
        (
          format: format,
          outputPath: targetPath,
          title: shownTitle,
          author: novel.detail.author == '未知作者' ? '' : novel.detail.author,
          description: novel.detail.introduce,
          coverPath: coverPath,
          coverBytes: coverBytes,
          directory: [for (final v in volumes) (title: v.title, count: v.chapters.length)],
          requests: requests.sendPort,
        ),
      );
      onProgress?.call('正在准备导出…', 1.0);

      return (
        filePath: targetPath,
        fileName: fileName,
        mimeType: mime,
        chapterCount: collected,
        imageCount: imageCount,
      );
    } finally {
      requests.close();
    }
  }

  /// 收集已缓存章节与本地图片，在独立 isolate 中编码生成 EPUB / TXT 字节（原生端复用流式文件生成避免内存峰值）。
  static Future<ExportResult> buildBytes({
    required String aid,
    required NovelPage novel,
    required ExportFormat format,
    required ImageStore imageStore,
    String? coverUrl,
    Set<String>? onlyCids,
    void Function(String stage, double? progress)? onProgress,
  }) async {
    if (!kIsWeb) {
      final ext = format == ExportFormat.epub ? 'epub' : 'txt';
      final dir = await Directory.systemTemp.createTemp('ark_export_');
      final tmpPath = p.join(dir.path, 'book.$ext');
      try {
        final built = await buildToFile(
          aid: aid,
          novel: novel,
          format: format,
          imageStore: imageStore,
          outputPath: tmpPath,
          coverUrl: coverUrl,
          onlyCids: onlyCids,
          onProgress: onProgress,
        );
        final bytes = await File(built.filePath).readAsBytes();
        return (
          bytes: bytes,
          fileName: built.fileName,
          mimeType: built.mimeType,
          chapterCount: built.chapterCount,
          imageCount: built.imageCount,
        );
      } finally {
        await dir.delete(recursive: true);
      }
    }

    final shownTitle = LibraryStore.shown(aid, novel.detail.title);
    final selected = {
      for (final v in novel.catalogue)
        for (final c in v.chapters)
          if ((onlyCids == null || onlyCids.contains(c.cid)) && ChapterCache.has(aid, c.cid)) c,
    };
    final total = selected.length;
    final missing = <String>[];
    if (total == 0) {
      throw const FormatException('所选范围内没有可导出的已缓存章节');
    }

    onProgress?.call('正在准备封面…', 0);
    Uint8List? coverBytes;
    if (format == ExportFormat.epub) {
      for (final candidate in [?coverUrl, novel.detail.imgUrl]) {
        if (candidate.isEmpty) continue;
        final b = await imageStore.cached(candidate);
        if (await _usableBytes(b)) {
          coverBytes = b;
          break;
        }
      }
    }

    final volumes = <EpubVolumeData>[];
    var collected = 0;
    var imageCount = 0;
    final progressClock = Stopwatch()..start();
    var lastProgressMs = -100;

    for (final v in novel.catalogue) {
      final chList = <EpubChapterData>[];
      for (final c in v.chapters) {
        if (!selected.contains(c)) continue;
        final content = await _readChapter(aid, c);
        if (content == null) {
          missing.add(_chapterLabel(v.title, c));
          continue;
        }

        final images = <({String name, Uint8List bytes})>[];
        if (format == ExportFormat.epub && content.images.isNotEmpty) {
          for (var i = 0; i < content.images.length; i++) {
            final url = content.images[i];
            final b = await imageStore.cached(url);
            if (b != null && await _usableBytes(b, illustrationOnly: content.text.trim().isEmpty)) {
              images.add((name: 'img_$i', bytes: b));
              imageCount++;
            }
          }
        }

        if (format == ExportFormat.epub && content.text.trim().isEmpty && images.isEmpty) {
          missing.add(_chapterLabel(v.title, c));
          continue;
        }
        chList.add(EpubChapterData(title: c.title, text: content.text, images: images));
        collected++;
        final nowMs = progressClock.elapsedMilliseconds;
        if (collected == 1 || collected == total || nowMs - lastProgressMs >= 100) {
          lastProgressMs = nowMs;
          onProgress?.call('正在收集章节 $collected / $total…', (collected / total) * 0.75);
        }
      }
      if (chList.isNotEmpty) {
        volumes.add(EpubVolumeData(title: v.title, chapters: chList));
      }
    }

    if (missing.isNotEmpty) throw FormatException(_missingChapters(missing));

    onProgress?.call(format == ExportFormat.epub ? '正在打包 EPUB 文件…' : '正在生成 TXT 文件…', 0.85);
    final bytes = await compute(
      _encodeInIsolate,
      (
        format: format,
        title: shownTitle,
        author: novel.detail.author == '未知作者' ? '' : novel.detail.author,
        description: novel.detail.introduce,
        coverBytes: coverBytes,
        volumes: volumes,
      ),
    );
    onProgress?.call('正在准备导出…', 1.0);

    final ext = format == ExportFormat.epub ? 'epub' : 'txt';
    final mime = format == ExportFormat.epub ? 'application/epub+zip' : 'text/plain';
    return (
      bytes: bytes,
      fileName: '${sanitizeFileName(shownTitle)}.$ext',
      mimeType: mime,
      chapterCount: collected,
      imageCount: imageCount,
    );
  }
}

/// 弹出导出配置对话框（格式 + 范围），异步构建并保存/分享文件。
Future<void> showExportBookDialog(
  BuildContext context,
  WidgetRef ref, {
  required String aid,
  required NovelPage novel,
  Set<String>? selectedCids,
}) async {
  if (kIsWeb) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('网页预览不支持导出文件')));
    return;
  }

  final totalCached = ExportBook.availableCount(aid, novel.catalogue);
  if (totalCached == 0) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('还没有已缓存章节，请先缓存后再导出')));
    return;
  }

  final selectedCached = selectedCids == null || selectedCids.isEmpty ? 0 : ExportBook.availableCount(aid, novel.catalogue, onlyCids: selectedCids);
  final volCachedCounts = [for (final v in novel.catalogue) ExportBook.availableCount(aid, [v])];
  final exportableVols = [
    for (var i = 0; i < novel.catalogue.length; i++)
      if (volCachedCounts[i] > 0) (index: i, vol: novel.catalogue[i], count: volCachedCounts[i]),
  ];

  var format = ExportFormat.epub;
  // scope: 0 = 全部已缓存, 1 = 仅已选章节, 2 = 按卷选择
  var scope = selectedCached > 0 ? 1 : 0;
  final pickedVols = <int>{for (final v in exportableVols) v.index};

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) {
        final theme = Theme.of(ctx);
        final canConfirm = scope != 2 || pickedVols.isNotEmpty;
        return AlertDialog(
          title: const Text('导出书籍'),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('导出格式', style: theme.textTheme.labelLarge),
                  const SizedBox(height: 8),
                  SegmentedButton<ExportFormat>(
                    segments: const [
                      ButtonSegment(value: ExportFormat.epub, icon: Icon(Icons.menu_book_outlined, size: 18), label: Text('EPUB')),
                      ButtonSegment(value: ExportFormat.txt, icon: Icon(Icons.description_outlined, size: 18), label: Text('TXT')),
                    ],
                    selected: {format},
                    onSelectionChanged: (s) => setState(() => format = s.first),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    format == ExportFormat.epub ? '包含封面、卷/章两级目录与本地已缓存插图' : '纯文本 UTF-8，按卷和章节整齐排版',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 16),
                  Text('导出范围', style: theme.textTheme.labelLarge),
                  const SizedBox(height: 4),
                  RadioGroup<int>(
                    groupValue: scope,
                    onChanged: (v) {
                      if (v != null) setState(() => scope = v);
                    },
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (selectedCached > 0)
                          RadioListTile<int>(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            value: 1,
                            title: Text('已选中的已缓存章节（$selectedCached 章）'),
                          ),
                        RadioListTile<int>(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          value: 0,
                          title: Text('全部已缓存章节（$totalCached 章）'),
                        ),
                        if (exportableVols.length > 1)
                          RadioListTile<int>(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            value: 2,
                            title: Text('按卷选择（已选 ${pickedVols.length}/${exportableVols.length} 卷）'),
                          ),
                      ],
                    ),
                  ),
                  if (scope == 2 && exportableVols.length > 1)
                    ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: math.min(200.0, exportableVols.length * 64.0)),
                      child: ListView.builder(
                        itemCount: exportableVols.length,
                        itemBuilder: (_, idx) {
                          final v = exportableVols[idx];
                          return CheckboxListTile(
                            dense: true,
                            contentPadding: const EdgeInsets.only(left: 12),
                            controlAffinity: ListTileControlAffinity.leading,
                            value: pickedVols.contains(v.index),
                            onChanged: (checked) => setState(() => checked == true ? pickedVols.add(v.index) : pickedVols.remove(v.index)),
                            title: Text(v.vol.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text('${v.count} 章'),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: canConfirm ? () => Navigator.pop(ctx, true) : null, child: const Text('开始导出')),
          ],
        );
      },
    ),
  );
  if (confirmed != true || !context.mounted) return;

  Set<String>? targetCids;
  if (scope == 1 && selectedCids != null) {
    targetCids = selectedCids;
  } else if (scope == 2) {
    targetCids = {
      for (final idx in pickedVols)
        for (final c in novel.catalogue[idx].chapters) c.cid,
    };
  }

  final progress = ValueNotifier<({String stage, double? value})>((stage: '正在准备导出…', value: null));
  final rootNav = Navigator.of(context, rootNavigator: true);
  Route<void>? dialogRoute;
  var dialogOpen = true;
  final dialogFuture = showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) {
      dialogRoute = ModalRoute.of(ctx);
      return PopScope(
        canPop: false,
        child: ValueListenableBuilder<({String stage, double? value})>(
          valueListenable: progress,
          builder: (ctx, p, _) => AlertDialog(
            title: Text(format == ExportFormat.epub ? '正在生成 EPUB' : '正在生成 TXT'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(value: p.value),
                const SizedBox(height: 12),
                Text(p.stage),
              ],
            ),
          ),
        ),
      );
    },
  );
  unawaited(
    dialogFuture.whenComplete(() {
      dialogOpen = false;
      progress.dispose();
    }),
  );

  ExportFileResult? built;
  Object? error;
  try {
    final cover = ref.read(volumeCoverQueueProvider).bookCover(aid, novel.detail.imgUrl);
    built = await ExportBook.buildToFile(
      aid: aid,
      novel: novel,
      format: format,
      imageStore: ref.read(imageStoreProvider),
      coverUrl: cover,
      onlyCids: targetCids,
      onProgress: (stage, value) {
        if (dialogOpen) progress.value = (stage: stage, value: value);
      },
    );
  } catch (e) {
    error = e;
  } finally {
    if (dialogOpen) {
      final route = dialogRoute;
      if (route != null) {
        if (route.isActive) {
          if (route.isCurrent) {
            rootNav.pop();
          } else {
            rootNav.removeRoute(route);
          }
        }
      } else if (rootNav.mounted) {
        rootNav.pop();
      }
    }
  }

  if (!context.mounted) {
    if (built != null) unawaited(_deleteQuietly(built.filePath));
    return;
  }
  if (error != null || built == null) {
    final detail = error is FormatException ? error.message : '$error';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('导出失败：$detail')));
    return;
  }

  try {
    final desktop = !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);
    if (desktop) {
      Uri? target;
      try {
        target = await _pickExportTarget(context, built.fileName);
      } on FormatException {
        rethrow;
      } catch (_) {
        await SharePlus.instance.share(ShareParams(files: [XFile(built.filePath, mimeType: built.mimeType)], title: built.fileName));
        return;
      }
      if (target == null) {
        await _deleteQuietly(built.filePath);
        return;
      }
      final path = target.toFilePath();
      if (!p.equals(path, built.filePath)) {
        await saveExportStream(File(built.filePath).openRead(), target);
        await _deleteQuietly(built.filePath);
      }
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已导出 ${built.chapterCount} 章到 $path')));
      return;
    }
    await SharePlus.instance.share(ShareParams(files: [XFile(built.filePath, mimeType: built.mimeType)], title: built.fileName));
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存或分享文件失败：$e')));
    }
  }
}
