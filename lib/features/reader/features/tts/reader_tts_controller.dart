import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/playback/audio_focus.dart';
import 'package:night_reader/core/playback/system_playback.dart';
import 'package:night_reader/core/playback/tts_service.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:night_reader/features/reader/chapter/reader_content.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_phase.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_sheet.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_segmenter.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_speech_text.dart';
import 'package:night_reader/core/playback/sleep_timer.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/use_cases/coordinators/reader_chapter_navigation_resolver.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 要不到音訊焦點、沒有開始念時的提示。
const String noAudioFocusNotice = '通話中或其他聲音正在播放，朗讀已暫停';

/// 手機沒有可用的朗讀引擎時的提示。
const String noTtsEngineNotice = '沒有可用的朗讀引擎';

abstract class ReaderTtsEngine extends ChangeNotifier {
  bool get isPlaying;
  double get rate;
  double get pitch;
  String? get language;
  String get currentSpokenText;

  /// 每念完一段送出一次，帶著那一段的序號（[speak] 的 `speechId`）。
  Stream<int> get completions;

  /// 念一段沒念出來時送出一次，帶著原因（引擎出錯，或要不到音訊焦點）。
  Stream<TtsFailure> get failures;

  /// 被別的聲音打斷、打斷結束、拔耳機。
  Stream<AudioFocusChange> get audioFocusChanges;

  Future<void> speak(String text, {required int speechId});
  Future<void> stop();
  Future<void> setRate(double value);
  Future<void> setPitch(double value);
  Future<void> setLanguage(String value);
}

class ReaderSystemTtsEngine extends ReaderTtsEngine {
  ReaderSystemTtsEngine({TTSService? service})
    : _service = service ?? TTSService() {
    _service.addListener(notifyListeners);
  }

  final TTSService _service;

  @override
  bool get isPlaying => _service.isPlaying;

  @override
  double get rate => _service.rate;

  @override
  double get pitch => _service.pitch;

  @override
  String? get language => _service.language;

  @override
  String get currentSpokenText => _service.currentSpokenText;

  @override
  Stream<int> get completions => _service.completions;

  @override
  Stream<TtsFailure> get failures => _service.failures;

  @override
  Stream<AudioFocusChange> get audioFocusChanges => _service.audioFocusChanges;

  @override
  Future<void> speak(String text, {required int speechId}) =>
      _service.speak(text, speechId: speechId);

  @override
  Future<void> stop() => _service.stop();

  @override
  Future<void> setRate(double value) => _service.setRate(value);

  @override
  Future<void> setPitch(double value) => _service.setPitch(value);

  @override
  Future<void> setLanguage(String value) => _service.setLanguage(value);

  @override
  void dispose() {
    _service.removeListener(notifyListeners);
    super.dispose();
  }
}

