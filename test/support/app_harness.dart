// 整個 App 的截圖環境：記憶體資料庫＋真的 DAO＋假資料，畫出來的就是 App
// 實際的頁面（閱讀器走真的排版引擎）。

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show CustomScrollView, Widget;
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:night_reader/shared/shelf_look.dart';
import 'package:night_reader/shared/widgets/glass/tab_bar_look.dart';
import 'package:night_reader/app_providers.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/cache_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/cookie_dao.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/read_book_print_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/chapter_trace_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/database/dao/search_history_dao.dart';
import 'package:night_reader/core/database/dao/search_keyword_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_unavailable_message.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/view/viewport_commands.dart'
    show pageTurnDistance;
import 'package:night_reader/features/reader/text_view/view/reader_scroll_controller.dart';
import 'package:night_reader/features/reader/features/settings/reader_info_item.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/playback/tts_service.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/reader/chapter/reader_content_transformer.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/widgets/skeleton/launch_entrance.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/main.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';

import 'reader_menu.dart';
import 'screenshot.dart';

import 'reader_ready.dart' show visibleReaderBlocks;
import 'picture_bytes.dart';

const kBookUrl = 'https://www.example.com/book/1024/';
const kOrigin = 'https://www.example.com';

final kParagraphs = <String>[
  '雨是從傍晚開始下的。沈知秋撐著一把舊油紙傘，沿著青石板路慢慢走回書鋪，鞋尖早已濕透。',
  '「掌櫃的，今天還收書嗎？」門口站著一個瘦高的少年，懷裡抱著一只木匣，匣面刻著三個小字：『聽雨樓』。',
  '沈知秋看了他一眼，收起傘，抖落傘面上的水珠：「收。不過得先看貨……你這匣子，是從哪裡來的？」',
  '少年沒有回答，只把木匣輕輕放在櫃臺上。燈火搖晃，匣蓋縫隙裡透出一股陳年的墨香——那是只有百年以上的松煙墨才會有的味道。',
  '她打開匣子，裡面是一疊手抄的書稿，紙頁泛黃，邊角卻整整齊齊。第一頁寫著「卷一．夜讀」，落款是民國 23 年，旁邊還用鉛筆補了一行英文：For the one who reads at night.',
  '「這字跡……」沈知秋的手指停在半空，「你知道這是誰寫的嗎？」',
  '少年搖頭：「我只知道，祖父臨走前說，這匣書要交給一個肯在夜裡讀書的人。」',
  '窗外的雨聲漸漸大了，打在屋簷上，像有人在很遠的地方翻書。沈知秋把書稿一頁一頁攤開，燈下的字句彷彿活了過來，一行接著一行，從紙面上緩緩浮起。',
  '她忽然明白，這不是一部普通的書稿。每一頁的頁腳都畫著一個小小的記號，有時是一彎新月，有時是一盞油燈，有時只是一個圓點，像是誰在提醒後來的讀者：讀到這裡，可以歇一歇了。',
  '「你今晚住哪裡？」她問。',
  '「還沒想好。」',
  '「那就留下來吧。」沈知秋把燈芯挑亮了一些，「後頭有間空房，被褥是新曬過的。明天一早，我們一起把這匣書從頭讀一遍。」',
  '少年愣了一下，終於笑了。那是他走進書鋪以來，第一次露出笑容。',
];

String chapterText(int index) =>
    [for (var round = 0; round < 3; round++) ...kParagraphs].join('\n');

final kChapterTitles = <String>[
  '第一章 雨夜來客',
  '第二章 聽雨樓',
  '第三章 松煙墨',
  '第四章 頁腳的月亮',
  '第五章 民國二十三年',
  '第六章 祖父的信',
  '第七章 夜讀之人',
  '第八章 天亮以前',
  for (var i = 9; i <= 120; i++) '第$i章 書頁之間（$i）',
];

late AppDatabase _db;

