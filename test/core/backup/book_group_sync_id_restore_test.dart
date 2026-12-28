import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/backup/restore_service.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/read_book_print_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/cache_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/cookie_dao.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/chapter_trace_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 還原 `bookGroup.json` 時分組識別碼（ADR 0039）怎麼來：備份有的照用、
/// 舊備份沒有就沿用本機同一組或發一個新的、衝撞的換一個，Legado 的固定
/// 分組不帶識別碼。
void main() {
  late AppDatabase db;
  late Directory tempDir;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    final getIt = GetIt.instance;
    await getIt.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    getIt
      ..registerSingleton<AppDatabase>(db)
      ..registerSingleton<BookDao>(BookDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db))
      ..registerSingleton<BookGroupDao>(BookGroupDao(db))
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<ReplaceRuleDao>(ReplaceRuleDao(db))
      ..registerSingleton<BookmarkDao>(BookmarkDao(db))
      ..registerSingleton<HighlightDao>(HighlightDao(db))
      ..registerSingleton<ChapterTraceDao>(ChapterTraceDao(db))
      ..registerSingleton<AiFindDao>(AiFindDao(db))
      ..registerSingleton<ReadBookPrintDao>(ReadBookPrintDao(db))
      ..registerSingleton<ReadRecordDao>(ReadRecordDao(db))
      ..registerSingleton<DownloadDao>(DownloadDao(db))
      ..registerSingleton<ReaderChapterContentDao>(ReaderChapterContentDao(db))
      ..registerSingleton<CacheDao>(CacheDao(db))
      ..registerSingleton<CookieDao>(CookieDao(db));
    tempDir = await Directory.systemTemp.createTemp('group_sync_id_restore');
  });

  tearDownAll(() async {
    await db.close();
    await tempDir.delete(recursive: true);
    await GetIt.instance.reset();
  });

  Future<File> writeZip(String name, List<Map<String, dynamic>> groups) async {
    final archive = Archive();
    final entries = {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'bookGroup.json': jsonEncode(groups),
    };
    entries.forEach((fileName, content) {
      final bytes = utf8.encode(content);
      archive.addFile(ArchiveFile(fileName, bytes.length, bytes));
    });
    final file = File('${tempDir.path}/$name');
    await file.writeAsBytes(Uint8List.fromList(ZipEncoder().encode(archive)));
    return file;
  }

  Future<Map<int, BookGroup>> restore(List<Map<String, dynamic>> groups) async {
    final result = await RestoreService().restoreFromZip(
      await writeZip('groups-${groups.length}.zip', groups),
    );
    expect(result.failedFiles, isEmpty);
    return {
      for (final group in await BookGroupDao(db).getAll()) group.groupId: group,
    };
  }

  test('舊版夜讀或 Legado 的備份沒有識別碼：讀者分組補上，固定分組不補', () async {
    final restored = await restore([
      {'groupId': 1, 'groupName': '武俠'},
      {'groupId': 2, 'groupName': '科幻'},
      {'groupId': -1, 'groupName': '全部', 'syncId': 'legado-fixed'},
      {'groupId': -2, 'groupName': '本地'},
    ]);

    expect(restored[1]!.syncId, isNotNull);
    expect(restored[1]!.syncId, isNotEmpty);
    expect(restored[2]!.syncId, isNotNull);
    expect(restored[1]!.syncId, isNot(restored[2]!.syncId));
    expect(restored[-1]!.syncId, isNull);
    expect(restored[-2]!.syncId, isNull);
  });

  test('備份沒帶識別碼時本機同一組已有就沿用，備份帶的照原樣', () async {
    final dao = BookGroupDao(db);
    await dao.upsert(BookGroup(groupId: 3, groupName: '舊名', syncId: 'local-3'));
    await dao.upsert(
      BookGroup(groupId: 4, groupName: '舊科幻', syncId: 'local-4'),
    );

    final restored = await restore([
      {'groupId': 3, 'groupName': '武俠'},
      {'groupId': 4, 'groupName': '科幻', 'syncId': 'backup-4'},
    ]);

    expect(restored[3]!.groupName, '武俠');
    expect(restored[3]!.syncId, 'local-3');
    expect(restored[4]!.syncId, 'backup-4');
  });

  test('識別碼被本機另一組或備份裡重複佔著時，衝撞的那列換一個新的', () async {
    await BookGroupDao(db)
        .upsert(BookGroup(groupId: 5, groupName: '本機', syncId: 'dup'));

    final restored = await restore([
      {'groupId': 1, 'groupName': '武俠', 'syncId': 'dup'},
      {'groupId': 2, 'groupName': '科幻', 'syncId': 'x'},
      {'groupId': 3, 'groupName': '玄幻', 'syncId': 'x'},
    ]);

    expect(restored[5]!.syncId, 'dup', reason: '本機那一組不動');
    expect(restored[1]!.syncId, isNot('dup'), reason: '被本機另一組佔著就換');
    expect(restored[2]!.syncId, 'x');
    expect(restored[3]!.syncId, isNot('x'), reason: '同一個備份裡重複就換');
    expect(
      {
        for (final id in [1, 2, 3, 5]) restored[id]!.syncId,
      },
      hasLength(4),
      reason: '還原後讀者分組的識別碼不重複',
    );
  });
}
