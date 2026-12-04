// 網站（website/）用的 App 畫面與短片。
//
//   flutter test --run-skipped -t screens test/screens/website_shots_test.dart
//   SHOT_ONLY=launch,reader-kraft_light flutter test --run-skipped -t screens test/screens/website_shots_test.dart
//
// 和 app_screens_test 同一套 App，書架換成像樣的書名與封面，正文畫兩段標註、
// 留一個書籤，正文照網站的排版（字大、兩側留白）。圖檔寫在
// screenshotDir/web/<名稱>.png，短片的每一格寫在 screenshotDir/web-clips/<名稱>/；
// 之後用 tool/website_preview/shots.py 縮成網站用的 webp 與 mp4。
@Tags(['screens'])
library;

import 'dart:async';
import 'dart:convert';

import 'package:night_reader/core/ai_repair/ai_repair_backups.dart';
import 'package:night_reader/core/ai_repair/ai_repair_session.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/source_probe.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/comic/local_comic_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:night_reader/features/audiobook/audiobook_page.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';
import 'package:night_reader/core/models/search/ai_find_record.dart';
import 'package:night_reader/features/search/ai_find/ai_find_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_create_source_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:path/path.dart' as p;

import '../features/audiobook/audiobook_test_doubles.dart';

import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/app_providers.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/features/book_detail/source/book_detail_change_source_provider.dart';
import 'package:night_reader/features/reader/chapter/reader_content_transformer.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/features/search/search_provider.dart';
import 'package:night_reader/features/search/widgets/search_app_bar.dart';
import 'package:night_reader/main.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/app_harness.dart';
import '../support/screenshot.dart';
import '../support/fake_ai.dart';

typedef Steps = Future<void> Function(WidgetTester tester);

Future<void> _tapText(WidgetTester tester, String text) async {
  await tester.tap(find.text(text).first, warnIfMissed: false);
  await settle(tester, const Duration(milliseconds: 900));
}

/// 點右邊留白叫出閱讀選單：那裡沒有字，不會點到標註（點到會開標註面板），
/// 九宮格的每一格預設都是叫出選單。
Future<void> _showMenu(WidgetTester tester) async {
  final size = tester.view.physicalSize / tester.view.devicePixelRatio;
  await tester.tapAt(Offset(size.width - 4, size.height / 2));
  await settle(tester, const Duration(milliseconds: 800));
  await waitForText(tester);
}

/// 等骨架換成內容。
Future<void> _waitSkeletons(WidgetTester tester) async {
  for (var i = 0; i < 100; i++) {
    if (find.byType(SkeletonShapes).evaluate().isEmpty) break;
    await settle(tester, const Duration(milliseconds: 100));
  }
  await settle(tester, const Duration(milliseconds: 800));
}

/// 讓真的時間過 [count] 次（每次 [gap]），每次之後排一格畫面：圖片解碼與
/// 背景工作要等真的時間，測試的假時鐘不會推它們。
Future<void> _passRealTime(WidgetTester tester, int count, Duration gap) async {
  for (var i = 0; i < count; i++) {
    await tester.runAsync(() => Future<void>.delayed(gap));
    await settle(tester, _ms(100));
  }
}

Future<void> _openMine(WidgetTester tester, String row) async {
  await _tapText(tester, '我的');
  await _tapText(tester, row);
  await _waitSkeletons(tester);
}

/// 錄短片：每一格（約 30 fps）存成 PNG，接在同一個資料夾裡；資料庫在真的
/// isolate 裡，每格讓出時間。
class _Recorder {
  _Recorder(this.tester, String name)
    : dir = Directory(
        '${screenshotDir.path}${Platform.pathSeparator}web-clips'
        '${Platform.pathSeparator}$name',
      ) {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
  }

  final WidgetTester tester;
  final Directory dir;
  var _frame = 0;

  static const step = Duration(milliseconds: 33);

  /// 錄 [length]；[onFrame] 在每格畫之前呼叫（這段裡的第幾格）。
  Future<void> run(Duration length, {void Function(int i)? onFrame}) async {
    final frames = length.inMilliseconds ~/ step.inMilliseconds;
    for (var i = 0; i < frames; i++) {
      onFrame?.call(i);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(step);
      await saveScreenshot(tester, 'f${'$_frame'.padLeft(4, '0')}', dir: dir);
      _frame++;
    }
  }
}

typedef _Clip = Future<void> Function(WidgetTester tester, _Recorder r);

/// 網站上的一張畫面或一段短片。[steps] 把畫面擺好（App 已經開好、在書架）；
/// 有 [clip] 時接著由它做動作、錄影，沒有就拍一張。[launch] 的短片錄的是
/// 開 App 本身。[tablet] 用平板的尺寸拍。
class _Shot {
  const _Shot(
    this.name, {
    this.steps,
    this.clip,
    this.mode = 'dark',
    this.prefs = const {},
    this.launch = false,
    this.tablet = false,
  });

  final String name;
  final Steps? steps;
  final _Clip? clip;
  final String mode;
  final Map<String, Object> prefs;
  final bool launch;
  final bool tablet;
}

const _styles = ['plain', 'paper', 'tea', 'kraft', 'bamboo', 'bean'];

Duration _ms(int ms) => Duration(milliseconds: ms);

/// 整本下載短片的書：書名、總章數、開始時下載了幾章、第幾格下載完
/// （每格 33ms：1.0、2.2、3.4、4.4 秒）。
const _downloadBooks = [
  ('夜雨聽書', 120, 104, 30),
  ('霧港來信', 86, 52, 66),
  ('山海舊聞錄', 203, 128, 102),
  ('長街燈火', 64, 8, 132),
];

