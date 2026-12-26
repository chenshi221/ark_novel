import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'image_cache.dart' show isValidImageBytes;

const _avatarMaxSide = 512;
const avatarMaxBytes = 8 << 20;
const avatarSourceMaxBytes = 32 << 20;

/// 同一个文件句柄检查长度并限量读取，避免检查后文件被换成更大的原图。
Future<Uint8List?> readAvatarSource(File file) async {
  try {
    final source = await file.open();
    try {
      final size = await source.length();
      if (size <= 0 || size > avatarSourceMaxBytes) return null;
      final bytes = await source.read(size);
      return bytes.length == size ? bytes : null;
    } finally {
      await source.close();
    }
  } on FileSystemException {
    return null;
  }
}

/// 选图时压缩大图。恢复、同步时保留可直接使用的原始字节，旧版大照片、BMP 等统一转为小 PNG。
/// 所有路径都先限制尺寸并实际解码首帧，失败时禁止回退到未校验的原图。
Future<({Uint8List bytes, String ext})?> resizeAvatarBytes(Uint8List raw, {bool resize = true}) async {
  if (raw.isEmpty || raw.length > avatarSourceMaxBytes) return null;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? desc;
  ui.Codec? codec;
  ui.Image? image;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(raw);
    desc = await ui.ImageDescriptor.encoded(buffer);
    final w = desc.width;
    final h = desc.height;
    if (w <= 0 || h <= 0 || w > 16384 || h > 16384 || w * h > 32 << 20) return null;
    final longest = math.max(w, h);
    final scale = longest > _avatarMaxSide ? _avatarMaxSide / longest : 1.0;
    final dstW = math.max(1, (w * scale).round());
    final dstH = math.max(1, (h * scale).round());
    codec = await desc.instantiateCodec(targetWidth: dstW, targetHeight: dstH);
    image = (await codec.getNextFrame()).image;
    final compatible = raw.length <= avatarMaxBytes && isValidImageBytes(raw);
    if (compatible && (!resize || scale == 1 && raw.length <= 256 << 10)) {
      final ext = switch (raw.first) {0xff => '.jpg', 0x89 => '.png', 0x47 => '.gif', _ => '.webp'};
      return (bytes: raw, ext: ext);
    }
    if (compatible && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS)) {
      try {
        final mobile = Platform.isAndroid || Platform.isIOS;
        final out = await FlutterImageCompress.compressWithList(
          raw,
          minWidth: dstW,
          minHeight: dstH,
          quality: 88,
          format: mobile ? CompressFormat.webp : CompressFormat.jpeg,
        );
        if (out.length <= avatarMaxBytes && isValidImageBytes(out)) {
          final checked = await resizeAvatarBytes(out, resize: false);
          if (checked != null) return checked;
        }
      } catch (_) {}
    }
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null || data.lengthInBytes > avatarMaxBytes) return null;
    final png = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    return isValidImageBytes(png) ? (bytes: png, ext: '.png') : null;
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
    desc?.dispose();
    buffer?.dispose();
  }
}

/// 自己选的头像：只保存在本机（wenku8 的头像要在网站上改，这里不改网站上的）。
class _AvatarController extends Notifier<String?> {
  @override
  String? build() => Hive.box('session').get('avatar') as String?;

  Future<void> pick() async {
    final file = await FilePicker.pickFile(type: FileType.image);
    final src = file?.path;
    if (src == null) return;
    final box = Hive.box('session');
    final old = box.get('avatar') as String?;
    File? pending;
    try {
      final raw = await readAvatarSource(File(src));
      if (raw == null) return;
      final resized = await resizeAvatarBytes(raw);
      if (resized == null) return;
      final dir = Directory(p.join((await getApplicationSupportDirectory()).path, 'avatar'));
      await dir.create(recursive: true);
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final dest = File(p.join(dir.path, 'avatar_$stamp${resized.ext}'));
      pending = await dest.create(exclusive: true);
      await dest.writeAsBytes(resized.bytes, flush: true);
      if (!ref.mounted || box.get('avatar') != old) return;
      await box.putAll({'avatar': dest.path, 'avatar:ts': DateTime.now().millisecondsSinceEpoch});
      pending = null;
      if (ref.mounted && box.get('avatar') == dest.path) state = dest.path;
      await _deleteOld(box, old, dir: dir);
    } catch (_) {
      // 选择失败时保留原头像。提交后的旧文件清理失败不影响新头像。
    } finally {
      if (pending != null) {
        try {
          await pending.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> clear() async {
    final box = Hive.box('session');
    final old = box.get('avatar') as String?;
    await box.delete('avatar');
    try {
      if (box.get('avatar') == null) {
        if (ref.mounted) state = null;
        await box.put('avatar:ts', DateTime.now().millisecondsSinceEpoch);
      }
    } finally {
      await _deleteOld(box, old);
    }
  }

  Future<void> _deleteOld(Box box, String? old, {Directory? dir}) async {
    if (old == null) return;
    try {
      dir ??= Directory(p.join((await getApplicationSupportDirectory()).path, 'avatar'));
      if (!p.equals(p.dirname(old), dir.path) || await FileSystemEntity.type(dir.path, followLinks: false) != FileSystemEntityType.directory) return;
      final file = File(p.join(dir.path, p.basename(old)));
      if (await FileSystemEntity.type(file.path, followLinks: false) != FileSystemEntityType.file || !box.isOpen) return;
      final current = box.get('avatar') as String?;
      if (current == null || !p.equals(current, file.path)) await file.delete();
    } on FileSystemException {
      // 文件可能已被另一次更换清理，配置已提交。
    }
  }
}

final avatarProvider = NotifierProvider<_AvatarController, String?>(_AvatarController.new);
