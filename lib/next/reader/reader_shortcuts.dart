import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart' hide Text;

import '../text.dart';

Future<void> showReaderShortcuts(BuildContext context) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text('快捷键'),
    content: SingleChildScrollView(
      child: Text(
        '→、空格、PageDown　下一页\n'
        '←、Shift+空格、PageUp　上一页\n'
        '↓ / ↑　下一页 / 上一页（滚动模式上下滚动）\n'
        '] / [　下一章 / 上一章\n'
        '${defaultTargetPlatform == TargetPlatform.windows ? 'Ctrl+] / Ctrl+[、Alt+→ / Alt+←' : '⌘] / ⌘[、⌥→ / ⌥←（Alt+方向键）'}　前进 / 后退\n'
        'Esc　清除选区、关闭菜单或退出阅读器\n'
        '?（Shift+/）　阅读快捷键',
      ),
    ),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭'))],
  ),
);