class ReaderTtsController extends ChangeNotifier
    implements ReaderTtsSheetController, PlaybackOwner {
  ReaderTtsController({
    required this.runtime,
    ReaderTtsEngine? tts,
    SystemPlayback? playback,
    bool Function()? followsReading,
    @visibleForTesting DateTime Function()? now,
  }) : _tts = tts ?? ReaderSystemTtsEngine(),
       _ownsTtsEngine = tts == null,
       _playback = playback ?? SystemPlayback.instance,
       _followsReading = followsReading ?? _alwaysFollows {
    sleepTimer = SleepTimer(onExpired: _pause, now: now);
    _observedContentGeneration = runtime.state.contentGeneration;
    runtime.addListener(_handleRuntimeChanged);
    _tts.addListener(_handleTtsChanged);
    _completionSubscription = _tts.completions.listen(_handleSpeechCompleted);
    _failureSubscription = _tts.failures.listen(_handleSpeechFailed);
    _audioFocusSubscription = _tts.audioFocusChanges.listen(
      _handleAudioFocusChange,
    );
    _lifecycle = AppLifecycleListener(onShow: _handleAppShown);
  }

  static bool _alwaysFollows() => true;

  final ReaderRuntime runtime;
  final ReaderTtsEngine _tts;
  final bool _ownsTtsEngine;
  final SystemPlayback _playback;
  late final StreamSubscription<int> _completionSubscription;
  late final StreamSubscription<TtsFailure> _failureSubscription;
  late final StreamSubscription<AudioFocusChange> _audioFocusSubscription;
  late final AppLifecycleListener _lifecycle;

  /// 「畫面跟著朗讀捲動」開著沒有；關著時閱讀進度照舊只跟著畫面。
  final bool Function() _followsReading;

  /// 看不到畫面的這段期間最後記下的進度（念到的那一句）；回到畫面時清掉。
  ReaderLocation? _savedWhileUnseen;

  /// 念過的章節顯示的章名（含繁簡轉換與替換規則），系統播放資訊的標題用。
  final Map<int, String> _chapterTitles = <int, String>{};

  /// 現在在哪個階段（`docs/state-machines.md`「朗讀」）。每次進入載入或念
  /// 一句都換一個新的，等待回來時看現在還是不是它，晚到的載入與念完就作廢。
  _TtsState _state = const _Idle();

  /// 送去引擎的句子序號；念完的通知帶著它回來，只認現在這一句的。
  int _lastSpeechId = 0;

  /// 上次看到的正文版本（閱讀器的計數），分出這次通知是不是正文換了。
  late int _observedContentGeneration;

  /// 放掉了：任何階段都可能，之後不再通知。
  bool _disposed = false;

  @override
  late final SleepTimer sleepTimer;

  @override
  ReaderTtsPhase get phase => switch (_state) {
    _Idle() => ReaderTtsPhase.idle,
    _Loading() || _Speaking() => ReaderTtsPhase.reading,
    _Paused() => ReaderTtsPhase.paused,
  };

  /// 正在朗讀：念著一句，或要念的那一章還在載入。不看引擎有沒有在發聲：
  /// 句與句之間、換章載入時引擎是停的。
  bool get isPlaying => phase == ReaderTtsPhase.reading;

  @override
  double get rate => _tts.rate;

  @override
  double get pitch => _tts.pitch;

  String? get language => _tts.language;

  /// 高亮目前朗讀的整個句段；載入下一章與暫停時留在剛念的那句。
  ReaderTtsHighlight? get currentHighlight {
    final segment = _highlightSegment;
    if (segment == null) return null;
    return ReaderTtsHighlight(
      chapterIndex: segment.chapterIndex,
      sentenceStart: segment.startCharOffset,
      sentenceEnd: segment.endCharOffset,
    );
  }

  ReaderTtsSegment? get _highlightSegment => switch (_state) {
    _Idle() => null,
    final _Loading loading => loading.highlight,
    final _Speaking speaking => speaking.segment,
    final _Paused paused => paused.highlight,
  };

  /// 正在念、要載入或暫停在的那一章；沒在朗讀是 null。系統播放資訊與上一
  /// 章、下一章照它。
  int? get _chapterIndex => switch (_state) {
    _Idle() => null,
    final _Loading loading => loading.location.chapterIndex,
    final _Speaking speaking => speaking.segment.chapterIndex,
    final _Paused paused => paused.resumeAt.chapterIndex,
  };

  Future<void> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final savedLanguage = prefs.getString(PreferKey.readerTtsLanguage);
    if (savedLanguage != null && savedLanguage.isNotEmpty) {
      await _tts.setLanguage(savedLanguage);
    }
    await sleepTimer.load();
    notifyListeners();
  }

  /// 面板的播放列：朗讀中暫停在這一句，暫停中從暫停處接著念，沒在朗讀就從
  /// 畫面這一頁開始。
  @override
  Future<void> toggle() async {
    switch ((phase, _state)) {
      case (ReaderTtsPhase.reading, _):
        _pause();
      case (_, final _Paused paused):
        await _load(_Loading(paused.resumeAt, highlight: paused.highlight));
      case _:
        await startFromVisibleLocation();
    }
  }

  /// 面板的上一句、下一句能不能按：念著一句或暫停在那句時才按得動；
  /// 沒在朗讀與換章載入中不按。暫停中按了和上一章、下一章一樣開始念。
  @override
  bool get canSkipSentence => _state is _Speaking || _state is _Paused;

  /// 上一句：照這一章的分句往前一句，這一章的第一句時換到上一章的最後
  /// 一句（同上一章跳過付費章節）。
  @override
  Future<void> skipToPreviousSentence() => _skipSentence(-1);

  /// 下一句：照這一章的分句往後一句，這一章念完時換到下一章的第一句
  /// （同下一章跳過付費章節）。
  @override
  Future<void> skipToNextSentence() => _skipSentence(1);

  Future<void> _skipSentence(int delta) async {
    // 被打斷停下時按的：先拿掉打斷結束時接著念，下面要等載入，這段期間打斷
    // 結束也不從原位置念，按的這一下說了算。
    _stopAutoResume();
    final pressed = _state;
    final chapterIndex = _chapterIndex;
    if (chapterIndex == null || pressed is _Loading) return;

    final at = switch (pressed) {
      final _Speaking speaking => speaking,
      final _Paused paused => paused.position,
      _Idle() || _Loading() => null,
    };
    if (at == null) {
      // 停在要念的那一章開頭（換章載入中暫停）：下一句就是從那裡念起。
      if (delta < 0) {
        await _skipToPreviousChapterEnd(chapterIndex, pressed);
      } else if (pressed case final _Paused paused) {
        await _readFromAfterStopping(
          _Loading(paused.resumeAt, highlight: paused.highlight),
        );
      }
      return;
    }

    final target = at.index + delta;
    if (target >= 0 && target < at.segments.length) {
      await _readFromAfterStopping(
        _Loading(
          ReaderLocation(
            chapterIndex: at.segment.chapterIndex,
            charOffset: at.segments[target].startCharOffset,
          ),
          highlight: at.segment,
        ),
      );
      return;
    }
    if (delta < 0) {
      await _skipToEarlierSentence(at.segment, pressed);
      return;
    }
    final next = _chapterAfter(chapterIndex, 1);
    if (next == null) return;
    await _readFromAfterStopping(
      _Loading(_chapterStart(next), highlight: _highlightSegment),
    );
  }

  /// 這一章第一句的上一句：朗讀可能從章節中間開始，這一章的句子清單只從
  /// 那裡往後，要在整章的分句裡找它前面那一句；這一章前面沒有了才換到
  /// 上一章的最後一句。
  Future<void> _skipToEarlierSentence(
    ReaderTtsSegment current,
    _TtsState pressed,
  ) async {
    final ReaderContent content;
    try {
      content = await runtime.loadContentForTts(
        _chapterStart(current.chapterIndex),
      );
    } catch (_) {
      return;
    }
    if (!_isStillOn(pressed)) return;
    final start = _sentenceBefore(content.displayText, current.startCharOffset);
    if (start == null) {
      await _skipToPreviousChapterEnd(current.chapterIndex, pressed);
      return;
    }
    if (!_isStillOn(pressed)) return;
    await _readFromAfterStopping(
      _Loading(
        ReaderLocation(chapterIndex: current.chapterIndex, charOffset: start),
        highlight: current,
      ),
    );
  }

  /// [chapterIndex] 之前第一個有可念正文的章的最後一句，跳過付費章節與沒有
  /// 正文的章；前面都沒有時不動。
  Future<void> _skipToPreviousChapterEnd(
    int chapterIndex,
    _TtsState pressed,
  ) async {
    var chapter = _chapterAfter(chapterIndex, -1);
    while (chapter != null) {
      if (!_isStillOn(pressed)) return;
      final ReaderContent content;
      try {
        content = await runtime.loadContentForTts(_chapterStart(chapter));
      } catch (_) {
        return;
      }
      if (!_isStillOn(pressed)) return;
      final segments = _segmentsFor(
        text: content.displayText,
        chapterIndex: chapter,
        startOffset: 0,
      );
      if (segments.isNotEmpty) {
        final last = segments.last;
        await _readFromAfterStopping(
          _Loading(
            ReaderLocation(
              chapterIndex: chapter,
              charOffset: last.startCharOffset,
            ),
            highlight: _highlightSegment,
          ),
        );
        return;
      }
      chapter = _chapterAfter(chapter, -1);
    }
  }

  /// [text] 裡 [offset] 之前最後一句有可念文字的分句的句首；沒有是 null。
  /// 分句與朗讀同一個 [ReaderTtsSegmenter]。
  static int? _sentenceBefore(String text, int offset) {
    final segments = const ReaderTtsSegmenter().segment(
      text: text,
      chapterIndex: 0,
      startOffset: 0,
    );
    for (var i = segments.length - 1; i >= 0; i -= 1) {
      final segment = segments[i];
      if (segment.endCharOffset > offset) continue;
      if (ReaderTtsSpeechText.prepare(segment.text).isNotEmpty) {
        return segment.startCharOffset;
      }
    }
    return null;
  }

  bool _isStillOn(_TtsState state) => !_disposed && identical(_state, state);

  /// 選字選單「⋮」裡的「朗讀」：從 [location] 那一句開始念；暫停中按了從
  /// 那裡接著念，正在念時換過去。
  Future<void> startFromSelection(ReaderLocation location) =>
      _readFromAfterStopping(_Loading(location, highlight: _highlightSegment));

  /// 選單上的定時鍵：和播放列一樣；開始時照記住的定時倒數（定時關閉就不
  /// 定時）。
  Future<void> toggleTimed() => toggle();

  Future<void> startFromVisibleLocation() => _load(_Loading(_visibleLocation));

  ReaderLocation get _visibleLocation => runtime.state.visibleLocation
      .normalized(chapterCount: runtime.chapterCount);

  /// 正在念的時候換去念別處（上一章、下一章、手動跳轉）：馬上換到 [loading]，
  /// 引擎停好、這段期間沒有別的操作才載入。
  Future<void> _readFromAfterStopping(_Loading loading) async {
    _enter(loading);
    await _tts.stop();
    if (_isCurrent(loading)) await _load(loading);
  }

  /// 使用者手動跳到別處：正在朗讀就從新位置接著念（倒數照走）；暫停中則
  /// 丟掉舊句，下次播放從新位置開始。
  Future<void> followManualJump() async {
    switch (phase) {
      case ReaderTtsPhase.idle:
        return;
      case ReaderTtsPhase.paused:
        await stop();
      case ReaderTtsPhase.reading:
        await _readFromAfterStopping(_Loading(_visibleLocation));
    }
  }

  /// 載入 [loading] 那一章並從它的位置念起；這一章已沒有可念的內容就往後
  /// 找下一個有正文的章節。章節載入失敗或念到書尾時停下並告知，不默默跳過。
  Future<void> _load(_Loading loading) async {
    _enter(loading);
    var current = loading;
    while (true) {
      final location = current.location;
      final ReaderContent content;
      try {
        content = await runtime.loadContentForTts(location);
      } catch (_) {
        if (_isCurrent(current)) {
          _finish('第 ${location.chapterIndex + 1} 章無法載入，朗讀已結束');
        }
        return;
      }
      if (!_isCurrent(current)) return;
      _chapterTitles[location.chapterIndex] = content.title;
      final segments = _segmentsFor(
        text: content.displayText,
        chapterIndex: location.chapterIndex,
        startOffset: location.charOffset
            .clamp(0, content.displayText.length)
            .toInt(),
      );
      if (segments.isNotEmpty) {
        await _speak(_Speaking(segments, 0));
        return;
      }
      final next = _chapterAfter(location.chapterIndex, 1);
      if (next == null) {
        _finish(_endNoticeAfter(location.chapterIndex));
        return;
      }
      current = _Loading(_chapterStart(next), highlight: current.highlight);
      _enter(current);
    }
  }

  /// 念 [speaking] 那一句。
  Future<void> _speak(_Speaking speaking) async {
    // 這一句送去引擎的序號：念完的通知帶著它回來，只認現在這一句的。
    final speechId = ++_lastSpeechId;
    final current = _Speaking(
      speaking.segments,
      speaking.index,
      speechId: speechId,
    );
    _state = current;
    _saveProgressWhileUnseen(current.segment);
    // 從載入換到念一句時倒數才開始走；面板看起來都是朗讀中，不用通知。
    _syncSleepTimer();
    try {
      await _tts.speak(
        ReaderTtsSpeechText.prepare(current.segment.text),
        speechId: speechId,
      );
    } catch (error, stackTrace) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'reader_tts_controller',
          context: ErrorDescription('speaking a TTS segment'),
        ),
      );
      _handleSpeechFailed(TtsFailure.engine);
      return;
    }
    if (_isCurrent(current)) notifyListeners();
  }

  /// 引擎沒念出這一句、或要不到音訊焦點沒開始念：停在這句、說一聲，播放鍵
  /// 從這句重試；不留在朗讀中卻沒有聲音。只在念一句時算數。
  void _handleSpeechFailed(TtsFailure reason) {
    if (_disposed || _state is! _Speaking) return;
    _pause();
    runtime.emitUserNotice(switch (reason) {
      TtsFailure.engine => '朗讀引擎出錯，已暫停',
      TtsFailure.noEngine => noTtsEngineNotice,
      TtsFailure.noAudioFocus => noAudioFocusNotice,
    });
  }

  /// 系統的聲音（同 Legado）：被打斷（來電、語音助理、別的 App 開始播）時
  /// 停在這句，打斷結束時接著念；拔耳機、打斷結束時系統說不用接著播，就只
  /// 停。焦點整個 App 一份，有聲書在播時也會收到，所以只在朗讀中算數，接著
  /// 念只接被打斷停下的那一次（[_Paused.untilRegained]）。
  void _handleAudioFocusChange(AudioFocusChange change) {
    if (_disposed) return;
    AppLog.d('朗讀收到音訊焦點 ${change.name}：${_phaseLabel(phase)}');
    switch (change) {
      case AudioFocusChange.interrupted:
        _pause(untilRegained: true);
      case AudioFocusChange.lost:
        _pause();
      case AudioFocusChange.regained:
        if (_state case final _Paused paused when paused.untilRegained) {
          unawaited(
            _load(_Loading(paused.resumeAt, highlight: paused.highlight)),
          );
        }
    }
  }

  /// 念完一段只在念一句時算數，而且要是現在這一句：載入中、暫停後引擎補報
  /// 的念完不理，停止後才到的上一句念完也不理。同一句重複的念完照舊往下
  /// （`docs/state-machines.md`「朗讀」）。
  void _handleSpeechCompleted(int speechId) {
    final state = _state;
    if (_disposed || state is! _Speaking || state.speechId != speechId) return;
    final next = state.next;
    if (next != null) {
      unawaited(_speak(next));
      return;
    }
    final chapterIndex = _chapterAfter(state.segment.chapterIndex, 1);
    if (chapterIndex == null) {
      _finish(_endNoticeAfter(state.segment.chapterIndex));
      return;
    }
    unawaited(
      _load(_Loading(_chapterStart(chapterIndex), highlight: state.segment)),
    );
  }

  void _finish(String notice) {
    _state = const _Idle();
    runtime.emitUserNotice(notice);
    notifyListeners();
  }

  bool _isCurrent(_TtsState state) => !_disposed && identical(_state, state);

  /// 看不到畫面時（關螢幕、切到別的 App）系統不畫畫面，畫面跟著朗讀捲動
  /// 捲不動，只看畫面的閱讀進度會停在離開那一刻；這時每念一句就把進度記
  /// 在這一句（同 Legado 朗讀翻頁就存進度）。
  void _saveProgressWhileUnseen(ReaderTtsSegment segment) {
    if (SchedulerBinding.instance.framesEnabled || !_followsReading()) return;
    final location = ReaderLocation(
      chapterIndex: segment.chapterIndex,
      charOffset: segment.startCharOffset,
      visualOffsetPx: runtime.state.layoutSpec.anchorOffsetInViewport,
    );
    _savedWhileUnseen = location;
    unawaited(runtime.saveProgress(location: location, immediate: false));
  }

  /// 回到畫面：還在念或暫停時，畫面跟隨自己補捲到那一句；已經停了（通知
  /// 欄按了停止、念到書尾）畫面不會再跟，跳到最後記下的那一句，畫面才和
  /// 存下的進度一致。
  void _handleAppShown() {
    final location = _savedWhileUnseen;
    _savedWhileUnseen = null;
    if (location == null || _disposed || phase != ReaderTtsPhase.idle) return;
    unawaited(runtime.jumpToLocation(location));
  }

  /// 換到 [loading] 並通知：要載入的那一章馬上算朗讀中，系統播放資訊換到它。
  void _enter(_Loading loading) {
    if (identical(_state, loading)) return;
    _state = loading;
    notifyListeners();
  }

  /// 結束：馬上收掉系統播放資訊與倒數，再等引擎停好。
  @override
  Future<void> stop() async {
    _state = const _Idle();
    notifyListeners();
    await _tts.stop();
  }

  @override
  Future<void> setRate(double value) async {
    // 語速的保存、範圍與保存失敗時的還原由 TTSService 負責；
    // 失敗時也要通知面板顯示還原後的值。
    try {
      await _tts.setRate(value);
    } finally {
      notifyListeners();
    }
  }

  @override
  Future<void> setPitch(double value) async {
    try {
      await _tts.setPitch(value);
    } finally {
      notifyListeners();
    }
  }

  Future<void> setLanguage(String value) async {
    await _tts.setLanguage(value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(PreferKey.readerTtsLanguage, value);
    notifyListeners();
  }

  void _handleTtsChanged() {
    notifyListeners();
  }

  /// 每次通知前把階段告訴定時與系統播放資訊；朗讀中引擎每個字都會通知，
  /// 兩邊在狀態沒變時都不做事。
  @override
  void notifyListeners() {
    if (_disposed) return;
    _syncSleepTimer();
    // 定時的監聽者可能在上面同步改了階段，系統播放資訊照當下的。
    _syncSystemPlayback();
    super.notifyListeners();
  }

  /// 定時只算在念一句的時間：載入要念的那一章（等書源、經過沒有正文的章）
  /// 時面板仍是朗讀中，倒數停住，和有聲書等資料時一樣。
  void _syncSleepTimer() => sleepTimer.sync(
    active: phase != ReaderTtsPhase.idle,
    running: _state is _Speaking,
  );

  /// 正在念或暫停中：把正在念的章、這本書與做得到的按鈕交給系統播放資訊；
  /// 停了就收掉。
  void _syncSystemPlayback() {
    final chapterIndex = _chapterIndex;
    if (chapterIndex == null) {
      _playback.release(this);
      return;
    }
    final book = runtime.book;
    _playback.show(
      this,
      item: NowPlaying(
        id: '${book.bookUrl}#$chapterIndex',
        title: _chapterTitleOf(chapterIndex),
        bookName: book.name,
        author: book.getRealAuthor(),
        coverSource: UnifiedCovers.coverOf(book),
        coverOrigin: book.origin,
      ),
      playing: isPlaying,
      // 上一章、下一章跳過付費章節：那個方向沒有能念的章就不放那顆。
      controls: {
        if (_chapterAfter(chapterIndex, -1) != null)
          PlaybackControl.skipToPrevious,
        if (_chapterAfter(chapterIndex, 1) != null) PlaybackControl.skipToNext,
        PlaybackControl.stop,
      },
    );
  }

  /// 念過的章用正文的章名；還沒載入的用目錄的章名，照閱讀偏好轉換繁簡，
  /// 和頁首一樣。
  String _chapterTitleOf(int chapterIndex) {
    for (final title in [
      _chapterTitles[chapterIndex],
      ChineseDisplay.convert(runtime.chapterAt(chapterIndex)?.title ?? ''),
    ]) {
      final trimmed = title?.trim();
      if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    }
    return '第 ${chapterIndex + 1} 章';
  }

  // --- 系統播放資訊、耳機與藍牙的按鍵 ---

  @override
  void onPlay() {
    AppLog.d('朗讀收到系統的播放：${_phaseLabel(phase)}');
    if (!isPlaying) unawaited(toggle());
  }

  static String _phaseLabel(ReaderTtsPhase phase) => switch (phase) {
    ReaderTtsPhase.idle => '沒在朗讀',
    ReaderTtsPhase.reading => '朗讀中',
    ReaderTtsPhase.paused => '已暫停',
  };

  @override
  void onPause() => _pause();

  @override
  void onStop() => unawaited(stop());

  @override
  void onSkipToNext() => unawaited(_skipChapter(1));

  @override
  void onSkipToPrevious() => unawaited(_skipChapter(-1));

  /// 朗讀不宣告拖動與跳秒（[PlaybackControl.seek]、
  /// [PlaybackControl.rewind]、[PlaybackControl.fastForward]），系統不會送來。
  @override
  void onSeek(Duration position) {}

  @override
  void onRewind() {}

  @override
  void onFastForward() {}

  /// 上一章、下一章：從那一章開頭接著念，暫停中按了也開始念；連按時從還在
  /// 載入的那章往下算。畫面跟著朗讀的那一句過去，和念完一章自動換章一樣。
  Future<void> _skipChapter(int delta) async {
    final current = _chapterIndex;
    if (current == null) return;
    final target = _chapterAfter(current, delta);
    if (target == null) return;
    await _readFromAfterStopping(
      _Loading(_chapterStart(target), highlight: _highlightSegment),
    );
  }

  /// 從 [from] 往 [delta] 的方向數過去、跳過付費章節的那一章（ADR 0057）；
  /// 沒有時是 null。
  int? _chapterAfter(int from, int delta) =>
      ReaderChapterNavigationResolver.resolveRelativeTarget(
        currentChapterIndex: from,
        chapterCount: runtime.chapterCount,
        delta: delta,
        skip: (index) => runtime.chapterAt(index)?.isLocked ?? false,
      );

  /// [chapterIndex] 之後沒有能念的章時的提示：後面還有章卻沒有能念的，
  /// 都是付費章節（ADR 0057）。
  String _endNoticeAfter(int chapterIndex) =>
      chapterIndex + 1 < runtime.chapterCount ? lockedChapterNotice : '已朗讀到書尾';

  ReaderLocation _chapterStart(int chapterIndex) => ReaderLocation(
    chapterIndex: chapterIndex,
    charOffset: 0,
    visualOffsetPx: runtime.state.layoutSpec.anchorOffsetInViewport,
  );

  /// 暫停（面板、定時鍵、定時到了、系統或耳機按了暫停、另一方開始播、被
  /// 別的聲音打斷、拔耳機）：停在目前這句，播放鍵從這句開頭接著念；要念的
  /// 那一章還在載入時，停在要念的位置（按了上一章、下一章或自動換章是那一
  /// 章開頭）。已經暫停就不動，停的位置不變；只是被打斷停下的，再收到別的
  /// 暫停就不在打斷結束時接著念。用停止而不是引擎的暫停：句與句之間引擎沒
  /// 有在念，暫停不會生效，下一句照樣會開始。
  ///
  /// [untilRegained]：被打斷停下的，打斷結束時接著念。
  void _pause({bool untilRegained = false}) {
    if (!untilRegained) _stopAutoResume();
    final paused = switch (_state) {
      _Idle() || _Paused() => null,
      final _Loading loading => _Paused(
        loading.location,
        highlight: loading.highlight,
        untilRegained: untilRegained,
      ),
      final _Speaking speaking => _Paused(
        ReaderLocation(
          chapterIndex: speaking.segment.chapterIndex,
          charOffset: speaking.segment.startCharOffset,
        ),
        highlight: speaking.segment,
        position: speaking,
        untilRegained: untilRegained,
      ),
    };
    if (paused == null) return;
    _state = paused;
    unawaited(_tts.stop());
    notifyListeners();
  }

  /// 被打斷停下的：之後打斷結束不再自己接著念，停的位置不變。
  void _stopAutoResume() {
    if (_state case final _Paused paused when paused.untilRegained) {
      _state = _Paused(
        paused.resumeAt,
        highlight: paused.highlight,
        position: paused.position,
      );
    }
  }

  void _handleRuntimeChanged() {
    final contentGeneration = runtime.state.contentGeneration;
    if (contentGeneration == _observedContentGeneration) return;
    _observedContentGeneration = contentGeneration;

    // 句段與高亮是某一版正文裡的 UTF-16 座標；正文換了就停下，晚到的載入
    // 與念完跟著作廢，舊正文的座標與章名一起丟掉。
    _state = const _Idle();
    _chapterTitles.clear();
    _savedWhileUnseen = null;
    unawaited(_tts.stop());
    notifyListeners();
  }

  List<ReaderTtsSegment> _segmentsFor({
    required String text,
    required int chapterIndex,
    required int startOffset,
  }) {
    final segments = const ReaderTtsSegmenter().segment(
      text: text,
      chapterIndex: chapterIndex,
      startOffset: startOffset,
    );
    // 刪節號獨立成行時沒有可念的文字；保留原文排版與座標，
    // 只從朗讀隊列略過，避免 TTS 一個個念「點」。
    return segments
        .where(
          (segment) => ReaderTtsSpeechText.prepare(segment.text).isNotEmpty,
        )
        .toList(growable: false);
  }

  @override
  void dispose() {
    _disposed = true;
    _lifecycle.dispose();
    runtime.removeListener(_handleRuntimeChanged);
    _state = const _Idle();
    _playback.release(this);
    unawaited(_completionSubscription.cancel());
    unawaited(_failureSubscription.cancel());
    unawaited(_audioFocusSubscription.cancel());
    _tts.removeListener(_handleTtsChanged);
    unawaited(_tts.stop());
    if (_ownsTtsEngine) _tts.dispose();
    sleepTimer.dispose();
    super.dispose();
  }
}

