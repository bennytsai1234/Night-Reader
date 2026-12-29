// 有聲書播放器的測試替身：假的播放引擎、書源、同步、音訊焦點與系統播放資訊。
import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/engine/web_book/audio_url_resolver.dart';
import 'package:night_reader/core/playback/audio_focus.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/playback/system_playback.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/features/audiobook/audio_engine.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';

import '../../support/real_work.dart';

/// 假的播放引擎：記下開了哪一集、停在哪裡，測試自己推進播放。
class FakeAudioEngine implements AudioEngine {
  final _playing = StreamController<bool>.broadcast(sync: true);
  final _position = StreamController<Duration>.broadcast(sync: true);
  final _duration = StreamController<Duration?>.broadcast(sync: true);
  final _buffering = StreamController<bool>.broadcast(sync: true);
  final _completed = StreamController<void>.broadcast(sync: true);
  final _errors = StreamController<Object>.broadcast(sync: true);

  final _opens = StreamController<void>.broadcast(sync: true);

  final List<(Uri, Duration)> opened = [];

  /// 下一次開檔。換集要先看這一集下載了沒（真的讀檔案系統），花的時間不是
  /// 固定幾輪事件佇列：等換集開好的測試等它（CI 上等 20 輪不夠，2026-11-19）。
  /// 要在觸發換集之前先拿。
  Future<void> get nextOpen => _opens.stream.first;
  Map<String, String> lastHeaders = const {};
  double lastSpeed = 1;
  double volume = 1;

  /// 設過的音量與停妥（null），照先後。
  final List<double?> volumeLog = [];

  /// 設音量一律失敗。
  bool failVolume = false;

  @override
  bool playing = false;

  @override
  Duration position = Duration.zero;

  @override
  Duration? duration;

  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Stream<Duration> get positionStream => _position.stream;
  @override
  Stream<Duration?> get durationStream => _duration.stream;
  @override
  Stream<bool> get bufferingStream => _buffering.stream;
  @override
  Stream<void> get completedStream => _completed.stream;
  @override
  Stream<Object> get errorStream => _errors.stream;

  @override
  Future<void> open(
    Uri uri, {
    Map<String, String> headers = const {},
    Duration start = Duration.zero,
  }) async {
    opened.add((uri, start));
    _opens.add(null);
    await openGate?.future;
    if (failingOpens.contains(uri.toString())) throw StateError('播不出來');
    if (failNextOpen) {
      failNextOpen = false;
      throw StateError('網址過期');
    }
    lastHeaders = headers;
    position = start;
    duration = openDuration;
  }

  /// 開好一集時就知道的總長；null 是還不知道，之後才用 [reportDuration] 回報。
  Duration? openDuration = const Duration(minutes: 20);

  /// 開好之後才知道總長。
  void reportDuration(Duration value) {
    duration = value;
    _duration.add(value);
  }

  void _setPlaying(bool value) {
    playing = value;
    _playing.add(value);
  }

  @override
  Future<void> play() async => _setPlaying(true);

  /// 暫停、拖動要等外面放行（測試等待途中按了什麼）。
  Completer<void>? pauseGate;
  Completer<void>? seekGate;

  /// 給了就等它才真的停聲：just_audio 一叫暫停就先回報停了，平台晚一點才停。
  Completer<void>? silenceGate;

  /// 給了就等它才開好這一集（載入中的那段時間）。
  Completer<void>? openGate;

  /// 開這幾個網址時失敗（那一集播不出來）。
  final Set<String> failingOpens = {};

  /// 下一次開失敗，之後同一個網址照樣開得了（預先解析的網址過期）。
  bool failNextOpen = false;

  @override
  Future<void> pause() async {
    await pauseGate?.future;
    _setPlaying(false);
    await silenceGate?.future;
    volumeLog.add(null);
  }

  @override
  Future<void> seek(Duration to) async {
    await seekGate?.future;
    position = to;
  }

  @override
  Future<void> setSpeed(double speed) async => lastSpeed = speed;

  @override
  Future<void> setVolume(double to) async {
    if (failVolume) throw StateError('設不了音量');
    volume = to;
    volumeLog.add(to);
  }

  /// 給了就等它才停聲（停止的收尾途中）。
  Completer<void>? stopGate;

  @override
  Future<void> stop() async {
    // just_audio 一叫就回報停了，再等平台收好。
    _setPlaying(false);
    await stopGate?.future;
  }

  @override
  Future<void> dispose() async {}

  /// 播到 [at]。
  void advance(Duration at) {
    position = at;
    _position.add(at);
  }

  /// 開始或結束緩衝（等資料、沒有聲音）。
  void buffer(bool value) => _buffering.add(value);

  /// 播放途中出錯。
  void fail(Object error) => _errors.add(error);

  /// 這一集播完。
  void finish() {
    _setPlaying(false);
    _completed.add(null);
  }
}

/// 書源：每一集的音訊網址是「章節網址.mp3」，帶一個 Referer 標頭。
class FakeAudioSourceService extends BookSourceService {
  final List<String> resolved = [];

  /// 即使收到取消也等 [gate] 放行，模擬取消後才回來的書源結果。
  final List<CancelToken?> audioTokens = [];

  /// 每次解析音訊網址用的書源網址。
  final List<String> resolvedWith = [];

  /// 解析音訊網址前要等外面放行（測試載入中）。
  Completer<void>? gate;

  /// 這幾集的網址解析失敗。
  final Set<String> failing = {};

  /// 資料庫裡沒有目錄時向書源抓目錄：要等外面放行，放行時給的目錄（null 是
  /// 抓不到）。
  Completer<List<BookChapter>?>? chapterList;

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async {
    final chapters = await chapterList?.future;
    if (chapters == null) throw StateError('抓不到目錄');
    return chapters;
  }