final _shots = <_Shot>[
  const _Shot('launch', launch: true),
  _Shot(
    'open',
    // 先開一次再返回：測試裡第一次開書要等真的排版（手機上快得多），骨架會
    // 停很久；開過的書排版有快取，和手機上平常開書一樣。
    steps: (t) async {
      await openReader(t);
      await t.state<NavigatorState>(find.byType(Navigator).first).maybePop();
      await settle(t, _ms(1500));
    },
    clip: (t, r) async {
      await r.run(_ms(400));
      await t.tap(find.text('夜雨聽書').first);
      await r.run(_ms(5200));
    },
  ),
  for (final style in _styles)
    for (final mode in ['light', 'dark'])
      _Shot(
        'reader-${style}_$mode',
        steps: openReader,
        mode: mode,
        prefs: {PreferKey.lightStyle: style, PreferKey.darkStyle: style},
      ),
  // 測試裡不畫手機系統的狀態列，「顯示」那張和藏起來的看起來一樣，只拍藏起來的。
  _Shot(
    'statusbar-hidden',
    steps: openReader,
    prefs: const {PreferKey.readerHideStatusBar: true},
  ),
  const _Shot('covers-source', prefs: {'bookshelf_unified_covers': false}),
  const _Shot('covers-unified', prefs: {'bookshelf_unified_covers': true}),
  _Shot(
    'search',
    steps: _searchReady,
    clip: (t, r) async {
      await r.run(_ms(300));
      await t.tap(
        find.descendant(
          of: find.byType(SearchAppBar),
          matching: find.text('搜尋'),
        ),
      );
      FocusManager.instance.primaryFocus?.unfocus();
      await r.run(_ms(2400));
    },
  ),
  _Shot('sync-phone', steps: openReader),
  _Shot('sync-tablet', steps: openReader, tablet: true),
  // README 開頭卡片後面那台平板：平板縮得比手機小，字放大才和手機上的正文一樣大。
  _Shot(
    'hero-tablet',
    steps: openReader,
    tablet: true,
    prefs: {
      PreferKey.readerFontSize: 30.0,
      PreferKey.readerTitleFontSize: 36.0,
      PreferKey.readerPaddingHorizontal: 44.0,
    },
  ),
  _Shot(
    'tts',
    steps: (t) async {
      await openReader(t);
      await _showMenu(t);
      await _tapText(t, '朗讀');
      await _tapText(t, '開始朗讀');
      // 關掉朗讀面板，只留正文與正在唸的那一句。
      await t.tap(find.byIcon(Icons.close_rounded).last);
      await settle(t, _ms(900));
      // 收起閱讀選單。
      await _showMenu(t);
    },
    // 每唸完一句（約 1.2 秒）就換下一句。
    clip: (t, r) => r.run(
      _ms(4800),
      onFrame: (i) {
        if (i > 0 && i % 36 == 0) _ttsSpeechCompleted();
      },
    ),
  ),
  _Shot(
    'download',
    steps: (t) async {
      final service = DownloadService();
      service.tasks
        ..clear()
        ..addAll([
          for (final (i, (name, total, start, _)) in _downloadBooks.indexed)
            DownloadTask(
              bookUrl: 'https://www.example.com/book/dl$i/',
              bookName: name,
              totalCount: total,
              successCount: start,
              status: DownloadTask.statusDownloading,
              sortOrder: i,
            ),
        ]);
      await _openMine(t, '關於夜讀');
      await _tapText(t, '背景下載佇列');
      await _waitSkeletons(t);
    },
    // 四本以差不多的速度一起下載，一本接一本下載完，全部完成後停一下。
    // 最後一格（網站的封面、README 卡片的第一格）是四本都下載完成。
    clip: (t, r) => r.run(
      _ms(4800),
      onFrame: (i) {
        final service = DownloadService();
        for (final (n, task) in service.tasks.indexed) {
          final (_, total, start, done) = _downloadBooks[n];
          final p = (i + 1) / done;
          task.successCount = p >= 1
              ? total
              : start + ((total - start) * p).floor();
          if (task.successCount == total) {
            task.status = DownloadTask.statusCompleted;
          }
        }
        service.update();
      },
    ),
  ),
  _Shot(
    'local-toc',
    steps: (t) async {
      await openReader(t, '舊城雨季');
      await _showMenu(t);
      await _tapText(t, '目錄');
    },
  ),
  _Shot(
    'source-change',
    steps: (t) async {
      await openReader(t);
      await _showMenu(t);
      await t.tap(find.byTooltip('更多').first);
      await settle(t, _ms(700));
      await _tapText(t, '換源');
      await settle(t, _ms(1500));
      _fillChangeSource(t);
      await settle(t, _ms(800));
    },
  ),
  _Shot(
    'source-check',
    steps: (t) async {
      await t.runAsync(_seedCheckedSources);
      await _openMine(t, '書源管理');
    },
  ),
  // 閱讀紀錄與書架分組、AI 建立書源：放在改正文的情境（插圖、隱藏廣告、
  // 正文整理會刪光書籤與標註）之前；書籤、標註與分組在 setup 的 _seedShowcase 塞好。
  _Shot(
    'bookmarks',
    steps: (t) async {
      // 打開時在「統計」。
      await _openMine(t, '閱讀紀錄');
      await _tapText(t, '書籤');
    },
  ),
  _Shot(
    'highlights',
    steps: (t) async {
      await t.runAsync(_readFromChapterStart);
      await openReader(t);
      // 點第二段的底線標註（「匣面刻著三個小字：『聽雨樓』」），開標註面板。
      await t.tapAt(_highlightAt);
      await settle(t, _ms(1200));
    },
  ),
  _Shot(
    'reading-stats',
    steps: (t) async {
      await t.runAsync(_seedReadStats);
      await _openMine(t, '閱讀紀錄');
      await _waitSkeletons(t);
    },
  ),
  _Shot(
    'shelf-groups',
    steps: (t) async {
      await t.longPress(find.text('夜雨聽書').first);
      await settle(t, _ms(900));
      await _tapText(t, '加入分組');
      await _waitSkeletons(t);
    },
  ),
  _Shot(
    'ai-create-source',
    steps: (t) async {
      final settings = (await t.runAsync(() async {
        final settings = AiRepairSettings(
          await SharedPreferences.getInstance(),
        );
        await settings.save((
          baseUrl: 'https://ai.example/v1',
          apiKey: 'k',
          model: 'my-ai',
          effort: '',
        ));
        return settings;
      }))!;
      _push(
        t,
        MaterialPageRoute<void>(
          builder: (_) => AiCreateSourcePage(
            settings: settings,
            runs: RepairRuns(),
            sources: () async => const [],
          ),
        ),
      );
      await settle(t, _ms(1200));
      await _passRealTime(t, 10, _ms(30));
      await t.enterText(
        find.byType(TextField).at(0),
        'https://www.yeyu-novel.example',
      );
      await t.enterText(find.byType(TextField).at(1), '夜雨聽書');
      FocusManager.instance.primaryFocus?.unfocus();
      await settle(t, _ms(900));
    },
  ),
  _Shot(
    'illustration',
    steps: (t) async {
      await t.runAsync(_seedIllustration);
      await openReader(t);
    },
    prefs: const {PreferKey.readerShowIllustrations: true},
  ),
  // 下面三段改了正文與替換規則，放最後。
  // 選字隱藏用前後兩張，不錄短片：隱藏後的提示在測試裡會畫成方塊。
  _Shot(
    'hide-before',
    steps: (t) async {
      await t.runAsync(() => _saveChapter(2, [_hideAd, ...kParagraphs]));
      await openReader(t);
    },
  ),
  _Shot(
    'hide-after',
    steps: (t) async {
      await openReader(t);
      // 廣告是這一章第一段（章名下面，y 約 203–272），長按它的第二行。
      // 測試的手勢一放開選取就消失（App 只處理長按開始，手機上放開會留著），
      // 所以按著就點「隱藏」；取消而不是放開，放開會被當成點一下正文。
      final gesture = await t.startGesture(const Offset(200, 240));
      await settle(t, _ms(1400));
      await t.tap(find.text('隱藏').first);
      await gesture.cancel();
      // 等「已隱藏」的提示收起來。
      await settle(t, _ms(8000));
    },
  ),
  _Shot(
    'clean-before',
    steps: (t) async {
      await t.runAsync(() => _saveChapter(2, _messyParagraphs));
      await openReader(t);
    },
    prefs: const {PreferKey.readerChineseConvert: 0},
  ),
  _Shot(
    'clean-after',
    steps: (t) async {
      await t.runAsync(_seedCleanRules);
      await openReader(t);
    },
  ),
  // 下面三段各自加書或開頁，放最後，前面書架的畫面不受影響。
  _Shot(
    'comic',
    mode: 'light',
    steps: (t) async {
      final book = await t.runAsync(_seedComic);
      _push(t, BookOpenRoute(book: book!));
      await settle(t, _ms(1500));
      await _passRealTime(t, 20, _ms(50));
    },
  ),
  _Shot(
    'audiobook',
    steps: (t) async {
      final (book, player, engine) = (await t.runAsync(_seedAudiobook))!;
      _push(
        t,
        MaterialPageRoute<void>(
          builder: (_) => AudiobookPage(book: book, player: player),
        ),
      );
      await settle(t, _ms(1200));
      await _passRealTime(t, 10, _ms(50));
      engine.advance(const Duration(minutes: 8, seconds: 12));
      await settle(t, _ms(1500));
    },
  ),
  _Shot(
    'ai-repair',
    steps: (t) async {
      final session = _aiRepairSession();
      _push(
        t,
        MaterialPageRoute<void>(builder: (_) => AiRepairPage(session: session)),
      );
      await settle(t, _ms(1200));
      await _passRealTime(t, 20, _ms(30));
    },
  ),
  _Shot(
    'ai-find',
    steps: (t) async {
      _push(
        t,
        MaterialPageRoute<void>(
          builder: (_) => AiFindPage(record: _aiFindRecord()),
        ),
      );
      await settle(t, _ms(1200));
      await _passRealTime(t, 20, _ms(30));
    },
  ),
];