/// 上一個測試開的資料庫，下一次 [setUpApp] 開新的之前關掉；不關的話 drift
/// 每個測試都警告同一個資料庫類別開了好幾次，記憶體裡的資料庫也一直留著。
AppDatabase? _openDb;

/// 關檔失敗時不能接著測升級，否則資料可能還在前一次連線裡。
Future<void> closeAppDatabase() async {
  await _openDb?.close().timeout(const Duration(seconds: 10));
  _openDb = null;
}

/// 這個測試的資料庫開在另一個 isolate（[setUpApp] 的 `databaseInIsolate`）。
var _databaseInIsolate = false;

/// 註冊 App 的所有服務，資料庫換成記憶體。放在每個 testWidgets 開頭，包在
/// `tester.runAsync` 裡。
///
/// 量幀預算與錄動畫的測試給 [databaseInIsolate]：資料庫和 App 一樣開在另一個
/// isolate（drift 的 `DriftIsolate`），SQL 不佔主執行緒，量到的只有送查詢、
/// 收結果；回覆要等真實時間，量測本來就每幀讓出真實時間（`recordFrames` 的
/// `realAsync`）。其他測試的資料庫在主執行緒、查詢當下就做完，不必等真實
/// 時間，結果不隨電腦快慢變。
Future<void> setUpApp({
  Map<String, Object> prefs = const {},
  bool databaseInIsolate = false,
  // 需要關檔、升級、重開的旅程才注入磁碟上的資料庫。
  NativeDatabase Function()? openDatabase,
}) async {
  assert(openDatabase == null || !databaseInIsolate);
  await getIt.reset();
  // 整個程式共用、存著 future 的東西，上一個測試留下的會在上一個測試的
  // zone 裡通知等的人，那個假時鐘已經沒人推動，這個測試開書就一直等不到
  // 正文：正文轉換的 worker，與 rootBundle 快取的字典字串。
  ReaderContentTransformWorker.instance.stop();
  rootBundle.clear();
  _databaseInIsolate = databaseInIsolate;
  SharedPreferences.setMockInitialValues(_harnessPrefs(prefs));
  // 分頁列的樣子與換頁動畫是整個程式共用的，照這個測試的偏好重讀，不帶著
  // 上一個測試選的（App 在 main.dart 第一幀前讀）。
  TabBarLook.restore(await SharedPreferences.getInstance());
  AppPageTransition.restore(await SharedPreferences.getInstance());
  // 同步服務是整個程式共用的，記著上一個測試的偏好設定與執行狀態。
  SyncService.instance = SyncService();
  // 上一個測試失敗時可能還有沒收完的查詢，關檔會一直等；不讓它拖住這一個。
  await _openDb?.close().timeout(const Duration(seconds: 10), onTimeout: () {});
  _db = _openDb = databaseInIsolate
      // 只有這一個連線：關掉時 drift isolate 跟著結束，不留到下一個測試。
      ? AppDatabase.connected(
          await (await DriftIsolate.spawn(NativeDatabase.memory))
              .connect(singleClientMode: true),
        )
      : AppDatabase.forTesting(openDatabase?.call() ?? NativeDatabase.memory());
  getIt
    ..registerSingleton<Logger>(Logger(level: Level.off))
    ..registerSingleton<AppDatabase>(_db)
    ..registerLazySingleton<BookDao>(() => BookDao(_db))
    ..registerLazySingleton<BookSourceDao>(() => BookSourceDao(_db))
    ..registerLazySingleton<ChapterDao>(() => ChapterDao(_db))
    ..registerLazySingleton<BookGroupDao>(() => BookGroupDao(_db))
    ..registerLazySingleton<CacheDao>(() => CacheDao(_db))
    ..registerLazySingleton<CookieDao>(() => CookieDao(_db))
    ..registerLazySingleton<DownloadDao>(() => DownloadDao(_db))
    ..registerLazySingleton<ReadRecordDao>(() => ReadRecordDao(_db))
    ..registerLazySingleton<BookmarkDao>(() => BookmarkDao(_db))
    ..registerLazySingleton<HighlightDao>(() => HighlightDao(_db))
    ..registerLazySingleton<ChapterTraceDao>(() => ChapterTraceDao(_db))
    ..registerLazySingleton<ReplaceRuleDao>(() => ReplaceRuleDao(_db))
    ..registerLazySingleton<SearchBookDao>(() => SearchBookDao(_db))
    ..registerLazySingleton<SearchHistoryDao>(() => SearchHistoryDao(_db))
    ..registerLazySingleton<SearchKeywordDao>(() => SearchKeywordDao(_db))
    ..registerLazySingleton<AiFindDao>(() => AiFindDao(_db))
    ..registerLazySingleton<ReadBookPrintDao>(() => ReadBookPrintDao(_db))
    ..registerLazySingleton<ReaderChapterContentDao>(
      () => ReaderChapterContentDao(_db),
    )
    ..registerSingleton<NetworkService>(NetworkService())
    ..registerSingleton<TTSService>(TTSService())
    ..registerLazySingleton<CheckSourceService>(CheckSourceService.new)
    ..registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
  _mockPlatformChannels();
  _startChineseDisplay(getIt<SharedPreferences>());
}

