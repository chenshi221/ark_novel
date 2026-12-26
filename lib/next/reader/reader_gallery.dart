import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/cat_volume.dart';
import '../cache.dart';
import '../session.dart' show friendlyError;
import '../text.dart';
import '../volumes.dart';
import '../widgets.dart';
import 'reader_body.dart';
import 'reader_image_viewer.dart';
import 'reader_page.dart' show chapterProvider;

typedef GallerySource = ({String cid, int imageIndex, int offset});
typedef _Picture = ({String cid, int index, String url});

class ReaderGallery extends ConsumerStatefulWidget {
  const ReaderGallery({super.key, required this.aid, required this.volumes, required this.currentCid, this.readCachedImages = ChapterCache.cachedImages});

  final String aid;
  final List<CatVolume> volumes;
  final String currentCid;
  final Future<List<String>?> Function(String aid, String cid) readCachedImages;

  @override
  ConsumerState<ReaderGallery> createState() => _ReaderGalleryState();
}

class _ReaderGalleryState extends ConsumerState<ReaderGallery> {
  final _images = <String, List<String>>{};
  final _locked = <String>{};
  final _loading = <String>{};
  final _preview = ScrollController(keepScrollOffset: false);
  ScrollController? _scroll;
  bool _complete = false;
  late final _current = widget.volumes.firstWhere((v) => v.chapters.any((c) => c.cid == widget.currentCid), orElse: () => widget.volumes.first);
  late final _snapshot = _readCache();

  Future<void> _readCache() async {
    if (widget.volumes.isEmpty) return;
    await _readVolumes([_current]);
    if (!mounted) return;
    if (widget.volumes.length == 1) {
      _complete = true;
    } else {
      unawaited(_readRemaining());
    }
  }

