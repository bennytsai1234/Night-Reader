import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:night_reader/features/reader/book_map/read_trace.dart';
import 'package:night_reader/features/reader/book_map/reader_return_place.dart';
import 'package:night_reader/features/reader/chapter/reader_content.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_segmenter.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_read_time_controller.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/viewport/reader_viewport_controller.dart';

typedef _Sample = ({Duration at, List<ReaderVisibleText> text});

/// 看著閱讀畫面，把真的停留過的段落記進 [ReadTrace]（ADR 0105）。
///
/// 畫面動過或露出來時才開始計時，每 [_interval] 看一次畫面上有哪些字；連續
/// [dwell] 都在畫面上的才算看過，所以快速甩過與預先排好的都不算。都記好、
/// 畫面也沒再動就停下。選單、目錄或地圖蓋著、朗讀中，或閱讀時間沒有在計
/// （[watch]）時不看。寫資料庫等畫面停住一陣子才做；在背景朗讀時沒有畫面，改成
/// 每 [_heardSaveEvery] 寫一次。
class ReadTraceRecorder {
  ReadTraceRecorder({
    required this._trace,
    required this._returnPlace,
    required this._viewport,
    required this._runtime,
    required this._isBlocked,
  }) {
    final state = WidgetsBinding.instance.lifecycleState;
    _hidden =
        state == AppLifecycleState.hidden || state == AppLifecycleState.paused;
    _lifecycle = AppLifecycleListener(
      onHide: () {
        _hidden = true;
        // 退到背景後可能不會再回來：手上的先寫進去。
        _countReading(false);
        unawaited(_returnPlace.flush());
        unawaited(_trace.flush());
      },
      onShow: () {
        _hidden = false;
        saveHeard();
      },
    );
  }

  static const Duration dwell = Duration(milliseconds: 800);
  static const Duration _interval = Duration(milliseconds: 200);
  static const Duration _saveAfter = Duration(seconds: 2);

  /// 在背景連續朗讀時多久寫一次：每句都寫，整晚下來要寫幾千次；被系統收掉
  /// 時最多少這一段。
  static const Duration _heardSaveEvery = Duration(seconds: 30);

  final ReadTrace _trace;
  final ReaderReturnPlace _returnPlace;
  final ReaderViewportController _viewport;
  final ReaderRuntime? Function() _runtime;

  /// 正文被選單、目錄蓋著，或正在朗讀。
  final bool Function() _isBlocked;
  late final AppLifecycleListener _lifecycle;

  Timer? _ticking;
  Timer? _saving;

  /// App 在背景或螢幕關著。
  bool _hidden = false;

  /// 在背景聽完的句子等著寫。正文跟著朗讀捲動、畫面蓋上或露出來都不改它的
  /// 時間。
  Timer? _savingHeard;
  bool _heardSinceSave = false;

  /// 開始看之後過了多久，照計時走了幾次算。
  Duration _elapsed = Duration.zero;
  final List<_Sample> _samples = [];

  bool _covered = false;
  bool _disposed = false;

  /// 讀者自己在讀的時間，記給 [ReaderReturnPlace]。
  final Stopwatch _reading = Stopwatch();

  /// 閱讀時間的計時。離開前景、鎖定或被別頁蓋住時它停著，這裡也不算在看。
  ReaderReadTimeController? _readTime;
  bool _onScreen = false;

  /// 閱讀頁掛上畫面了，從這時起才看。
  void watch(ReaderReadTimeController? readTime) {
    if (_onScreen && identical(_readTime, readTime)) return;
    _onScreen = true;
    _readTime?.removeListener(wake);
    _readTime = readTime?..addListener(wake);
    wake();
  }

  bool get _away =>
      !_onScreen ||
      switch (_readTime) {
        final time? => time.currentPeriod == null,
        null => false,
      };

  /// 地圖蓋著正文。
  set covered(bool value) {
    if (_covered == value) return;
    _covered = value;
    wake();
  }

  /// 正文捲動了。
  void moved() {
    // 捲動途中不寫檔：等著要寫的重新等。
    if (_saving case final saving?) {
      saving.cancel();
      _saving = null;
      _saveSoon();
    }
    wake();
  }

  bool get _blocked => _covered || _away || _isBlocked();

  /// 畫面可能不一樣了：捲動、換章、重排、蓋上或露出來。
  void wake() {
    if (_disposed) return;
    if (_blocked) {
      _rest();
      _countReading(false);
      return;
    }
    _countReading(true);
    if (_ticking != null) return;
    _saving?.cancel();
    _saving = null;
    _samples.clear();
    _elapsed = Duration.zero;
    _waited = 0;
    // 可能正在建畫面：這一刻的事做完再看。
    scheduleMicrotask(() {
      if (_ticking != null && _samples.isEmpty) _look();
    });
    _ticking = Timer.periodic(_interval, (_) {
      _elapsed += _interval;
      _look();
    });
  }