/// 測試環境的偏好設定：玻璃用霧面（預設的實色不模糊，玻璃的進出場檢查與
/// 幀預算要量有模糊的那種），其餘照 [values]，沒給的照 App 的預設。
Map<String, Object> _harnessPrefs(Map<String, Object> values) => {
  PreferKey.glassStrength: GlassStrength.frosted.name,
  // 量幀（資料庫在另一個 isolate 的就是量幀的測試）時頁首不放時間：時鐘照
  // 真實時間的整分更新，假時鐘下那一跳落在哪一幀看測試開跑時是幾秒，整頁
  // 重畫落進動畫中時，量到的重建與重畫數時多時少。
  if (_databaseInIsolate)
    PreferKey.readerHeaderInfo: const ReaderInfoSlots(
      left: ReaderInfoItem.none,
      right: ReaderInfoItem.battery,
    ).encode(),
  // FRAME_THEME=dark：量幀的情境改用深色跑（淺色、深色各量一組，
  // `tool/frame_budget_compare.sh` 照樣把環境變數傳下來）；測試自己給的深淺
  // 照它的。
  PreferKey.themeMode: ?Platform.environment['FRAME_THEME'],
  ...values,
};

void _mockPlatformChannels() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/package_info'),
    (call) async => call.method == 'getAll'
        ? <String, Object>{
            'appName': '夜讀',
            'packageName': 'com.night.reader',
            'version': '0.3.5',
            'buildNumber': '700',
          }
        : null,
  );
  // 閱讀器頁首的電量：和手機上一樣，一訂閱就送出目前的電量。
  messenger.setMockStreamHandler(
    const EventChannel('night_reader/battery'),
    MockStreamHandler.inline(
      onListen: (arguments, events) =>
          events.success({'percent': 82, 'charging': false}),
    ),
  );
  // 朗讀和外部連結、分享的事件串流。
  for (final name in [
    'flutter_tts',
    'com.llfbandit.app_links/events',
    'receive_sharing_intent/events-media',
  ]) {
    messenger.setMockMethodCallHandler(
      MethodChannel(name),
      (call) async => null,
    );
  }
}

/// 換掉偏好設定的內容，下一次 [pumpApp] 建出的 App 照這組設定。同一個測試
/// 裡換情境用，不必重建資料庫。
Future<void> resetPrefs(Map<String, Object> values) async {
  final prefs = getIt<SharedPreferences>();
  await prefs.clear();
  for (final MapEntry(:key, :value) in _harnessPrefs(values).entries) {
    switch (value) {
      case final bool v:
        await prefs.setBool(key, v);
      case final int v:
        await prefs.setInt(key, v);
      case final double v:
        await prefs.setDouble(key, v);
      case final List<String> v:
        await prefs.setStringList(key, v);
      default:
        await prefs.setString(key, '$value');
    }
  }
  _startChineseDisplay(prefs);
  TabBarLook.restore(prefs);
  AppPageTransition.restore(prefs);
  ShelfLook.restore(prefs);
}