  Future<void> _readRemaining() async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    await _readVolumes(widget.volumes.where((v) => v != _current));
    if (mounted) setState(() => _complete = true);
  }

  Future<void> _readVolumes(Iterable<CatVolume> volumes) async {
    final chapters = volumes.expand((volume) => volume.chapters).iterator;
    Future<void> worker() async {
      while (mounted && chapters.moveNext()) {
        final cid = chapters.current.cid;
        try {
          final provider = chapterProvider((widget.aid, cid));
          final memory = ref.exists(provider) ? ref.read(provider).value : null;
          if (memory != null) {
            _remember(cid, memory);
          } else {
            final images = await widget.readCachedImages(widget.aid, cid);
            // 在这里展开懒转换列表，让损坏条目只影响本章，插图章仍可手动加载。
            if (mounted && images != null) _images.putIfAbsent(cid, () => List<String>.of(images));
          }
        } catch (_) {
          continue;
        }
      }
    }
    await Future.wait(List.generate(4, (_) => worker()));
  }

  void _remember(String cid, Chapter chapter) {
    // 在预读和手动加载各自的 try 内展开 cast 列表，避免坏条目进入整卷的布局阶段。
    _images[cid] = List<String>.of(chapter.images);
    if (chapter.locked) {
      _locked.add(cid);
    } else {
      _locked.remove(cid);
    }
  }

  Future<Chapter> _chapter(String cid) async {
    final provider = chapterProvider((widget.aid, cid));
    if (ref.exists(provider) && ref.read(provider).hasError) ref.invalidate(provider);
    final subscription = ref.listenManual(provider.future, (_, _) {});
    try {
      return await subscription.read();
    } finally {
      subscription.close();
    }
  }

  Future<void> _load(String cid) async {
    if (!_loading.add(cid)) return;
    setState(() {});
    try {
      _remember(cid, await _chapter(cid));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(error))));
    } finally {
      if (mounted) setState(() => _loading.remove(cid));
    }
  }

  Future<void> _view(List<_Picture> pictures, int start) async {
    final selected = await showReaderImageViewer(context, urls: [for (final p in pictures) p.url], initialIndex: start, showSource: true);
    if (!mounted || selected == null) return;
    final p = pictures[selected];
    try {
      final chapter = await _chapter(p.cid);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (p.index >= chapter.images.length || chapter.images[p.index] != p.url) {
        setState(() => _remember(p.cid, chapter));
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('章节插图已更新，请重新选择')));
        return;
      }
      Navigator.pop<GallerySource>(context, (cid: p.cid, imageIndex: p.index, offset: chapter.text.length + 1 + p.index));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(error))));
    }
  }

  @override
  void dispose() {
    _preview.dispose();
    _scroll?.dispose();
    super.dispose();
  }

  Widget _thumbnail(List<_Picture> pictures, int index, double side) {
    return Semantics(
      button: true,
      label: hz(context, '插图 ${index + 1}'),
      child: GestureDetector(
        onTap: () => _view(pictures, index),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: SizedBox.square(
            dimension: side,
            child: ColoredBox(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: NetImage(pictures[index].url, decodeSize: Size.square(side), maxDecodeWidth: 384, error: const Icon(Icons.broken_image_outlined)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _wall(BuildContext context, BoxConstraints bounds) {
    const gap = 6.0, inset = 12.0;
    if (!bounds.maxWidth.isFinite || bounds.maxWidth <= 2 * (inset + gap)) return const SizedBox.shrink();
    final columns = bounds.maxWidth < 600 ? 3 : (bounds.maxWidth / 145).floor();
    final side = (bounds.maxWidth - 2 * inset - (columns - 1) * gap) / columns;
    final rows = <({double height, WidgetBuilder build})>[];
    double initialOffset = 0;
    for (final volume in _complete ? widget.volumes : [_current]) {
      if (_scroll == null && volume == _current) {
        initialOffset = rows.fold(0.0, (sum, row) => sum + row.height);
      }
      rows.add((height: 56, build: (_) => Align(alignment: Alignment.centerLeft,
          child: Text(volume.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleMedium))));
      final pictures = <_Picture>[
        for (final c in volume.chapters)
          for (final (index, url) in (_images[c.cid] ?? const <String>[]).indexed) (cid: c.cid, index: index, url: url),
      ];
      for (var first = 0; first < pictures.length; first += columns) {
        final start = first;
        rows.add((height: side + gap, build: (_) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (var i = start; i < math.min(start + columns, pictures.length); i++) ...[
            if (i > start) const SizedBox(width: gap),
            _thumbnail(pictures, i, side),
          ],
        ])));
      }
      final missing = volume.chapters.where((c) => isIllustration(c.title) && !_images.containsKey(c.cid)).toList();
      for (final c in missing) {
        rows.add((height: 54, build: (_) => Card(child: InkWell(
          onTap: _loading.contains(c.cid) ? null : () => _load(c.cid),
          child: Center(child: Text(_loading.contains(c.cid) ? '正在加载插图…' : '本卷插图未缓存，点击加载')),
        ))));
      }
      if (volume.chapters.any((c) => _locked.contains(c.cid))) {
        rows.add((height: 44, build: (_) => const Align(alignment: Alignment.centerLeft, child: Text('章节受限'))));
      } else if (pictures.isEmpty && missing.isEmpty) {
        rows.add((height: 44, build: (_) => const Align(alignment: Alignment.centerLeft, child: Text('暂无已缓存插图'))));
      }
    }
    // 其余卷补齐后，当前卷前面新增了行。加回用户已在当前卷滚动的距离。
    if (_complete) {
      _scroll ??= ScrollController(initialScrollOffset: initialOffset + (_preview.hasClients ? _preview.offset : 0));
    } else {
      rows.add((height: 44, build: (_) => const Center(child: Text('正在读取其他卷…'))));
    }
    return ListView.builder(
      key: ValueKey(_complete),
      controller: _complete ? _scroll : _preview,
      padding: const EdgeInsets.symmetric(horizontal: inset),
      scrollCacheExtent: const ScrollCacheExtent.pixels(0),
      itemCount: rows.length,
      itemExtentBuilder: (i, _) => i < rows.length ? rows[i].height : null,
      itemBuilder: (context, i) => rows[i].build(context),
    );
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.maybePop(context)},
    child: Focus(autofocus: true, child: Scaffold(
      appBar: AppBar(title: const Text('全书插图')),
      body: SafeArea(top: false, child: FutureBuilder<void>(
        future: _snapshot,
        builder: (context, snapshot) {
          if (snapshot.hasError) return Center(child: Text(friendlyError(snapshot.error!)));
          if (snapshot.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
          if (widget.volumes.isEmpty) return const Center(child: Text('暂无已缓存插图'));
          return LayoutBuilder(builder: _wall);
        },
      )),
    )),
  );
}