void _push(WidgetTester tester, Route<void> route) => unawaited(
  tester.state<NavigatorState>(find.byType(Navigator).first).push(route),
);

/// 一章正文中間夾一張插圖（夜空的畫），「顯示插圖」開著。
Future<void> _seedIllustration() async {
  const src = 'https://img.example.com/rain-night.jpg';
  final paragraphs = [...kParagraphs];
  paragraphs.insert(2, '<img src="$src">');
  await _saveChapter(2, paragraphs);
  final book = (await getIt<BookDao>().getByUrl(kBookUrl))!;
  final dir = await BookIllustrationStorage.dirFor(book);
  await Directory(dir).create(recursive: true);
  await File(BookIllustrationStorage.pathFor(dir, src)).writeAsBytes(
    await DefaultBookCover.renderPng('雨夜的書鋪', width: 960, height: 640),
  );
}

/// 本地漫畫一本：三話，每話五張（畫面用漫畫的預設封面當畫），從第一話開。
Future<Book> _seedComic() async {
  final root = await AppStoragePaths.temporaryDir();
  final work = Directory(p.join(root.path, 'web-comic', '星港夜行'));
  if (work.existsSync()) work.deleteSync(recursive: true);
  for (var c = 1; c <= 3; c++) {
    final dir = Directory(p.join(work.path, '第 $c 話'))
      ..createSync(recursive: true);
    for (var i = 1; i <= 5; i++) {
      File(p.join(dir.path, '$i.png')).writeAsBytesSync(
        await DefaultBookCover.renderPng(
          '星港夜行 $c-$i',
          width: 800,
          height: 1150,
          kind: BookSourceKind.comic,
        ),
      );
    }
  }
  final book = (await LocalComicService(
    bookDao: getIt<BookDao>(),
    chapterDao: getIt<ChapterDao>(),
  ).importPath(work.path))!;
  return book;
}