/// App 開機時從偏好讀進記憶體的繁簡轉換模式（App 是 ChineseDisplay.start）。
/// 模式是整個程式共用的，不照偏好重設就沿用上一個測試留下的。開著轉換時
/// 書架等字典載好才換成內容，字典要和 App 一樣先載好，不然一直停在骨架。
void _startChineseDisplay(SharedPreferences prefs) {
  final mode =
      prefs.getInt(PreferKey.readerChineseConvert) ??
      ChineseDisplay.defaultMode;
  if (mode != 0 && !ChineseUtils.isInitialized) {
    ChineseUtils.initializeFromDictionaryData([
      for (final path in ChineseUtils.dictionaryAssetPaths)
        File(path).readAsStringSync(),
    ]);
  }
  ChineseDisplay.mode.value = mode;
}

/// 書源、書架與一本有內容的書。
Future<void> seedLibrary({
  bool withContent = true,
  String Function(int) content = chapterText,
}) async {
  await getIt<BookSourceDao>().upsertAll([
    BookSource(bookSourceUrl: kOrigin, bookSourceName: '範例書閣'),
    BookSource(
      bookSourceUrl: 'https://www.sample.example',
      bookSourceName: '範例文庫',
      bookSourceGroup: '常用',
    ),
  ]);
  final now = DateTime(2026, 10, 15, 21).millisecondsSinceEpoch;
  final books = [
    Book(
      bookUrl: kBookUrl,
      origin: kOrigin,
      originName: '範例書閣',
      name: '夜雨聽書',
      author: '沈知秋',
      kind: '仙俠,連載',
      intro: '一匣手抄書稿，一間雨夜書鋪，一個肯在夜裡讀書的人。',
      wordCount: '128.6萬字',
      latestChapterTitle: kChapterTitles.last,
      totalChapterNum: kChapterTitles.length,
      durChapterTitle: kChapterTitles[2],
      chapterIndex: 2,
      durChapterTime: now,
      isInBookshelf: true,
    ),
    for (final (i, (name, author)) in [
      ('長安十二時辰之外', '佚名'),
      ('山海經異聞錄', '青衫客'),
      ('我在大唐開書鋪', '落葉知秋'),
      ('星河彼岸', 'Arthur Lin'),
      ('三體之後：一部很長很長很長的書名測試', '劉某某'),
    ].indexed)
      Book(
        bookUrl: 'https://www.example.com/book/${2000 + i}/',
        origin: kOrigin,
        originName: '範例書閣',
        name: name,
        author: author,
        latestChapterTitle: '第${300 + i}章 終章',
        totalChapterNum: 300 + i,
        chapterIndex: 40 * i,
        durChapterTitle: '第${40 * i + 1}章',
        durChapterTime: now - (i + 1) * 3600000,
        isInBookshelf: true,
      ),
  ];
  await getIt<BookDao>().upsertAll(books);
  final chapters = [
    for (final (i, title) in kChapterTitles.indexed)
      BookChapter(
        url: '${kBookUrl}c$i.html',
        title: title,
        bookUrl: kBookUrl,
        index: i,
      ),
  ];
  await getIt<ChapterDao>().insertChapters(chapters);
  if (!withContent) return;
  final store = ReaderChapterContentStore(
    chapterDao: getIt<ChapterDao>(),
    contentDao: getIt<ReaderChapterContentDao>(),
  );
  // 整本都有正文：目錄點章、拖章節進度條與動畫調查跳到哪一章都讀得到，
  // 不會誤點到沒有正文的章節。要缺章的情境用 [withContent] 或自己補。
  for (final chapter in chapters) {
    await store.saveRawContent(
      book: books.first,
      chapter: chapter,
      content: content(chapter.index),
      saveChapterMetadata: false,
    );
  }
}

