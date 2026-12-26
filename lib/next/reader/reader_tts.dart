import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier, VoidCallback, defaultTargetPlatform, kIsWeb, TargetPlatform, visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_tts/flutter_tts.dart';

import '../highlights.dart' show nearestTextOffset;
import '../settings.dart';
import 'paginator.dart';
import 'tts_notice.dart';

typedef TtsVoice = ({String name, String locale});

/// 定时停止状态。
class TtsSleepState {
  const TtsSleepState._({this.at, this.minutes, this.stopAtChapterEnd = false});

  const TtsSleepState.off() : this._();
  const TtsSleepState.chapterEnd() : this._(stopAtChapterEnd: true);
  const TtsSleepState.at(DateTime at, int minutes) : this._(at: at, minutes: minutes);

  final DateTime? at;
  final int? minutes;
  final bool stopAtChapterEnd;

  bool get enabled => stopAtChapterEnd || at != null;

  /// 对应定时选项芯片的值：0 关闭，-1 本章结束，>0 分钟数。
  int get optionValue => stopAtChapterEnd ? -1 : (at == null ? 0 : (minutes ?? 0));

  String get shortLabel => stopAtChapterEnd ? '章末' : (minutes == null ? '' : '${minutes}m');

  String get stopTimeText => at == null ? '' : '${at!.hour.toString().padLeft(2, '0')}:${at!.minute.toString().padLeft(2, '0')}';

  @override
  bool operator ==(Object other) => other is TtsSleepState && other.at == at && other.minutes == minutes && other.stopAtChapterEnd == stopAtChapterEnd;

  @override
  int get hashCode => Object.hash(at, minutes, stopAtChapterEnd);
}

/// 底层语音合成引擎抽象（便于单测注入假引擎）。
abstract interface class TtsEngine {
  void setCompletionHandler(void Function() handler);
  void setErrorHandler(void Function(dynamic message) handler);
  Future<void> setLanguage(String language);
  Future<void> setSpeechRate(double rate);
  Future<void> setPitch(double pitch);
  Future<void> setVoice(Map<String, String> voice);
  Future<void> speak(String text);
  Future<void> stop();
  Future<List<TtsVoice>> zhVoices();
}

/// 默认实现：封装 [FlutterTts]。
class FlutterTtsEngine implements TtsEngine {
  FlutterTtsEngine([FlutterTts? tts]) : _tts = tts ?? FlutterTts();

  final FlutterTts _tts;
  VoidCallback? _onComplete;
  int _utterance = 0;

  @override
  void setCompletionHandler(void Function() handler) => _onComplete = handler;

  @override
  void setErrorHandler(void Function(dynamic message) handler) => _tts.setErrorHandler(handler);

  @override
  Future<void> setLanguage(String language) => _check(_tts.setLanguage(language), '设置朗读语言');

  @override
  Future<void> setSpeechRate(double rate) => _check(_tts.setSpeechRate(rate), '设置语速');

  @override
  Future<void> setPitch(double pitch) => _check(_tts.setPitch(pitch), '设置音调');

  @override
  Future<void> setVoice(Map<String, String> voice) => _check(_tts.setVoice(voice), '设置音色');

  static Future<void> _check(Future<dynamic> result, String action) async {
    if (await result == 0) throw StateError('系统朗读引擎未能$action');
  }

  @override
  Future<void> speak(String text) async {
    // 插件只有一个回调槽，完成事件不带句子 ID。停止回执后还要等新句真正开始，才接收一次完成事件。
    final token = ++_utterance;
    final complete = _onComplete;
    var started = false, accepted = false;
    _tts.setStartHandler(() => started = true);
    _tts.setCompletionHandler(() {
      if (token != _utterance || !started || !accepted) return;
      _utterance++;
      complete?.call();
    });
    await _check(_tts.speak(text), '开始朗读');
    accepted = true;
  }

  @override
  Future<void> stop() {
    _utterance++;
    // 全局 MethodChannel 仍持有插件实例。先断开本句与阅读页的引用，再等待系统停止回执。
    _onComplete = null;
    _tts
      ..startHandler = null
      ..completionHandler = null
      ..errorHandler = null;
    return _check(_tts.stop(), '停止朗读');
  }