/// 有聲書一本：書源、十二集目錄，播放器用假的音訊引擎，播到第四集。
Future<(Book, AudiobookPlayer, FakeAudioEngine)> _seedAudiobook() async {
  const origin = 'https://audio.example.com';
  final book = Book(
    bookUrl: '$origin/book/1',
    origin: origin,
    originName: '夜雨聽書',
    name: '長夜將盡',
    author: '沈墨',
    type: SourceType.audio,
    chapterIndex: 4,
    charOffset: 492000,
    durChapterTitle: '第 4 集 雨夜來客',
    totalChapterNum: 12,
    isInBookshelf: true,
  );
  const titles = [
    '山城舊事',
    '渡口',
    '燈下',
    '雨夜來客',
    '空屋',
    '信',
    '北行',
    '霧散',
    '舊識',
    '歸途',
    '長夜',
    '天明',
  ];
  // 一次交易寫完：分開寫的話，第一筆寫完 App 就重新查詢，那個查詢要等
  // 測試推時鐘才做得完，後面的寫入排在它後面，永遠等不到。
  await getIt<AppDatabase>().transaction(() async {
    await getIt<BookSourceDao>().upsert(
      BookSource(
        bookSourceUrl: origin,
        bookSourceName: '夜雨聽書',
        bookSourceType: SourceType.audio,
      ),
    );
    await getIt<BookDao>().upsert(book);
    await getIt<ChapterDao>().insertChapters([
      BookChapter(
        url: '$origin/vol1',
        title: '第一卷 山城',
        isVolume: true,
        bookUrl: book.bookUrl,
        index: 0,
      ),
      for (var i = 1; i <= titles.length; i++)
        BookChapter(
          url: '$origin/ep$i',
          title: '第 $i 集 ${titles[i - 1]}',
          bookUrl: book.bookUrl,
          index: i,
        ),
    ]);
  });
  final engine = FakeAudioEngine();
  final player = AudiobookPlayer(
    engine: () => engine,
    sourceService: FakeAudioSourceService(),
    sync: FakeSync(),
    playback: RecordingPlayback(),
  );
  return (book, player, engine);
}

/// AI 修好一個正文規則壞掉的書源：試抓一次、交出，校驗通過。
AiRepairSession _aiRepairSession() {
  SourceCheckIsolateResult checked(BookSource source) {
    final healthy = source.ruleContent?.content == 'class.txt@text';
    // 真的校驗會把結論寫成書源的分組標記再傳回（修復頁照它寫「正文失效」）。
    final checked = BookSource.fromJson(source.toJson());
    if (!healthy) checked.addGroup('異常,正文失效');
    return SourceCheckIsolateResult(
      stage: healthy ? 'done' : 'content',
      message: healthy ? '校驗成功' : '正文為空',
      isHealthy: healthy,
      updatedSourceJson: checked.toJson(),
      logs: const [],
    );
  }

  const probe = SourceProbeReport(
    logs: [(10, '︾開始解析搜尋頁'), (40, '︽正文頁解析完成 (內容長度: 3214)'), (1000, '︽解析完成')],
    contentUsable: true,
    requests: ['  ← https://www.example.com/c/1 200：<div class="txt">…'],
  );
  final replies = [
    for (final action in ['test', 'submit'])
      jsonEncode({
        'action': action,
        'patch': {
          'searchUrl': '/s?q={{key}}',
          'ruleContent': {'content': 'class.txt@text'},
        },
        'note': '網站改版，正文搬到 div.txt',
      }),
  ];
  var next = 0;
  return AiRepairSession(
    source: BookSource(
      bookSourceUrl: 'https://www.example.com',
      bookSourceName: '夜雨小說網',
      searchUrl: '/s?q={{key}}',
      ruleContent: ContentRule(content: 'id.content@text'),
    ),
    service: (
      baseUrl: 'https://ai.example.com/v1',
      apiKey: 'k',
      model: 'my-model',
      effort: '',
    ),
    check: (source, _) async => checked(source),
    probe: (_, _, {start}) async => probe,
    ask: (_, _) async => fakeAiReply(replies[next++]),
    apply: (_, _) async {},
    secrets: (_) async => const {},
    backups: AiRepairBackups(),
  );
}

