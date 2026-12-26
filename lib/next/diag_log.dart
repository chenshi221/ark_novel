import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;

/// 内存环形脱敏诊断日志：最多保留最近 200 条记录，严格剔除 Cookie、密码、令牌和本机用户名路径，
/// 供启动失败页与同步诊断面板复制反馈问题。
class DiagLog {
  DiagLog._();

  static const maxEntries = 200;
  static final _entries = Queue<String>();

  static List<String> get entries => List<String>.unmodifiable(_entries);

  static void clear() => _entries.clear();

  static void info(String tag, String message) {
    _append('I', tag, sanitizeDiagnosticText(message));
  }

  static void record(String source, Object error, [StackTrace? st]) {
    final detail = _describe(error);
    _append('E', source, st == null ? detail : '$detail\n${sanitizeDiagnosticText(_trimStack(st))}');
  }

  static void _append(String level, String tag, String body) {
    final now = DateTime.now().toIso8601String();
    _entries.addLast('[$now] [$level/${sanitizeDiagnosticText(tag)}] $body');
    while (_entries.length > maxEntries) {
      _entries.removeFirst();
    }
  }

  static String _trimStack(StackTrace st) {
    final lines = st.toString().trimRight().split('\n');
    return lines.take(8).join('\n');
  }

  /// 导出可安全分享的脱敏诊断文本。
  static String dump({Object? extraError, Map<String, Object?>? meta}) {
    final buf = StringBuffer()
      ..writeln('Ark Novel Diagnostic Report')
      ..writeln('Platform: ${kIsWeb ? 'web' : defaultTargetPlatform.name}')
      ..writeln('Time: ${DateTime.now().toIso8601String()}');
    if (meta != null && meta.isNotEmpty) {
      for (final e in meta.entries) {
        final value = _secretKey.hasMatch(e.key) ? '[REDACTED]' : _describe(e.value ?? '');
        buf.writeln('${sanitizeDiagnosticText(e.key)}: $value');
      }
    }
    if (extraError != null) {
      buf
        ..writeln('')
        ..writeln('Error:')
        ..writeln(_describe(extraError));
    }
    if (_entries.isNotEmpty) {
      buf
        ..writeln('')
        ..writeln('Recent Logs (${_entries.length}):');
      for (final line in _entries) {
        buf.writeln(line);
      }
    }
    return buf.toString().trimRight();
  }
}

final _reUrlCreds = RegExp(r'(https?://)([^/\s:@]+):([^/\s@]+)@', caseSensitive: false);
const _secretNames = r'jieqi\w*|cf_clearance|__cf_bm|PHPSESSID|(?:set[-_]?)?cookies?|authorization|savedPass|sync:pass|pass(?:word|wd)?|'
    r'(?:access|refresh|id|auth)?[-_]?token|api[-_]?key|secret|session[-_]?id|webdav[-_]?pass(?:word)?';
final _secretKey = RegExp(_secretNames, caseSensitive: false);
final _escapedObject = RegExp(r'\{\s*\\"');
final _escapedQuote = RegExp(r'\\(["\\])');
final _mapSecret = RegExp(
  '''(?:[,{]\\s*(?:$_secretNames)\\s*:|["'](?:$_secretNames)["']\\s*[:=])\\s*''',
  caseSensitive: false,
);
final _bareMapValue = RegExp(r'[^,}\]\r\n]*');
final _reCookieHeader = RegExp(r'\b((?:set-)?cookie)[ \t]*[:=][ \t]*[^\r\n]*(?:\r?\n[ \t]+[^\r\n]*)*', caseSensitive: false);
final _reAuthHeader = RegExp(r'(authorization\s*[:=]\s*)(?:basic|bearer)\s+[^\s,;]+', caseSensitive: false);
final _reCookiePair = RegExp(
  '\\b($_secretNames)\\s*[:=]\\s*' r'''(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s;,&"}]+)''',
  caseSensitive: false,
);
final _reMacHome = RegExp(r'/Users/[^/\s]+');
final _reLinuxHome = RegExp(r'/home/[^/\s]+');
final _reWinHome = RegExp(r'[A-Za-z]:\\Users\\[^\\\s]+');

String _describe(Object value) => value is Map || value is Iterable ? jsonEncode(_sanitizeValue(value, 0)) : sanitizeDiagnosticText('$value');