  @override
  Future<List<TtsVoice>> zhVoices() async {
    try {
      final voices = await _tts.getVoices as List?;
      return [
        for (final v in voices ?? const [])
          if (v is Map && '${v['locale']}'.toLowerCase().startsWith('zh')) (name: '${v['name']}', locale: '${v['locale']}'),
      ];
    } catch (_) {
      return const [];
    }
  }
}

/// 通知栏 / 锁屏媒体控制抽象（便于单测注入）。
abstract interface class TtsNoticePort {
  Future<void> show({
    required String book,
    required String chapter,
    String? cover,
    required bool playing,
    required VoidCallback onPlay,
    required VoidCallback onPause,
    required VoidCallback onStop,
    required VoidCallback onNext,
    required VoidCallback onPrev,
  });

  Future<void> hide();
  void clearCallbacks();
}

/// 默认实现：对接 [TtsNotice]。
class SystemTtsNoticePort implements TtsNoticePort {
  SystemTtsNoticePort({this.initialize = TtsNotice.get});
  final Future<TtsNotice?> Function() initialize;
  final Object _owner = Object();
  int _generation = -1;
  int _revision = 0;

  void begin() => _generation = TtsNotice.claim(_owner);

  @override
  Future<void> show({
    required String book,
    required String chapter,
    String? cover,
    required bool playing,
    required VoidCallback onPlay,
    required VoidCallback onPause,
    required VoidCallback onStop,
    required VoidCallback onNext,
    required VoidCallback onPrev,
  }) async {
    final generation = _generation;
    final revision = ++_revision;
    final n = await initialize();
    if (n == null || !TtsNotice.owns(_owner, generation) || revision != _revision) return;
    TtsNotice.bind(n);
    n
      ..onPlay = onPlay
      ..onPause = onPause
      ..onStop = onStop
      ..onNext = onNext
      ..onPrev = onPrev;
    n.show(book: book, chapter: chapter, cover: cover, playing: playing);
  }

  @override
  Future<void> hide() => TtsNotice.release(_owner, _generation);

  @override
  void clearCallbacks() {
    _revision++;
  }
}

/// 阅读器朗读状态机：管理按句切分与续读、暂停/继续状态同步、通知栏控制、定时停止、
/// 以及细粒度 [highlight] 通知（换句只局部刷新正文高亮，避免触发整页 `setState`）。
class ReaderTtsController {
  ReaderTtsController({
    this._engine,
    TtsEngine Function()? engineFactory,
    TtsNoticePort? notice,
    DateTime Function()? now,
    VoidCallback? requestNotificationPermission,
    this.readPrefs,
    this.resolveNoticeMeta,
    this.onSaveProgress,
    this.onAdvanceChapter,
    this.onError,
    this.onListeningChanged,
  }) : _engineFactory = engineFactory ?? FlutterTtsEngine.new,
       _notice = notice ?? SystemTtsNoticePort(),
       _now = now ?? DateTime.now,
       _requestNotificationPermission = requestNotificationPermission ?? _defaultRequestPermission;

  static const _ttsChannel = MethodChannel('ark/tts');