/// 書架上再多放 [count] 本書（書名、作者與進度各不相同），量一整個畫面的
/// 書架用。在 `runAsync` 裡、[seedLibrary] 之後呼叫。
Future<void> seedMoreBooks(int count) async {
  final now = DateTime(2026, 10, 15, 21).millisecondsSinceEpoch;
  await getIt<BookDao>().upsertAll([
    for (var i = 0; i < count; i++)
      Book(
        bookUrl: 'https://www.example.com/book/${3000 + i}/',
        origin: kOrigin,
        originName: '範例書閣',
        name: '書架上的第${i + 7}本書${'長' * (i % 5)}',
        author: '作者${String.fromCharCode(0x7532 + i)}',
        latestChapterTitle: '第${100 + i}章',
        totalChapterNum: 100 + i,
        chapterIndex: i * 3,
        durChapterTitle: '第${i * 3 + 1}章',
        durChapterTime: now - (i + 10) * 3600000,
        isInBookshelf: true,
      ),
  ]);
}

/// 放書架封面的暫存資料夾；測試結束時刪掉。
Directory coverDirectory() {
  final covers = Directory.systemTemp.createTempSync('night-reader-covers-');
  addTearDown(() {
    try {
      covers.deleteSync(recursive: true);
    } on FileSystemException {
      // 還開著（Windows）就留給系統暫存區清理。
    }
  });
  return covers;
}

/// 書架上的每一本書都換成 [covers] 裡的本機封面（手機裡已經有的封面，開
/// App 換場前要等它們畫得出來，ADR 0031）。在 `runAsync` 裡呼叫。
Future<void> seedCovers(Directory covers) async {
  final dao = getIt<BookDao>();
  final books = await dao.getInBookshelf();
  await dao.upsertAll([
    for (final (i, book) in books.indexed)
      book.copyWith(
        coverUrl: 'local://${covers.path}${Platform.pathSeparator}$i.png',
      ),
  ]);
  for (var i = 0; i < books.length; i++) {
    File('${covers.path}${Platform.pathSeparator}$i.png')
        .writeAsBytesSync(await _encodeCover(i));
  }
}

Future<Uint8List> _encodeCover(int seed) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final hue = seed * 57.0 % 360;
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 120, 168),
    Paint()
      ..shader = ui.Gradient.linear(Offset.zero, const Offset(0, 168), [
        HSVColor.fromAHSV(1, hue, 0.6, 0.9).toColor(),
        HSVColor.fromAHSV(1, (hue + 40) % 360, 0.7, 0.4).toColor(),
      ]),
  );
  canvas.drawCircle(
    const Offset(60, 70),
    30,
    Paint()..color = const Color(0xFFF0E6C8),
  );
  return pictureBytes(recorder, 120, 168);
}

/// 暖身離開閱讀器會儲存進度。開書架前還原，讓目錄捲動從同一章開始。
Future<void> pumpAppAtSeedChapter(WidgetTester tester) async {
  await tester.runAsync(
    () => getIt<BookDao>().updateProgress(kBookUrl, 2, kChapterTitles[2], 0),
  );
  await pumpApp(tester);
}