/// 一次找完的 AI 找書：一段描述，AI 交出的幾本與理由（封面用書架那幾張），
/// 下面露出收著的「看過沒推薦」。
AiFindRecord _aiFindRecord() {
  final covers = coverDirectory().path;
  final picks = [
    (
      '霧港來信',
      '林晚',
      '懸疑,完結',
      '86.4萬字',
      '港口小鎮接連收到寄給死者的信，主角一封封追查寄信人。詳情寫已完結，第一章從碼頭的霧寫起，節奏慢、氣氛足，合「慢一點的懸疑」。',
    ),
    (
      '山海舊聞錄',
      '青衫客',
      '古風,完結',
      '132.7萬字',
      '書生替縣衙抄錄怪談，抄著抄著發現每一則都是真事。古風、懸疑都對得上，簡介與章名看得出有收尾。',
    ),
    (
      '長街燈火',
      '周以寧',
      '古風,懸疑,完結',
      '58.1萬字',
      '更夫在長街上撿到一盞不會熄的燈，一夜一案。篇幅短，一兩個週末讀得完；簡介沒寫感情線，有沒有不確定。',
    ),
  ];
  return AiFindRecord(
    id: 'web',
    description: '下雨天想看的古風懸疑，節奏慢一點、要已經完結的',
    depth: 'normal',
    createdAt: DateTime(2026, 11, 22, 21).millisecondsSinceEpoch,
    outcome: AiFindOutcome.found,
    summary: '書架上讀完的多是古風與推理，所以先搜「古風」「懸疑」「怪談」，再用「完結」篩，每本都看過詳情。',
    tokens: 186000,
    picks: [
      for (final (i, (name, author, kind, words, reason)) in picks.indexed)
        (
          book: SearchBook(
            bookUrl: 'https://www.night.example/book/$i',
            name: name,
            author: author,
            kind: kind,
            wordCount: words,
            coverUrl: 'local://$covers${Platform.pathSeparator}${i + 1}.png',
            origin: 'https://www.night.example',
          ),
          reason: reason,
        ),
    ],
    passed: [
      for (final (i, (name, author, kind, reason)) in const [
        ('燈下白骨', '程硯', '懸疑,連載', '懸疑寫得緊，但還在連載，不合「要已經完結」。'),
        ('雨夜刀客', '秦川', '武俠,完結', '下雨天的氣氛對，但是武俠打鬥為主，懸疑只是陪襯。'),
      ].indexed)
        (
          book: SearchBook(
            bookUrl: 'https://www.night.example/passed/$i',
            name: name,
            author: author,
            kind: kind,
            coverUrl: 'local://$covers${Platform.pathSeparator}${i + 5}.png',
            origin: 'https://www.night.example',
          ),
          reason: reason,
        ),
    ],
  );
}

const _hideAd = '【夜雨小說網】請記住本站網址 yeyu-novel.example，手機閱讀更方便';

/// 網站常見的樣子：簡體，段落之間夾著廣告與「請收藏本站」這類雜訊（頁碼與
/// 「本章未完」閱讀器自己會拿掉，ADR 0071）。
const _messyParagraphs = [
  '雨是从傍晚开始下的。沈知秋撑着一把旧油纸伞，沿着青石板路慢慢走回书铺，鞋尖早已湿透。',
  '喜欢本书请收藏本站，最新章节抢先看》》》',
  '「掌柜的，今天还收书吗？」门口站着一个瘦高的少年，怀里抱着一只木匣，匣面刻着三个小字：『听雨楼』。',
  '（天才一秒记住本站地址：www.xiaoshuo-example.com 最快更新！无弹窗！）',
  '沈知秋看了他一眼，收起伞，抖落伞面上的水珠：「收。不过得先看货……你这匣子，是从哪里来的？」',
  '少年没有回答，只把木匣轻轻放在柜台上。灯火摇晃，匣盖缝隙里透出一股陈年的墨香——那是只有百年以上的松烟墨才会有的味道。',
  '手机用户请浏览阅读，更优质的阅读体验。',
  '她打开匣子，里面是一叠手抄的书稿，纸页泛黄，边角却整整齐齐。',
  '「这字迹……」沈知秋的手指停在半空，「你知道这是谁写的吗？」',
  '少年摇头：「我只知道，祖父临走前说，这匣书要交给一个肯在夜里读书的人。」',
  '窗外的雨声渐渐大了，打在屋檐上，像有人在很远的地方翻书。',
];

/// 書架上一本匯入的本地 TXT，章節是匯入時照章名自動切出來的。
Future<void> _seedLocalBook() async {
  const url = 'local://storage/emulated/0/Download/舊城雨季.txt';
  final titles = [
    '序章 雨落舊城',
    for (var i = 1; i <= 40; i++)
      '第${_cn(i)}章 ${['巷口', '舊信', '燈下', '渡口', '雨季', '茶樓', '夜車', '歸人'][i % 8]}',
  ];
  final book = Book(
    bookUrl: url,
    origin: 'local',
    originName: '本地',
    name: '舊城雨季',
    author: '本地',
    totalChapterNum: titles.length,
    durChapterTitle: titles[3],
    chapterIndex: 3,
    durChapterTime: DateTime(2026, 11, 6, 20).millisecondsSinceEpoch,
    isInBookshelf: true,
  );
  await getIt<BookDao>().upsertAll([book]);
  final chapters = [
    for (final (i, title) in titles.indexed)
      BookChapter(url: '$url#$i', title: title, bookUrl: url, index: i),
  ];
  await getIt<ChapterDao>().insertChapters(chapters);
  final store = ReaderChapterContentStore(
    chapterDao: getIt<ChapterDao>(),
    contentDao: getIt<ReaderChapterContentDao>(),
  );
  for (final chapter in chapters.take(8)) {
    await store.saveRawContent(
      book: book,
      chapter: chapter,
      content: kParagraphs.join('\n'),
      saveChapterMetadata: false,
    );
  }
}

String _cn(int n) {
  const digits = '零一二三四五六七八九';
  if (n < 10) return digits[n];
  final tens = n ~/ 10, ones = n % 10;
  return '${tens == 1 ? '' : digits[tens]}十${ones == 0 ? '' : digits[ones]}';
}

Future<void> _saveChapter(int index, List<String> paragraphs) async {
  ReaderContentTransformWorker.instance.stop();
  // 示範的標註與書籤照原本的正文定位，換了正文就會畫錯地方。
  final highlights = getIt<HighlightDao>();
  await highlights.deleteByIds((await highlights.getAll()).map((h) => h.id));
  final bookmarks = getIt<BookmarkDao>();
  await bookmarks.deleteByIds((await bookmarks.getAll()).map((b) => b.id));
  // 從這一章開頭讀起：前面的情境開過這本書會記住別的位置（連同往上捲了幾
  // 像素與位置錨點），畫面就對不上，長按的座標會落在段落之間的空白。
  final book = (await getIt<BookDao>().getByUrl(kBookUrl))!.copyWith(
    chapterIndex: index,
    charOffset: 0,
    visualOffsetPx: 0,
  )..readerAnchorJson = null;
  await getIt<BookDao>().upsertAll([book]);
  final chapter = (await getIt<ChapterDao>().getByBook(kBookUrl))[index];
  await ReaderChapterContentStore(
    chapterDao: getIt<ChapterDao>(),
    contentDao: getIt<ReaderChapterContentDao>(),
  ).saveRawContent(
    book: book,
    chapter: chapter,
    content: paragraphs.join('\n'),
    saveChapterMetadata: false,
    // 這一章 setup 時已經存過正文；沒指定換掉時只補沒有的章（ADR 0080）。
    replaceStored: true,
  );
}