  static void _defaultRequestPermission() {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      _ttsChannel.invokeMethod('requestNotificationPermission').ignore();
    }
  }

  TtsEngine? _engine;
  final TtsEngine Function() _engineFactory;
  final TtsNoticePort _notice;
  final DateTime Function() _now;
  final VoidCallback _requestNotificationPermission;

  /// 底层语音引擎是否已初始化（默认仅在首次开始朗读或查询音色时按需拉起系统 TTS 服务）。
  @visibleForTesting
  bool get isEngineInitialized => _engine != null;

  TtsEngine _ensureEngine() => _engine ??= _engineFactory();

  final ReaderPrefs Function()? readPrefs;
  final Future<({String book, String chapter, String? cover})?> Function()? resolveNoticeMeta;
  final void Function(int offset)? onSaveProgress;

  /// 本章读完需要续读下一章时回调：负责切章、记历史并拉取下一章正文；无下一章或失败返回 null。
  final Future<String?> Function()? onAdvanceChapter;
  final void Function(Object? message)? onError;
  final VoidCallback? onListeningChanged;

  /// 是否处于朗读会话中（含暂停态）。
  final active = ValueNotifier<bool>(false);

  /// 是否已暂停。
  final paused = ValueNotifier<bool>(false);

  /// 当前正在朗读的句子字符区间 `[start, end)`（关闭跟读高亮或未朗读时为 null）。
  final highlight = ValueNotifier<(int, int)?>(null);

  /// 定时停止配置。
  final sleepState = ValueNotifier<TtsSleepState>(const TtsSleepState.off());

  List<(int, int)> _segs = const [];
  String _ttsText = '';
  int _si = 0;
  int _speakGen = 0; // 每次换句 / 暂停 / 停止递增，丢弃过期异步任务和被打断那句的回调
  int _configGen = 0;
  Future<void>? _configuration;
  Future<void>? _stopping;
  // 暂停只打断发声，不作废同一会话仍在加载的下一章。
  int _session = 0;
  bool _advancing = false;
  DateTime? _ttsSavedAt;
  bool _manualNavigation = false;
  ({int offset, String Function() currentText, Timer timer})? _pendingTurn;
  bool _disposed = false;
  int _noticeGeneration = 0;

  void _cancelTurn() {
    _pendingTurn?.timer.cancel();
    _pendingTurn = null;
    _manualNavigation = false;
  }

  void _clearChapter() {
    _cancelTurn();
    _ttsText = '';
    _segs = const [];
    _si = 0;
    _ttsSavedAt = null;
    _advancing = false;
  }

  bool get isSpeaking => active.value;
  bool get isPaused => paused.value;

  /// 正在发声听书（开启且未暂停）。
  bool get isListening => active.value && !paused.value;

  /// 正文会跟随高亮自动定位。手势、键鼠、进度条等明确的用户操作优先。
  bool get isFollowing => isSpeaking && highlight.value != null && !_manualNavigation && _pendingTurn == null;

  void beginUserNavigation() {
    if (_disposed || !isSpeaking) return;
    _cancelTurn();
    _manualNavigation = true;
  }

  /// 没有产生新位置的操作只结束手动导航，不触发跳句或取消已落页的续读。
  void endUserNavigation() => _manualNavigation = false;

  int get sentenceIndex => _si;
  int get sentenceCount => _segs.length;
  String get text => _ttsText;

  ReaderPrefs get _prefs => readPrefs?.call() ?? const ReaderPrefs();

  bool _current(int gen) => !_disposed && isSpeaking && gen == _speakGen;

  void _fail(int gen, Object? error) {
    if (!_current(gen)) return;
    unawaited(_stop(reportError: false));
    onError?.call(error);
  }

  Future<void> _guard(int gen, Future<void> Function() operation, {bool propagate = false}) async {
    try {
      await operation();
    } catch (error) {
      if (!_current(gen)) return;
      _fail(gen, error);
      // 保留直接 await start 且没有注册错误回调的调用方原有的异常语义。
      if (propagate && onError == null) rethrow;
    }
  }

  void _updateHighlight() {
    if (_disposed) return;
    highlight.value = (isSpeaking && _prefs.ttsHighlight && _si >= 0 && _si < _segs.length) ? _segs[_si] : null;
  }

  /// 朗读偏好变化时同步高亮开关与语音参数。
  void syncPrefs() {
    if (_disposed) return;
    _updateHighlight();
    if (isSpeaking) unawaited(applyPrefs());
  }

  /// 从 [fromOffset] 所在句子开始朗读（[fromStart] 为 true 时从章首开始）；无可读文字时返回 false。
  Future<bool> start(String text, {int fromOffset = 0, bool fromStart = false}) async {
    if (_disposed) return false;
    if (_sleepExpired) setSleepOption(0);
    final session = ++_session;
    final wasListening = isListening;
    _clearChapter();
    _ttsText = text;
    _segs = splitSentences(text);
    if (_segs.isEmpty) {
      highlight.value = null;
      if (fromStart && isSpeaking) {
        await _speakNext();
        return true;
      }
      if (isSpeaking) {
        await stop();
      } else {
        _clearChapter();
      }
      return false;
    }
    if (_notice case final SystemTtsNoticePort port) port.begin();
    final at = fromStart ? 0 : fromOffset;
    _si = _segs.indexWhere((e) => e.$2 > at);
    if (_si < 0) _si = _segs.length - 1;
    final gen = ++_speakGen;
    active.value = true;
    paused.value = false;
    if (!wasListening) onListeningChanged?.call();
    await _guard(gen, () async {
      _requestNotificationPermission();
      unawaited(refreshNotice());
      await _beginConfiguration(interrupt: wasListening);
      if (_current(gen)) await _speak(gen);
    }, propagate: true);
    return !_disposed && session == _session && isSpeaking;
  }

  Future<void> applyPrefs() => _guard(_speakGen, _beginConfiguration);

  // 暂停、切句和重新开始可能连续发生。共用一次停止回执，避免新句先于旧句的 stop 完成。
  Future<void> _stopEngine(TtsEngine engine) =>
      _stopping ??= Future<void>.sync(engine.stop).whenComplete(() => _stopping = null);

  Future<void> _beginConfiguration({bool interrupt = false}) {
    final config = ++_configGen;
    final gen = _speakGen;
    return _configuration = _configure(config, interrupt: interrupt).catchError((Object error) {
      if (_disposed || config != _configGen) return;
      if (gen == _speakGen) throw error;
      _fail(_speakGen, error);
    }).whenComplete(() {
      if (config == _configGen) _configuration = null;
    });
  }

  Future<void> _configure(int config, {required bool interrupt}) async {
    if (_disposed) return;
    final eng = _ensureEngine();
    final prefs = _prefs;
    bool stale() => _disposed || config != _configGen;
    final stopping = interrupt ? _stopEngine(eng) : _stopping;
    if (stopping != null) await stopping;
    if (stale()) return;
    eng.setErrorHandler((error) {
      if (!stale()) _fail(_speakGen, error);
    });
    await eng.setLanguage('zh-CN');
    if (stale()) return;
    await eng.setSpeechRate(prefs.ttsRate);
    if (stale()) return;
    await eng.setPitch(prefs.ttsPitch);
    if (!stale() && prefs.ttsVoice.isNotEmpty) {
      final voices = await eng.zhVoices();
      if (stale()) return;
      final locale = voices.where((v) => v.name == prefs.ttsVoice).firstOrNull?.locale ?? 'zh-CN';
      await eng.setVoice({'name': prefs.ttsVoice, 'locale': locale});
    }
  }

  Future<void> refreshNotice() async {
    if (_disposed || !isSpeaking) return;
    final revision = ++_noticeGeneration;
    try {
      final meta = await resolveNoticeMeta?.call();
      if (_disposed || !isSpeaking || revision != _noticeGeneration || meta == null) return;
      await _notice.show(
        book: meta.book,
        chapter: meta.chapter,
        cover: meta.cover,
        playing: !isPaused,
        onPlay: resume,
        onPause: pause,
        onStop: stop,
        onNext: () => skip(1),
        onPrev: () => skip(-1),
      );
    } catch (_) {
      // 通知栏不可用时，正文里的播放控制仍可使用。
    }
  }

  void pause() {
    if (_disposed || !isSpeaking || isPaused) return;
    _cancelTurn();
    final gen = ++_speakGen;
    paused.value = true;
    onListeningChanged?.call();
    unawaited(refreshNotice());
    final eng = _engine;
    if (eng != null) unawaited(_guard(gen, () => _stopEngine(eng)));
  }

  void resume() {
    if (_disposed || !isSpeaking || !isPaused) return;
    if (_sleepExpired) return unawaited(stop());
    paused.value = false;
    onListeningChanged?.call();
    unawaited(refreshNotice());
    if (!_advancing) unawaited(_speakNext());
  }

  void togglePause() => isPaused ? resume() : pause();

  /// 替换、繁简切换后重新分句。优先保留当前句，否则按句序定位；仅变色不打断发声。
  void syncText(String text) {
    if (_disposed || !isSpeaking || _advancing || text == _ttsText) return;
    _cancelTurn();
    final next = splitSentences(text);
    if (next.isEmpty) return unawaited(stop());
    final previous = _si < _segs.length ? _segs[_si] : null;
    final anchor = previous == null ? -1 : nearestTextOffset(text, _ttsText.substring(previous.$1, previous.$2), previous.$1);
    _si = anchor < 0 ? _si.clamp(0, next.length - 1) : next.indexWhere((s) => s.$2 > anchor).clamp(0, next.length - 1);
    _ttsText = text;
    _segs = next;
    _ttsSavedAt = null;
    if (isPaused) {
      _updateHighlight();
    } else {
      unawaited(_speakNext(interrupt: true));
    }
  }

  /// 上一句 / 下一句。暂停中切句会同步移动高亮位置，恢复时从新句子开始读。
  void skip(int delta) {
    if (_disposed || !isSpeaking || _segs.isEmpty) return;
    _cancelTurn();
    _si = (_si + delta).clamp(0, _segs.length - 1);
    if (isPaused) {
      _updateHighlight();
      _saveProgress(_segs[_si].$1, force: true);
      return;
    }
    unawaited(_speakNext(interrupt: true));
  }

  /// 跳到 [offset] 所在的句子继续朗读（仅当 [currentText] 与当前朗读正文一致时生效）。
  void readFrom(int offset, {required String currentText}) {
    if (_disposed || !isSpeaking || currentText != _ttsText || _segs.isEmpty) return;
    _cancelTurn();
    final i = _turnTarget(offset);
    if (i == null) return;
    _si = i;
    if (isPaused) {
      _updateHighlight();
      return;
    }
    unawaited(_speakNext(interrupt: true));
  }

  int? _turnTarget(int offset) {
    if (offset < 0) return null;
    final i = _segs.indexWhere((e) => e.$2 > offset);
    return i < 0 || i == _si ? null : i;
  }

  /// 读者翻页/滚动时调用：若非跟读自动翻页造成，停稳 600ms 后自动切到新位置续读。
  void onUserOffsetChanged(int offset, {required String Function() currentText, bool autoFollow = false}) {
    if (_disposed || !isSpeaking || _advancing) return;
    endUserNavigation();
    if (autoFollow || offset == _pendingTurn?.offset) return;
    _pendingTurn?.timer.cancel();
    final session = _session;
    // 以独立的定时器标识手动定位。自然换句不取消它，显式切句、暂停和换章会取消。
    final timer = Timer(const Duration(milliseconds: 600), () {
      if (_disposed || !isSpeaking || session != _session) return;
      _pendingTurn = null;
      readFrom(offset, currentText: currentText());
    });
    _pendingTurn = (offset: offset, currentText: currentText, timer: timer);
  }

  // 末句结束时直接消费尚在等待的翻回位置。只有同章的其他有效句子才阻止续章或章末停止。
  int _nextSentence() {
    final next = _si + 1;
    final turn = _pendingTurn;
    if (next < _segs.length || turn == null) return next;
    _cancelTurn();
    final target = _turnTarget(turn.offset);
    return target != null && turn.currentText() == _ttsText ? target : next;
  }

  /// 设置定时停止：0 关闭，-1 本章结束，>0 分钟数。
  void setSleepOption(int option) {
    if (_disposed) return;
    if (option == 0) {
      sleepState.value = const TtsSleepState.off();
    } else if (option < 0) {
      sleepState.value = const TtsSleepState.chapterEnd();
    } else {
      sleepState.value = TtsSleepState.at(_now().add(Duration(minutes: option)), option);
    }
  }

  bool get _sleepExpired {
    final at = sleepState.value.at;
    return at != null && !_now().isBefore(at);
  }

  /// 暂停或尚未开始朗读时也清掉到期的定时。
  void checkSleepTimer() {
    if (_disposed || !_sleepExpired) return;
    if (isSpeaking) {
      unawaited(stop());
    } else {
      setSleepOption(0);
    }
  }

  Future<void> _speakNext({bool interrupt = false}) async {
    if (_disposed || !isListening || _advancing) return;
    final gen = ++_speakGen;
    if (_si >= _segs.length) {
      if (_sleepExpired || sleepState.value.stopAtChapterEnd || !_prefs.ttsAutoNext) return stop();
      return _advance();
    }
    await _guard(gen, () => _speak(gen, interrupt: interrupt));
  }

  Future<void> _speak(int gen, {bool interrupt = false}) async {
    if (_sleepExpired) return stop();
    final eng = _ensureEngine();
    final stopping = interrupt ? _stopEngine(eng) : _stopping;
    if (stopping != null) await stopping;
    while (_current(gen) && _configuration != null) {
      await _configuration;
    }
    if (!_current(gen) || isPaused) return;
    if (_sleepExpired) return stop();
    final (s, e) = _segs[_si];
    _updateHighlight();
    if (_pendingTurn == null) _saveProgress(s);
    if (!_current(gen) || isPaused) return;
    eng.setCompletionHandler(() {
      if (!_current(gen) || isPaused) return;
      _si = _nextSentence();
      unawaited(_speakNext());
    });
    eng.setErrorHandler((error) => _fail(gen, error));
    await eng.speak(_ttsText.substring(s, e).trim());
  }

  Future<void> _advance() async {
    final session = _session;
    _clearChapter();
    _advancing = true;
    highlight.value = null;
    try {
      final next = await onAdvanceChapter?.call();
      if (_disposed || session != _session || !isSpeaking) return;
      _advancing = false;
      if (next == null || _sleepExpired) return await stop();
      _ttsText = next;
      _segs = splitSentences(next);
      unawaited(refreshNotice());
      if (isPaused) {
        _updateHighlight();
      } else {
        await _speakNext();
      }
    } catch (error) {
      if (session == _session) _fail(_speakGen, error);
    }
  }

  void _saveProgress(int offset, {bool force = false}) {
    final now = _now();
    if (!force && _ttsSavedAt != null && now.difference(_ttsSavedAt!) < const Duration(seconds: 5)) return;
    _ttsSavedAt = now;
    onSaveProgress?.call(offset);
  }

  Future<void> stop() => _stop(reportError: true);

  Future<void> _stop({required bool reportError}) async {
    if (_disposed) return;
    final session = ++_session;
    _noticeGeneration++;
    _clearChapter();
    final wasActive = isSpeaking;
    _speakGen++;
    _configGen++;
    _configuration = null;
    _notice.clearCallbacks();
    final hiding = wasActive ? Future<void>.sync(_notice.hide) : null;
    paused.value = false;
    sleepState.value = const TtsSleepState.off();
    highlight.value = null;
    active.value = false;
    final eng = _engine;
    final stopping = eng == null ? null : _stopEngine(eng);
    if (wasActive) onListeningChanged?.call();
    try {
      await Future.wait([?stopping, ?hiding]);
    } catch (error) {
      // 故障清理时不重复报告，迟到的停止结果也不影响新的朗读会话。
      if (reportError && wasActive && !_disposed && session == _session) onError?.call(error);
    }
  }

  Future<List<TtsVoice>> zhVoices() async {
    if (_disposed) return const [];
    try {
      return await _ensureEngine().zhVoices();
    } catch (_) {
      return const [];
    }
  }

  void dispose() {
    if (_disposed) return;
    _session++;
    _noticeGeneration++;
    _clearChapter();
    final wasActive = isSpeaking;
    _disposed = true;
    _speakGen++;
    final eng = _engine;
    if (eng != null) {
      eng.setCompletionHandler(() {});
      eng.setErrorHandler((_) {});
      _stopEngine(eng).ignore();
    }
    _notice.clearCallbacks();
    if (wasActive) Future<void>.sync(_notice.hide).ignore();
    active.dispose();
    paused.dispose();
    highlight.dispose();
    sleepState.dispose();
  }
}
