// 漫畫與有聲書的假資料：網站的畫面（`website_shots_test.dart`）與整個 App 的
// 固定畫面（`app_screens_test.dart`）共用。要在 `tester.runAsync` 裡呼叫，且先
// `setUpApp` 過。

import 'dart:io';

import 'package:night_reader/core/comic/local_comic_service.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:path/path.dart' as p;

import '../features/audiobook/audiobook_test_doubles.dart';

/// 本地漫畫一本：三話，每話五張（畫面用漫畫的預設封面當畫），從第一話開。
Future<Book> seedComic() async {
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
Future<(Book, AudiobookPlayer, FakeAudioEngine)> seedAudiobook() async {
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