  @override
  Future<AudioRequest> getAudioRequest(
    BookSource source,
    Book book,
    BookChapter chapter, {
    CancelToken? cancelToken,
  }) async {
    resolved.add(chapter.url);
    resolvedWith.add(source.bookSourceUrl);
    audioTokens.add(cancelToken);
    await gate?.future;
    if (failing.contains(chapter.url)) throw StateError('抓不到這一集');
    return AudioRequest(
      url: '${chapter.url}.mp3',
      headers: const {'Referer': 'https://audio.test/'},
    );
  }
}

/// 測試預設取得音訊焦點，打斷和拔耳機由測試送事件。
class FakeAudioFocusSession implements AudioFocusPlatform {
  final interruptionEvents =
      StreamController<AudioInterruptionEvent>.broadcast();
  final noisyEvents = StreamController<void>.broadcast();

  @override
  Future<bool> activate() async => true;

  @override
  Future<void> deactivate() async {}

  @override
  Stream<AudioInterruptionEvent> get interruptions => interruptionEvents.stream;

  @override
  Stream<void> get becomingNoisy => noisyEvents.stream;
}

/// 系統播放資訊：不向系統開工作階段，記下最後交出去的內容；收掉時清空。
class RecordingPlayback extends SystemPlayback {
  NowPlaying? item;
  bool? playing;
  Set<PlaybackControl>? controls;
  Duration? position;
  bool? buffering;

  /// 接手系統播放要等外面放行（真的第一次接手要等系統建好工作階段）。
  Completer<void>? startGate;

  @override
  Future<void> start() async => startGate?.future;

  @override
  void show(
    PlaybackOwner owner, {
    required NowPlaying item,
    required bool playing,
    required Set<PlaybackControl> controls,
    Duration? position,
    double speed = 1.0,
    bool buffering = false,
  }) {
    super.show(
      owner,
      item: item,
      playing: playing,
      controls: controls,
      position: position,
      speed: speed,
      buffering: buffering,
    );
    this.item = item;
    this.playing = playing;
    this.controls = controls;
    this.position = position;
    this.buffering = buffering;
  }

  @override
  void release(PlaybackOwner owner) {
    super.release(owner);
    item = null;
    playing = null;
    controls = null;
    buffering = null;
  }
}

/// 原本在播的另一方（例如朗讀）。
class OtherPlaybackOwner implements PlaybackOwner {
  int pauses = 0;

  @override
  void onPause() => pauses += 1;

  @override
  void onPlay() {}

  @override
  void onStop() {}

  @override
  void onSkipToNext() {}

  @override
  void onSkipToPrevious() {}

  @override
  void onRewind() {}

  @override
  void onFastForward() {}

  @override
  void onSeek(Duration position) {}
}

class FakeSync extends Fake implements SyncService {
  final List<String> opened = [];
  final List<String> closed = [];

  @override
  OpenBookHold openBook(Book book) {
    opened.add(book.bookUrl);
    return OpenBookHold(book.bookUrl, (_) => closed.add(book.bookUrl));
  }

  /// 要求進度優先送出的次數。
  int progressFirstRequests = 0;

  @override
  void requestSyncProgressFirst() => progressFirstRequests++;

  /// 登記成退到背景時自己送進度的閱讀器與播放器。
  final Set<Object> hideUploaders = {};

  @override
  void uploadsOnHide(Object owner, bool on) =>
      on ? hideUploaders.add(owner) : hideUploaders.remove(owner);

  /// 抓了幾次雲端進度。
  int pulls = 0;

  /// 回到前景時抓到的、另一台較新的進度；記下有沒有被記成同步過。
  PulledProgress? pulled;
  int commits = 0;

  /// 抓另一台的進度要等外面放行（測試抓的途中按了什麼）。
  Completer<void>? pullGate;

  @override
  Future<PulledProgress?> pullProgress(String bookUrl) async {
    pulls++;
    await pullGate?.future;
    return pulled;
  }
}

/// 收掉測試建的播放器與資料庫。播放器聽著整個程式共用的設定與事件，只停止
/// 不會解除，會留到下一項測試；測試中途失敗沒走到 [close] 時也照樣放掉。
class PlayerCleanup {
  PlayerCleanup(this._player, this._db) {
    addTearDown(() async {
      if (_released) return;
      _release();
      // 失敗時可能還有等不到的寫入占著資料庫，不讓它拖住下一項。
      await _db.close().timeout(const Duration(seconds: 2), onTimeout: () {});
    });
  }

  final AudiobookPlayer Function() _player;
  final AppDatabase _db;
  bool _released = false;

  void _release() {
    _released = true;
    _player().dispose();
  }

  /// 停下播放器，等最後一次進度寫完，再收掉畫面、播放器與資料庫。寫入可能從
  /// 測試的時鐘開始，也可能從真的時鐘開始，兩邊都要讓出來等，不然會互等。
  Future<void> close(WidgetTester tester) async {
    var stopped = false;
    unawaited(_player().stop().then((_) => stopped = true));
    await waitForRealWork(
      tester,
      () => stopped,
      limit: const Duration(seconds: 10),
    );
    expect(stopped, isTrue, reason: '停下播放器、存好進度');
    await tester.pumpWidget(const SizedBox());
    _release();
    await tester.runAsync(_db.close);
  }
}

/// 開書、載入這一集的讀檔與資料庫都做完了，不論成敗。
bool openedOrFailed(AudiobookPlayer player) => switch (player.phase) {
  AudiobookPhase.idle ||
  AudiobookPhase.opening ||
  AudiobookPhase.loading => false,
  _ => true,
};
