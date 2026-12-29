// 換集與網址過期時接著播：真的播放引擎（just_audio）播完一集時仍算「播著」、
// 由播放器叫它停，開下一集時回報在等資料；系統播放資訊這段時間不能變成暫停，
// 不然 Android 會收掉前景服務與喚醒鎖，螢幕關著時可能就停在換集。
import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/playback/audio_focus.dart';
import 'package:night_reader/core/playback/system_playback.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/settle_io.dart';
import 'audiobook_test_doubles.dart';

/// 照 just_audio 的回報順序：播完不自己變成停，開檔時先回報在等資料。
class _DeviceLikeEngine extends FakeAudioEngine {
  final _done = StreamController<void>.broadcast(sync: true);

  @override
  Stream<void> get completedStream => _done.stream;

  @override
  void finish() => _done.add(null);

  @override
  Future<void> open(
    Uri uri, {
    Map<String, String> headers = const {},
    Duration start = Duration.zero,
  }) async {
    buffer(true);
    await super.open(uri, headers: headers, start: start);
    buffer(false);
  }
}

/// 照順序記下交給系統的「播著／停著」，連續相同的只記一次。
class _PlaybackLog extends RecordingPlayback {
  final List<bool> states = [];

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
    if (states.isEmpty || states.last != playing) states.add(playing);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _DeviceLikeEngine engine;
  late FakeAudioSourceService source;
  late _PlaybackLog playback;
  late AudiobookPlayer player;
  late Book book;
  late DateTime clock;
  late FakeAudioFocusSession focusSession;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    clock = DateTime(2026, 12, 1, 8);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final sourceDao = BookSourceDao(db);
    await sourceDao.upsert(
      BookSource(
        bookSourceUrl: 'https://audio.test',
        bookSourceName: '聽書',
        bookSourceType: SourceType.audio,
      ),
    );
    book = Book(
      bookUrl: 'https://audio.test/book/1',
      origin: 'https://audio.test',
      name: '長夜將盡',
      author: '沈墨',
      type: SourceType.audio,
    );
    await BookDao(db).upsert(book);
    await ChapterDao(db).insertChapters([
      for (var i = 0; i < 3; i++)
        BookChapter(
          url: 'https://audio.test/ep$i',
          title: '第 $i 集',
          bookUrl: book.bookUrl,
          index: i,
        ),
    ]);
    engine = _DeviceLikeEngine();
    source = FakeAudioSourceService();
    playback = _PlaybackLog();
    player = AudiobookPlayer(
      engine: () => engine,
      bookDao: BookDao(db),
      chapterDao: ChapterDao(db),
      sourceDao: sourceDao,
      sourceService: source,
      sync: FakeSync(),
      playback: playback,
      audioFocus: AudioFocus(platform: focusSession = FakeAudioFocusSession()),
      now: () => clock,
    );
  });

  tearDown(() async {
    await pumpEventQueue();
    player.dispose();
    await db.close();
  });

  Future<void> opened(int count) =>
      waitUntil(() => engine.opened.length >= count, '開第 $count 次');

  Future<void> listening() async {
    await player.open(book);
    await pumpEventQueue();
    expect(player.playing, isTrue);
    playback.states.clear();
  }

  group('換集時系統播放資訊一直是播著', () {
    test('播完自動接下一集，查網址要等時也一樣', () async {
      await listening();
      await waitUntil(() => source.resolved.length == 2, '預先查下一集');
      engine.finish();
      await opened(2);
      await waitUntil(() => player.playing, '下一集開始播');
      await pumpEventQueue();

      expect(player.chapterIndex, 1);
      expect(playback.item?.title, '第 1 集');
      expect(playback.states, [true]);
    });

    test('在鎖定畫面按下一集', () async {
      await listening();
      player.onSkipToNext();
      await opened(2);
      await waitUntil(() => player.playing && player.chapterIndex == 1, '換集');
      await pumpEventQueue();
      expect(playback.states, [true]);
    });

    test('換集途中按了暫停：馬上回報暫停，載好也不出聲', () async {
      await listening();
      source.gate = Completer<void>();
      final switching = player.playChapter(2);
      await waitUntil(() => player.phase == AudiobookPhase.loading, '載入選的那一集');
      player.onPause();
      await pumpEventQueue();
      expect(playback.playing, isFalse);
      source.gate!.complete();
      await switching;
      await pumpEventQueue();
      expect(player.phase, AudiobookPhase.paused);
      expect(playback.playing, isFalse);
    });

    test('換集途中拔了耳機：載好也不從喇叭出聲', () async {
      await listening();
      source.gate = Completer<void>();
      final switching = player.playChapter(2);
      await waitUntil(() => player.phase == AudiobookPhase.loading, '載入選的那一集');
      focusSession.noisyEvents.add(null);
      await pumpEventQueue();
      expect(playback.playing, isFalse);
      source.gate!.complete();
      await switching;
      await pumpEventQueue();
      expect(player.phase, AudiobookPhase.paused);
      expect(engine.playing, isFalse);
    });

    test('下一集播不出來：回報暫停', () async {
      await listening();
      source.failing.add('https://audio.test/ep2');
      await player.playChapter(2);
      await pumpEventQueue();
      expect(player.phase, AudiobookPhase.failed);
      expect(playback.playing, isFalse);
      expect(playback.buffering, isFalse);
    });

    test('暫停中換集：還沒出聲前不說播著', () async {
      await listening();
      await player.pause();
      playback.states.clear();
      source.gate = Completer<void>();
      final switching = player.playChapter(2);
      await waitUntil(() => player.phase == AudiobookPhase.loading, '載入選的那一集');
      await pumpEventQueue();
      expect(playback.playing, isFalse);
      source.gate!.complete();
      await switching;
      expect(playback.playing, isTrue);
    });
  });

  group('網址放到過期', () {
    test('暫停三小時後再播，伺服器不再給資料：重新要網址，從停下的地方接著播', () async {
      await listening();
      const stopped = Duration(minutes: 4);
      engine.advance(stopped);
      await player.pause();
      clock = clock.add(const Duration(hours: 3));
      final asked = source.resolved.where((url) => url.endsWith('ep0')).length;

      // 真的引擎倒退時就向伺服器要資料：出錯了，那一次倒退也不會完成。
      engine.seekGate = Completer<void>();
      unawaited(player.play());
      await pumpEventQueue();
      expect(engine.playing, isFalse);
      engine.fail(StateError('Source error'));
      await opened(2);
      await waitUntil(() => player.playing, '重開後接著播');
      await pumpEventQueue();

      expect(player.error, isNull);
      expect(
        source.resolved.where((url) => url.endsWith('ep0')),
        hasLength(asked + 1),
      );
      // 停久了倒退 10 秒，和按播放重載時一樣。
      expect(engine.opened.last.$2, stopped - AudiobookPlayer.skipStep);
      expect(
        (await BookDao(db).getByUrl(book.bookUrl))!.charOffset,
        stopped.inMilliseconds,
      );
    });

    test('重新要來的網址照樣播不了：停下、寫原因，不一直重試', () async {
      await listening();
      clock = clock.add(const Duration(hours: 1));
      engine.fail(StateError('Source error'));
      await opened(2);
      await waitUntil(() => player.playing, '重開');
      engine.fail(StateError('Source error'));
      await pumpEventQueue();

      expect(player.phase, AudiobookPhase.failed);
      expect(engine.opened, hasLength(2));
    });

    test('剛要來的網址播不了：照舊停下，不自動重試', () async {
      await listening();
      engine.fail(StateError('Source error'));
      await pumpEventQueue();
      expect(player.phase, AudiobookPhase.failed);
      expect(engine.opened, hasLength(1));
    });

    test('暫停中才出錯：不自己打書源，按播放才重載', () async {
      await listening();
      await player.pause();
      clock = clock.add(const Duration(hours: 1));
      engine.fail(StateError('Source error'));
      await pumpEventQueue();
      expect(player.phase, AudiobookPhase.failed);
      expect(engine.opened, hasLength(1));
    });

    test('拔掉耳機停下後才出錯：不自己又播起來', () async {
      await listening();
      clock = clock.add(const Duration(hours: 1));
      await engine.pause();
      engine.fail(StateError('Source error'));
      await pumpEventQueue();
      expect(player.phase, AudiobookPhase.failed);
      expect(engine.playing, isFalse);
      expect(engine.opened, hasLength(1));
    });

    test('一集很長、播到一半網址過期：不停下，從那裡接著播', () async {
      await listening();
      clock = clock.add(const Duration(minutes: 40));
      engine.advance(const Duration(minutes: 40));
      playback.states.clear();
      engine.fail(StateError('Source error'));
      await opened(2);
      await waitUntil(() => player.playing, '重開後接著播');
      await pumpEventQueue();
      expect(engine.opened.last.$2, const Duration(minutes: 40));
      expect(playback.states, [true]);
    });

    test('重新要網址時手機沒有網路：停下，連上後照原本的意思接著播', () async {
      await listening();
      clock = clock.add(const Duration(hours: 1));
      source.failing.add('https://audio.test/ep0');
      engine.fail(StateError('Source error'));
      await waitUntil(() => player.phase == AudiobookPhase.failed, '停下');
      await pumpEventQueue();
      expect(playback.playing, isFalse);
      expect(playback.buffering, isFalse);
      source.failing.clear();
      await player.retryFailed(resume: true);
      expect(player.playing, isTrue);
    });
  });
}