  void _look() {
    final runtime = _runtime();
    if (_blocked) return wake();
    if (runtime == null ||
        !runtime.state.hasStableWorld ||
        runtime.pendingLocation != null) {
      _samples.clear();
      return _waitForText();
    }
    final text = _viewport.visibleText?.call() ?? const [];
    if (text.isEmpty) {
      _samples.clear();
      return _waitForText();
    }
    _waited = 0;
    _samples.add((at: _elapsed, text: text));
    while (_samples.length > 1 && _samples[1].at <= _elapsed - dwell) {
      _samples.removeAt(0);
    }
    if (_samples.first.at > _elapsed - dwell) return;
    var stayed = _samples.first.text;
    for (final sample in _samples.skip(1)) {
      stayed = _common(stayed, sample.text);
    }
    for (final part in stayed) {
      final content = runtime.repository.cachedContent(part.chapterIndex);
      if (content == null || content.contentHash != part.contentHash) continue;
      if (!_trace.isSeen(content, part.start, part.end)) {
        _trace.mark(content, part.start, part.end);
      }
      _noticeReturn(part);
    }
    final still = _samples.every((sample) => _same(sample.text, text));
    if (still) _rest();
  }

  /// 正文還沒排好或紙還蓋著：再等一下，太久（取不到正文）就停，畫面變了
  /// 會再叫一次。
  void _waitForText() {
    if (_interval * ++_waited >= _patience) _rest();
  }

  static const Duration _patience = Duration(seconds: 10);
  int _waited = 0;

  /// 原處在畫面上停留過，就是回去了。
  void _noticeReturn(ReaderVisibleText part) {
    final place = _returnPlace.location;
    if (place != null &&
        place.chapterIndex == part.chapterIndex &&
        place.charOffset >= part.start &&
        place.charOffset < part.end) {
      _returnPlace.clear();
    }
  }

  /// 朗讀念完一句。
  void heard(ReaderContent content, ReaderTtsSegment sentence) {
    if (_disposed) return;
    _trace.mark(
      content,
      sentence.startCharOffset,
      sentence.endCharOffset,
      heard: true,
    );
    if (!_hidden) return _saveSoon();
    _heardSinceSave = true;
    _savingHeard ??= Timer.periodic(_heardSaveEvery, (_) {
      if (!_heardSinceSave) return _stopSavingHeard();
      _heardSinceSave = false;
      unawaited(_trace.flush());
    });
  }

  /// 朗讀停下、App 回到前景：在背景聽完還沒寫的馬上寫。
  void saveHeard() {
    if (_savingHeard == null) return;
    _stopSavingHeard();
    unawaited(_trace.flush());
  }

  void _stopSavingHeard() {
    _savingHeard?.cancel();
    _savingHeard = null;
    _heardSinceSave = false;
  }

  /// 不再看畫面，過一會兒把記下的寫進去。
  void _rest() {
    if (_ticking == null) return;
    _ticking?.cancel();
    _ticking = null;
    _samples.clear();
    _saveSoon();
  }

  void _saveSoon() {
    if (_ticking != null) return;
    _saving ??= Timer(_saveAfter, () {
      _saving = null;
      unawaited(_trace.flush());
    });
  }

  void _countReading(bool reading) {
    if (reading) {
      _reading.start();
    } else {
      _reading.stop();
      _countRead();
    }
  }

  void _countRead() {
    _returnPlace.readFor(_reading.elapsed);
    _reading.reset();
  }

  /// 正在讀的地方，含前後原文；還沒排好正文時是 null。
  ReaderLocation? whereReading() {
    final runtime = _runtime();
    if (runtime == null || !runtime.state.hasStableWorld) return null;
    return runtime.captureVisibleLocation() ?? runtime.state.visibleLocation;
  }

  /// 讀者從 [jump] 跳到別處；跳成才記下離開的地方。
  Future<bool> leaving(
    Future<bool> Function() jump, {
    ReaderLocation? from,
  }) async {
    final here = from ?? whereReading();
    final landed = await jump();
    if (landed && !_disposed && here != null) {
      _countRead();
      _returnPlace.left(here);
      // 只跳一小段、離開的地方還看得到時，停留一下就會清掉。
      wake();
    }
    return landed;
  }

  static List<ReaderVisibleText> _common(
    List<ReaderVisibleText> a,
    List<ReaderVisibleText> b,
  ) => [
    for (final x in a)
      for (final y in b)
        if (x.chapterIndex == y.chapterIndex &&
            x.contentHash == y.contentHash &&
            math.max(x.start, y.start) < math.min(x.end, y.end))
          (
            chapterIndex: x.chapterIndex,
            contentHash: x.contentHash,
            start: math.max(x.start, y.start),
            end: math.min(x.end, y.end),
          ),
  ];

  static bool _same(List<ReaderVisibleText> a, List<ReaderVisibleText> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void dispose() {
    _readTime?.removeListener(wake);
    _countReading(false);
    _disposed = true;
    _ticking?.cancel();
    _saving?.cancel();
    _stopSavingHeard();
    _lifecycle.dispose();
  }
}