Future<void> _seedCleanRules() async {
  ReaderContentTransformWorker.instance.stop();
  await getIt<ReplaceRuleDao>().upsertAll([
    ReplaceRule(id: 101, name: '收藏本站', pattern: r'喜欢本书请收藏.*', order: 1),
    ReplaceRule(id: 102, name: '記住網址', pattern: r'（天才一秒.*?）', order: 2),
    ReplaceRule(id: 103, name: '手機用戶', pattern: r'手机用户请浏览.*', order: 3),
  ]);
}

/// 換源面板搜完之後，換成幾個書源都找到這本書的樣子。測試連不上網路，
/// 面板自己搜的每個書源都會失敗、清掉結果，所以等它搜完再把結果放進去。
void _fillChangeSource(WidgetTester tester) {
  final provider = Provider.of<BookDetailChangeSourceProvider>(
    tester.element(find.text('更換來源')),
    listen: false,
  );
  provider
    ..allResults = [
      for (final (url, name, words, latest, time) in [
        (kOrigin, '示範書源', '128.6萬字', kChapterTitles.last, 420),
        ('https://www.sample.org', '常用書源', '128.6萬字', kChapterTitles.last, 610),
        (
          'https://www.night.example',
          '松煙閣',
          '128.5萬字',
          kChapterTitles.last,
          880,
        ),
        (
          'https://www.rain.example',
          '聽雨文庫',
          '127.9萬字',
          '第119章 書頁之間（119）',
          1320,
        ),
      ])
        SearchBook(
          bookUrl: '$url/book/yeyu',
          name: '夜雨聽書',
          author: '沈知秋',
          kind: '仙俠,連載',
          wordCount: words,
          latestChapterTitle: latest,
          origin: url,
          originName: name,
          respondTime: time,
        ),
    ]
    ..status = '搜尋完成'
    ..applyFilter('');
}

/// 書源管理裡校驗過的一組書源：幾個正常，幾個標出失效的原因。
Future<void> _seedCheckedSources() async {
  await getIt<BookSourceDao>().upsertAll([
    for (final (url, name, group, error) in [
      ('https://www.night.example', '松煙閣', '常用', null),
      ('https://www.rain.example', '聽雨文庫', '常用', null),
      ('https://a.example', '晨光書屋', '異常,搜尋失效', '搜尋結果是空的'),
      ('https://b.example', '雲間小說', '異常,需要登入', null),
      ('https://c.example', '舊港文庫', '異常,網站失效', '網域查不到'),
      ('https://d.example', '北窗書局', '異常,正文失效', '正文是空的'),
      ('https://e.example', '星河書海', '', null),
    ])
      BookSource(
        bookSourceUrl: url,
        bookSourceName: name,
        bookSourceGroup: group,
        bookSourceComment: error == null ? null : '// Error: $error',
        lastUpdateTime: DateTime(2026, 11, 6, 21).millisecondsSinceEpoch,
      ),
  ]);
}

/// 搜尋「夜」：兩個書源各回幾本，同一本書從兩個書源回來合併成一張卡。
/// 書源的回應從記憶體給（同 search_frame_budget_test）。
const _searchAnswers = {
  kOrigin: [
    ('夜雨聽書', '沈知秋', '第一百二十章 書頁之間'),
    ('長夜行舟', '林晚', '第八十六章 渡口'),
    ('夜航船記', '青衫客', '第四十二章 潮聲'),
    ('守夜人手記', '周以寧', '第二百零三章 燈'),
  ],
  'https://www.sample.org': [
    ('夜雨聽書', '沈知秋', '第一百二十章 書頁之間'),
    ('春夜喜雨', '沈默', '第十九章 隨風'),
    ('夜行者', '陸遠', '第六十章 天亮以前'),
  ],
};

Future<List<SearchBook>> _searchLoader(
  BookSource source,
  String key, {
  CancelToken? cancelToken,
  int page = 1,
}) => Future.delayed(const Duration(milliseconds: 200), () {
  final answers = _searchAnswers[source.bookSourceUrl] ?? const [];
  return [
    for (final (i, (name, author, latest)) in answers.indexed)
      SearchBook(
        bookUrl: '${source.bookSourceUrl}/book/$name',
        name: name,
        author: author,
        kind: '連載',
        wordCount: '${80 + i * 37}.2萬字',
        latestChapterTitle: latest,
        origin: source.bookSourceUrl,
        originName: source.bookSourceName,
      ),
  ];
});

/// 搜尋頁換成上面那組書源回應，主題沿用 App 這次的主題；打好「夜」、
/// 還沒按搜尋（短片從按下搜尋開始錄）。
Future<void> _searchReady(WidgetTester tester) async {
  final theme = Theme.of(tester.element(find.byType(Scaffold).first));
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ChangeNotifierProvider(
                  create: (context) => SearchProvider(
                    entrance: TransitionSettled.entered(context),
                    searchLoader: _searchLoader,
                  ),
                  child: const SearchView(),
                ),
              ),
            ),
            child: const Text('打開搜尋'),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await _tapText(tester, '打開搜尋');
  final provider = Provider.of<SearchProvider>(
    tester.element(find.byType(SearchView)),
    listen: false,
  );
  await tester.runAsync(() => provider.ready);
  await tester.enterText(find.byType(TextField), '夜');
  await settle(tester, const Duration(milliseconds: 300));
}