Object? _sanitizeValue(Object? value, int depth) {
  // 日志中可能出现循环引用，不能为记录原始异常再抛一次异常。
  if (depth > 24) return '[REDACTED]';
  if (value is Map) {
    return {
      for (final e in value.entries)
        _sanitizePlain('${e.key}'): _secretKey.hasMatch('${e.key}') ? '[REDACTED]' : _sanitizeValue(e.value, depth + 1),
    };
  }
  if (value is Iterable) return [for (final item in value) _sanitizeValue(item, depth + 1)];
  if (value == null || value is bool || (value is num && value.isFinite)) return value;
  return _sanitizeText('$value', depth + 1);
}

/// 保留异常前缀及 JSON 外的诊断文本。按引号和括号匹配整段，避免遇到数组里的逗号提前截断。
String _sanitizeText(String input, int depth) {
  if (depth > 24) return '[REDACTED]';
  if (!input.contains('{') && !input.contains('[')) return _sanitizePlain(input);
  // 部分原生异常先把整个 JSON 对象转义成字符串，再嵌入消息。
  if (_escapedObject.hasMatch(input) && !input.contains(RegExp(r'\{\s*"'))) {
    input = input.replaceAllMapped(_escapedQuote, (m) => m[1]!);
  }
  final out = StringBuffer();
  var start = 0, level = 0, written = 0;
  var quoted = false;
  for (var i = 0; i < input.length; i++) {
    final ch = input[i];
    if (quoted) {
      if (ch == '\\') {
        i++;
      } else if (ch == '"') {
        quoted = false;
      }
    } else if (level > 0 && ch == '"') {
      quoted = true;
    } else if (ch == '{' || ch == '[') {
      if (level++ == 0) start = i;
    } else if (level > 0 && (ch == '}' || ch == ']') && --level == 0) {
      final Object? decoded;
      try {
        decoded = jsonDecode(input.substring(start, i + 1));
      } on FormatException {
        continue;
      }
      out
        ..write(input.substring(written, start))
        ..write(jsonEncode(_sanitizeValue(decoded, depth + 1)));
      written = i + 1;
    }
  }
  out.write(input.substring(written));
  return _sanitizePlain(out.toString());
}

/// 对诊断文本执行严格脱敏，确保不会泄露文库 Cookie、WebDAV 密码、鉴权头或本机用户名。
String sanitizeDiagnosticText(String input) => _sanitizeText(input, 0);

// Dart Map 和混合格式的异常文本不一定能解码成 JSON。先跳过完整的引号值或容器，
// 只有裸值才用逗号等分隔符截断。遇到未闭合的引号或容器，遮盖到文本末尾。
int _mapValueEnd(String input, int start) {
  if (start == input.length) return start;
  final first = input[start];
  if (first != '"' && first != "'" && first != '[' && first != '{') return _bareMapValue.matchAsPrefix(input, start)!.end;
  String? quote;
  var depth = 0;
  for (var i = start; i < input.length; i++) {
    final ch = input[i];
    if (quote != null) {
      if (ch == '\\') {
        i++;
      } else if (ch == quote) {
        if (depth == 0) return i + 1;
        quote = null;
      }
    } else if (ch == '"' || ch == "'") {
      quote = ch;
    } else if (ch == '{' || ch == '[') {
      depth++;
    } else if ((ch == '}' || ch == ']') && --depth == 0) {
      return i + 1;
    }
  }
  return input.length;
}

String _redactMapSecrets(String input) {
  final out = StringBuffer();
  var written = 0;
  for (final key in _mapSecret.allMatches(input)) {
    if (key.start < written) continue;
    out
      ..write(input.substring(written, key.end))
      ..write('"[REDACTED]"');
    written = _mapValueEnd(input, key.end);
  }
  if (written == 0) return input;
  out.write(input.substring(written));
  return out.toString();
}

String _sanitizePlain(String input) {
  return _redactMapSecrets(input)
      .replaceAllMapped(_reUrlCreds, (m) => '${m[1]}***:***@')
      .replaceAllMapped(_reCookieHeader, (m) => '${m[1]}: [REDACTED]')
      .replaceAllMapped(_reAuthHeader, (m) => '${m[1]}[REDACTED]')
      .replaceAllMapped(_reCookiePair, (m) => '${m[1]}=[REDACTED]')
      .replaceAll(_reMacHome, '/Users/<redacted>')
      .replaceAll(_reLinuxHome, '/home/<redacted>')
      .replaceAll(_reWinHome, r'<drive>:\Users\<redacted>');
}