/// 整個 App（同 `main.dart` 的 runApp），等開 App 的進場播完：骨架長出
/// 0.6 秒、至少停 0.8 秒、收住呼吸（最多 1.6 秒）、靜止時準備書架與拍圖、
/// 換場 0.6 秒，換場播完前畫面不接點擊（ADR 0031）。收住、拍圖都要等某一格
/// 畫完，一格一格推進（16ms）直到進場真的播完，不照固定的時間等。
///
/// 進場播完後 App 開始背景工作，其中書架補下載、接著檢查書架更新最久。資料庫
/// 在另一個 isolate 時（量幀的測試）它們要等真實時間，等這兩件做完才交回，
/// 接下來的量測不和它們疊在一起；要量
/// 開 App 後馬上操作的（例如同步還在跑時點書）給 [waitForBackgroundWork]
/// false。資料庫在主執行緒時只再推 0.5 秒：同一個檔的第二項測試起，補下載
/// 等的是上一項留下、綁在上一項假時鐘上的下載服務，檢查不會開始。
Future<void> pumpApp(
  WidgetTester tester, {
  bool waitForBackgroundWork = true,
}) async {
  await startApp(tester);
  LaunchEntranceMotion? entrance;
  BookshelfProvider? shelf;
  var finished = false;
  // 書架準備好才換場。資料庫在另一個 isolate 時，機器忙就可能推完 1000 格還沒
  // 等到回覆，之後改照真實時間等。
  final entering = Stopwatch()..start();
  bool mayStillFinish(int frames) =>
      frames < 1000 ||
      _databaseInIsolate && entering.elapsed < const Duration(seconds: 30);
  for (var i = 0; !finished && mayStillFinish(i); i++) {
    final step = i < 1000 ? Duration.zero : const Duration(milliseconds: 10);
    await tester.runAsync(() => Future<void>.delayed(step));
    await tester.pump(const Duration(milliseconds: 16));
    if (entrance != null) continue;
    final pages = find.byType(BookshelfPage).evaluate();
    if (pages.isEmpty) continue;
    shelf = pages.first.read<BookshelfProvider>();
    entrance = LaunchEntrance.maybeOf(pages.first);
    if (entrance == null) break;
    unawaited(entrance.finished.then((_) => finished = true));
  }
  if (shelf == null) fail('開 App 推進 1000 格以上仍未出現書架');
  if (entrance != null && !finished) {
    fail('開 App 的進場推進 1000 格以上仍沒播完');
  }
  if (!_databaseInIsolate || !waitForBackgroundWork) {
    await settle(tester, const Duration(milliseconds: 500));
    return;
  }
  if (entrance != null) {
    // 照真實時間等：補下載與檢查都在等另一個 isolate 的資料庫回覆，每一步
    // 只讓出零毫秒時，機器忙（別的測試同時在跑）就等不到，推再多假時間也一樣。
    final waited = Stopwatch()..start();
    while (!shelf.launchWorkFinished &&
        waited.elapsed < const Duration(seconds: 30)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    if (!shelf.launchWorkFinished) {
      fail('開 App 後的書架補下載與更新檢查等了 30 秒（真實時間）仍沒做完');
    }
  }
  await waitForDownloads(tester);
}

/// 在 App 外面多包的一層；要換掉系統給的畫面設定時用。
Widget Function(Widget app) appWrapper = _bareApp;

Widget _bareApp(Widget app) => app;

/// 掛上整個 App（同 `main.dart` 的 runApp）就交回，不等進場；要從開 App
/// 的第一幀看起的（例如細節檢查開 App 的骨架換場）用它，其他用 [pumpApp]。
Future<void> startApp(WidgetTester tester) async {
  // 開 App 的進場播完會量標點的筆畫位置；測試字型量出來的和手機無關，
  // 骨架照字的格子畫，每項測試也不留給下一項。
  PunctuationInk.resetForTest(measure: false);
  addTearDown(PunctuationInk.resetForTest);
  // 和 runApp 第一次掛上一樣，在第一幀之前當場建好整個 App，再畫第一幀：
  // pumpWidget 都在幀裡建，建畫面時讀幀的時間戳這類只在幀裡才有的東西，
  // 測試碰不到手機上開 App 的那一刻。其餘照 pumpWidget：同樣擋下沒等完的
  // 測試操作、明確排第一幀。
  final binding = tester.binding;
  await TestAsyncUtils.guard<void>(() {
    binding.attachRootWidget(
      binding.wrapWithDefaultView(
        MultiProvider(
          providers: AppProviders.providers,
          child: appWrapper(const NightReaderApp()),
        ),
      ),
    );
    binding.buildOwner!.buildScope(binding.rootElement!);
    binding.scheduleFrame();
    return binding.pump();
  });
}

/// App 有常駐的計時器（時鐘），`pumpAndSettle` 等不完；改成推進
/// 一段固定時間。每一步讓出真實時間給真的 isolate（內容轉換、書源，量幀
/// 時還有資料庫）。
Future<void> settle(
  WidgetTester tester, [
  Duration duration = const Duration(seconds: 2),
]) async {
  const step = Duration(milliseconds: 50);
  for (var t = Duration.zero; t < duration; t += step) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(step);
  }
}