Future<void> _seedShowcase() async {
  await getIt<BookSourceDao>().upsertAll([
    BookSource(bookSourceUrl: kOrigin, bookSourceName: '示範書源'),
    BookSource(
      bookSourceUrl: 'https://www.sample.org',
      bookSourceName: '常用書源',
      bookSourceGroup: '常用',
    ),
  ]);
  final dao = getIt<BookDao>();
  final names = [
    ('霧港來信', '林晚'),
    ('山海舊聞錄', '青衫客'),
    ('長街燈火', '周以寧'),
    ('星河彼岸', '陸遠'),
    ('北窗夜話', '沈默'),
  ];
  final books = await dao.getInBookshelf();
  await dao.upsertAll([
    for (final book in books)
      if (book.name == '夜雨聽書')
        book.copyWith(originName: '示範書源')
      else
        book.copyWith(
          name:
              names[(int.parse(book.bookUrl.split('/')[4]) - 2000) %
                      names.length]
                  .$1,
          author:
              names[(int.parse(book.bookUrl.split('/')[4]) - 2000) %
                      names.length]
                  .$2,
          originName: '示範書源',
        ),
  ]);
  final text = chapterText(2);
  int at(String quote) => text.indexOf(quote);
  const q1 = '匣蓋縫隙裡透出一股陳年的墨香';
  const q2 = '匣面刻著三個小字：『聽雨樓』';
  await getIt<HighlightDao>().upsertAll([
    Highlight(
      id: 1,
      bookName: '夜雨聽書',
      bookAuthor: '沈知秋',
      chapterIndex: 2,
      chapterTitle: kChapterTitles[2],
      charOffset: at(q1) + 12,
      quote: q1,
      note: '松煙墨的味道，後面還會再出現。',
    ),
    Highlight(
      id: 2,
      bookName: '夜雨聽書',
      bookAuthor: '沈知秋',
      chapterIndex: 2,
      chapterTitle: kChapterTitles[2],
      charOffset: at(q2) + 9,
      quote: q2,
      color: HighlightColor.blue,
      style: HighlightStyle.underline,
      note: '書鋪的匾也是這三個字，少年怎麼會知道？',
    ),
  ]);
  const b1 = '少年搖頭：「我只知道，祖父臨走前說，這匣書要交給一個肯在夜裡讀書的人。」';
  await getIt<BookmarkDao>().upsertAll([
    Bookmark(
      id: 3,
      bookName: '夜雨聽書',
      bookAuthor: '沈知秋',
      chapterIndex: 2,
      chapterTitle: kChapterTitles[2],
      charOffset: at(b1) + 16,
      excerpt: b1,
    ),
    // 閱讀紀錄的書籤：別本書的，不畫在閱讀器拍的那一章。編號是留下的時間，
    // 新的在上。
    for (final (i, (name, author, chapter, title, excerpt)) in [
      ('霧港來信', '林晚', 11, '第十二章 無人認領的信', '信封上的郵戳是三年前的，收信人卻是昨天才搬進來的我。'),
      ('霧港來信', '林晚', 27, '第二十八章 霧笛', '霧笛響了三聲，碼頭上的人都停下來，像在等誰回答。'),
      ('山海舊聞錄', '青衫客', 4, '第五章 夜半抄經', '他抄到第七則時，硯台裡的墨忽然自己動了一下。'),
    ].indexed)
      Bookmark(
        id: DateTime(2026, 11, 20 - i, 22).millisecondsSinceEpoch * 1000,
        bookName: name,
        bookAuthor: author,
        chapterIndex: chapter,
        chapterTitle: title,
        excerpt: excerpt,
      ),
  ]);
  // 書架分組：三組，「夜雨聽書」同時在兩組。書架沒有分組列，畫面不變。
  final groups = getIt<BookGroupDao>();
  for (final (i, name) in ['追更中', '古風', '睡前讀'].indexed) {
    await groups.upsert(
      BookGroup(groupId: 1 << i, groupName: name, order: i, syncId: 'web-$i'),
    );
  }
  final shelf = await dao.getInBookshelf();
  await dao.upsertAll([
    for (final book in shelf)
      if (book.name == '夜雨聽書')
        book.copyWith(group: 1 | 4)
      else if (book.name == '山海舊聞錄' || book.name == '長街燈火')
        book.copyWith(group: 2),
  ]);
}

/// 閱讀統計：今天、這幾天與更早讀的幾段，加一本有聲書的收聽（統計照記錄裡
/// 的書名算，有聲書不必在書架上）。時間照現在算，今天與本週才有數字。前面
/// 的情境開過書會記下幾秒，先清掉。
Future<void> _seedReadStats() async {
  final now = DateTime.now();
  final records = getIt<ReadRecordDao>();
  await records.clearAll();
  final audio = BookSourceKind.audio.recordName('長夜將盡');
  for (final (name, daysAgo, minutes) in [
    ('山海舊聞錄', 18, 95),
    ('霧港來信', 9, 130),
    ('夜雨聽書', 4, 70),
    (audio, 3, 50),
    ('霧港來信', 1, 65),
    (audio, 0, 25),
    ('夜雨聽書', 0, 38),
  ]) {
    final end = now.subtract(Duration(days: daysAgo, minutes: 5));
    await records.recordReadActivity(
      bookName: name,
      startedAt: end.subtract(Duration(minutes: minutes)),
      stoppedAt: end,
    );
  }
}