/// 朗讀內部的階段：[ReaderTtsPhase] 的朗讀中分成載入那一章與念一句，因為
/// 念完一段只在念一句時算數。
sealed class _TtsState {
  const _TtsState();
}

final class _Idle extends _TtsState {
  const _Idle();
}

/// 要念的那一章還在載入：載入好就從 [location] 念起。[highlight] 是剛念的
/// 那句，載入中高亮留在那裡。
final class _Loading extends _TtsState {
  _Loading(this.location, {this.highlight});

  final ReaderLocation location;
  final ReaderTtsSegment? highlight;
}

/// 念著 [segments] 的第 [index] 句（這一章從朗讀起點往後的句子）。
/// [speechId] 是送去引擎的句子序號，念完的通知要對得上。
final class _Speaking extends _TtsState {
  _Speaking(this.segments, this.index, {this.speechId});

  final List<ReaderTtsSegment> segments;
  final int index;
  final int? speechId;

  ReaderTtsSegment get segment => segments[index];

  /// 同一章的下一句；這章念完了是 null。送去引擎時才有序號。
  _Speaking? get next =>
      index + 1 < segments.length ? _Speaking(segments, index + 1) : null;
}

/// 停在 [resumeAt]，播放鍵從這裡接著念；[highlight] 是停的那句，
/// [position] 是停在這一句時這一章的分句與位置（換章載入中暫停時是 null）。
/// [untilRegained] 是被別的聲音打斷停下的，打斷結束時接著念。
final class _Paused extends _TtsState {
  _Paused(
    this.resumeAt, {
    this.highlight,
    this.position,
    this.untilRegained = false,
  });

  final ReaderLocation resumeAt;
  final ReaderTtsSegment? highlight;
  final _Speaking? position;
  final bool untilRegained;
}