/// 等讀檔、背景解碼與分章時的一輪：推進 [duration]，等超過 [_quickRounds]
/// 輪還沒好就多讓出一點真實時間。畫面一輪只花幾毫秒，機器忙時背景的工作
/// 要好幾秒，只數輪數會在它做完前就放棄。正文排版每一幀只做一點，讓出的這段
/// 時間也接著畫，不睡著等。
Future<void> settleRound(
  WidgetTester tester,
  int round, [
  Duration duration = const Duration(milliseconds: 100),
]) async {
  if (round >= _quickRounds) {
    final waited = Stopwatch()..start();
    while (waited.elapsed < const Duration(milliseconds: 100)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      await tester.pump();
    }
  }
  await settle(tester, duration);
}

const _quickRounds = 60;

/// 資料庫在另一個 isolate 時，等下載排程停下。下載服務是整個程式共用的，
/// 開 App 後排的書架自動下載（測試沒有網路，很快失敗）跑著時，排程每秒看
/// 一次還有沒有任務，留著那個計時器測試就結束不了；任務要等真實時間才收得
/// 到資料庫的回覆，只推假時間等不完。資料庫在主執行緒時任務在假時間裡就
/// 做完，不用等。[pumpApp] 開好 App 時與拆掉 App 後（`tearDownApp`）呼叫。
Future<void> waitForDownloads(WidgetTester tester) async {
  if (!_databaseInIsolate) return;
  final downloads = DownloadService();
  for (var i = 0; i < 300 && downloads.isScheduling; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(seconds: 1));
  }
  if (downloads.isScheduling) fail('下載排程推進 300 秒仍沒停下');
}

ReaderRuntime readerRuntimeOf(WidgetTester tester) =>
    tester.widget<ReaderTextView>(find.byType(ReaderTextView)).runtime;

ReaderScrollPosition readerTextPosition(WidgetTester tester) {
  final view = tester.widget<CustomScrollView>(
    find.descendant(
      of: find.byType(ReaderTextView),
      matching: find.byType(CustomScrollView),
    ),
  );
  return view.controller!.position as ReaderScrollPosition;
}

/// 書中段的單頁距離，沿用閱讀器的重疊行數與目前字號。
double readerPageDistance(WidgetTester tester) {
  final view = tester.widget<ReaderTextView>(find.byType(ReaderTextView));
  final style = view.runtime.state.layoutSpec.style;
  return pageTurnDistance(
    viewportHeight: readerTextPosition(tester).viewportDimension,
    overlapLines: view.pageTurnOverlap,
    lineExtent: style.fontSize * style.effectiveLineHeight,
  )!;
}

/// [page] 在畫面上、所在的頁面進場播完，上面也沒有頁面蓋著或正在移走。
///
/// 路由用 [pageRouteOf] 取得：`ModalRoute.of(元件)` 會讓 [page] 從此依賴
/// 路由狀態，之後每次有頁面推入或移走它都整頁重建。原本這樣寫，量過「返回
/// 書架」「返回我的」之後，下一趟推入的第 0 格就多出書架與「我的」的重建，
/// 那是量測本身造成的，App 裡不會發生。
bool pageSettled(Finder page) {
  final elements = page.evaluate();
  if (elements.isEmpty) return false;
  final route = pageRouteOf(elements.first);
  if (route == null) return true;
  return (route.animation?.isCompleted ?? true) &&
      (route.secondaryAnimation?.isDismissed ?? true) &&
      route.isCurrent;
}