/// 從「夜雨聽書」第三章開頭讀起，不動標註與書籤（同 [_saveChapter]：前面的
/// 情境開過這本書會記住別的位置，點標註的座標就對不上）。
Future<void> _readFromChapterStart() async {
  final book = (await getIt<BookDao>().getByUrl(kBookUrl))!.copyWith(
    chapterIndex: 2,
    charOffset: 0,
    visualOffsetPx: 0,
  )..readerAnchorJson = null;
  await getIt<BookDao>().upsertAll([book]);
}

/// 第三章開頭時，底線標註「匣面刻著三個小字：『聽雨樓』」在畫面上的位置。
const _highlightAt = Offset(260, 390);

/// 網站上手機縮得小，正文照 App 預設排會字小、貼邊；拍網站用的畫面時字放大、
/// 兩側留白、行距放寬。
const _webTypography = <String, Object>{
  PreferKey.readerFontSize: 22.0,
  PreferKey.readerTitleFontSize: 26.0,
  PreferKey.readerPaddingHorizontal: 30.0,
  PreferKey.readerLineHeight: 1.55,
  PreferKey.readerParagraphSpacing: 0.5,
};

/// 網站上的手機：和 iPhone 一樣寬、矮一些（393×760、3 倍，1179×2280），
/// 太長看起來像遙控器。頂端是鏡頭挖孔那一條，高 27（照維護者的手機；隱藏
/// 狀態列時頁首在這一條裡），底部手勢條 16。
const _phoneSize = Size(393, 760);

void _setUpPhone(WidgetTester tester) {
  const ratio = 3.0;
  setUpScreenshot(tester, size: _phoneSize, devicePixelRatio: ratio);
  _usePhone(tester);
}

void _usePhone(WidgetTester tester) {
  const ratio = 3.0;
  tester.view
    ..devicePixelRatio = ratio
    ..physicalSize = _phoneSize * ratio;
  const padding = FakeViewPadding(top: 27 * ratio, bottom: 16 * ratio);
  tester.view.padding = padding;
  tester.view.viewPadding = padding;
}

/// 維護者的 12.1 吋平板，直拿（800×1280、2 倍）。
void _useTablet(WidgetTester tester) {
  const ratio = 2.0;
  tester.view
    ..devicePixelRatio = ratio
    ..physicalSize = const Size(800, 1280) * ratio;
  const padding = FakeViewPadding(top: 24 * ratio, bottom: 16 * ratio);
  tester.view.padding = padding;
  tester.view.viewPadding = padding;
}

/// 開 App 並錄下進場（同 [pumpApp]，但每一格都存下來）。
Future<void> _recordLaunch(WidgetTester tester) async {
  PunctuationInk.resetForTest(measure: false);
  addTearDown(PunctuationInk.resetForTest);
  await tester.pumpWidget(
    MultiProvider(
      providers: AppProviders.providers,
      child: const NightReaderApp(),
    ),
  );
  await _Recorder(tester, 'launch').run(_ms(3000));
  await settle(tester, const Duration(milliseconds: 500));
}

/// 朗讀：手機有中文語音，`speak` 成功（每句唸完由短片自己送「唸完」）。
/// 長按選字：原生斷詞把整段廣告當成一個詞。
void _mockPhoneServices() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (
    call,
  ) async {
    switch (call.method) {
      case 'getLanguages':
        return ['zh-TW', 'zh-CN'];
      case 'getVoices':
        return const [];
      case 'getEngines':
        return const [];
      case 'isLanguageAvailable':
        return true;
    }
    return 1;
  });
  messenger.setMockMethodCallHandler(
    const MethodChannel('com.inkpage.reader/word_segmenter'),
    (call) async {
      final args = call.arguments as Map;
      final text = args['text'] as String;
      final offset = args['offset'] as int;
      // 畫面上的字經過標點整理（【】變成「」），整段有網址就整段選起來。
      if (text.contains('yeyu-novel.example')) return [0, text.length];
      return [offset, offset + 1];
    },
  );
}

void main() {
  setUpAll(loadScreenshotFonts);
  final only = Platform.environment['SHOT_ONLY']?.split(',');
  final webDir = Directory('${screenshotDir.path}${Platform.pathSeparator}web');

  testWidgets('website shots', timeout: const Timeout(Duration(minutes: 40)), (
    tester,
  ) async {
    _setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
      await _seedShowcase();
      await seedCovers(coverDirectory());
      await _seedLocalBook();
    });
    _mockPhoneServices();
    for (final s in _shots) {
      if (only != null && !only.contains(s.name)) continue;
      s.tablet ? _useTablet(tester) : _usePhone(tester);
      await tester.runAsync(
        () => resetPrefs({
          // 照 App 的預設玻璃（測試環境預設用霧面）。
          PreferKey.glassStrength: GlassStrength.defaultStrength.name,
          'themeMode': s.mode,
          ..._webTypography,
          ...s.prefs,
        }),
      );
      if (s.launch) {
        await _recordLaunch(tester);
      } else {
        await pumpApp(tester);
        await s.steps?.call(tester);
        if (s.clip case final clip?) {
          await clip(tester, _Recorder(tester, s.name));
          // ignore: avoid_print
          print('CLIP ${s.name}');
        } else {
          await _passRealTime(tester, 20, _ms(30));
          final file = await saveScreenshot(tester, s.name, dir: webDir);
          // ignore: avoid_print
          print('SHOT ${file.path}');
        }
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester, const Duration(milliseconds: 300));
    }
    _usePhone(tester);
    // 測試裡沒有網路，書架自動下載排進去的書永遠下載不完，下載排程每秒檢查
    // 一次、不會自己停；清空佇列，它下一次檢查就結束。
    DownloadService().tasks.clear();
    await tester.pump(const Duration(minutes: 1));
  });
}

/// 朗讀引擎念完一句：和手機上一樣由 flutter_tts 的頻道送來。
void _ttsSpeechCompleted() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        'flutter_tts',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('speak.onComplete'),
        ),
        (_) {},
      );
}