/// 書架或詳情開書，路由到位且正文不在重排。遮罩另驗。
bool readerSettled() {
  if (!pageSettled(find.byType(ReaderPage))) return false;
  final views = find.byType(ReaderTextView).evaluate();
  if (views.length != 1) return false;
  final view = views.single.widget as ReaderTextView;
  return view.runtime.stateMachine.currentOperation == null;
}

/// 點書架上的書開閱讀器，等正文排好、載入的紙掀開。
/// 最多等 [rounds] 輪；確認「等不到就失敗」的測試給小的數字，不用等滿。
Future<void> openReader(
  WidgetTester tester, [
  String name = '夜雨聽書',
  int rounds = 300,
]) async {
  await tester.tap(find.text(name).first);
  for (var i = 0; i < rounds; i++) {
    await settleRound(tester, i, const Duration(milliseconds: 50));
    if (!readerSettled() || visibleVeil() != null) continue;
    await waitForText(tester);
    for (final item in find.byType(ReaderUnavailableMessage).evaluate()) {
      throw StateError(
        '無法開啟《$name》：${(item.widget as ReaderUnavailableMessage).message}',
      );
    }
    final book = tester.widget<ReaderPage>(find.byType(ReaderPage)).book;
    if (book.name != name) throw StateError('點擊《$name》卻開啟《${book.name}》');
    if (readerSettled() && visibleReaderBlocks().isNotEmpty) {
      return;
    }
    throw StateError('《$name》掀開載入畫面後沒有可閱讀的內容');
  }
  throw StateError('《$name》推進 $rounds 格後閱讀頁仍未就緒');
}

/// 掀到一半仍遮著正文，直到完全掀開才算沒有紙。
LoadingVeilController? visibleVeil() {
  for (final element in find.byType(LoadingVeil).evaluate()) {
    final veil = (element.widget as LoadingVeil).controller;
    if (veil.isVisible) return veil;
  }
  return null;
}

/// 換章、重排時會再蓋上，連續五輪沒遮住才算排好。
Future<void> waitForVeilClear(
  Future<void> Function() advance, {
  int rounds = 300,
}) async {
  // 掀開的那一輪不算，掀完後仍要觀察完整五輪的進度條。
  var wasClear = visibleVeil() == null;
  var clear = 0;
  for (var i = 0; i < rounds; i++) {
    await advance();
    final isClear = visibleVeil() == null;
    clear = wasClear && isClear ? clear + 1 : 0;
    wasClear = isClear;
    if (clear == 5) return;
  }
  throw StateError('等待正文 $rounds 輪後載入的紙仍未連續五輪掀開');
}

Future<void> waitForText(WidgetTester tester, {int rounds = 300}) async {
  var round = 0;
  await waitForVeilClear(() => settleRound(tester, round++), rounds: rounds);
  await settle(tester, const Duration(milliseconds: 600));
  if (visibleVeil() != null) throw StateError('等待正文結束時載入的紙又蓋上了');
}

/// 點正文中央叫出閱讀選單。
Future<void> showReaderMenu(WidgetTester tester) async {
  final view = tester.view;
  await tester.tapAt(
    (view.physicalSize / view.devicePixelRatio).center(Offset.zero),
  );
  await waitForReaderMenu(tester, shown: true);
  await waitForText(tester);
}

Future<void> shot(WidgetTester tester, String name) async {
  final file = await saveScreenshot(tester, name);
  // ignore: avoid_print
  print('SHOT ${file.path}');
}

/// 預設是手機；[size] 給平板這類其他尺寸（邏輯像素，2 倍）。
void setUpPhone(WidgetTester tester, {Size? size}) {
  final ratio = size == null ? 3.0 : 2.0;
  if (size == null) {
    setUpScreenshot(tester);
  } else {
    setUpScreenshot(tester, size: size, devicePixelRatio: ratio);
  }
  final padding = FakeViewPadding(top: 32 * ratio, bottom: 24 * ratio);
  tester.view.padding = padding;
  tester.view.viewPadding = padding;
}
