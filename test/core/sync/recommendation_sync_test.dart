import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/recommendation_dao.dart';
import 'package:night_reader/core/models/recommendation/reading_status.dart';
import 'package:night_reader/core/models/recommendation/recommendation_models.dart';
import 'package:night_reader/core/sync/reading_status_sync.dart';
import 'package:night_reader/core/sync/recommendation_feedback_sync.dart';
import 'package:night_reader/core/sync/sync_base_storage.dart';
import 'package:night_reader/core/sync/sync_records.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/core/recommendation/recommendation_settings.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:night_reader/core/sync/sync_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/sync_store_blobs.dart';

class MemoryStore with SyncStoreBlobs implements SyncStore {
  final Map<String, String> files = {};

  @override
  Future<void> check() async {}

  @override
  Future<SyncFile?> read(String name) async =>
      files[name] == null ? null : SyncFile(files[name]!);

  @override
  Future<String?> version(String name) async => null;

  @override
  Future<void> write(
    String name,
    String content, {
    String? ifVersion,
    bool ifAbsent = false,
  }) async => files[name] = content;
}

({SyncService sync, RecommendationDao dao}) phone(
  String name,
  Directory temp,
  MemoryStore store,
) {
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final dao = RecommendationDao(db);
  return (
    sync: SyncService(
      settings: SyncSettings(),
      bases: SyncBaseStorage(
        directory: () async => Directory('${temp.path}/$name'),
      ),
      storeFactory: (_, _, _) => store,
      kinds: (_) => [
        ReadingStatusSync(dao: dao),
        RecommendationFeedbackSync(dao: dao),
      ],
    ),
    dao: dao,
  );
}

void main() {
  late MemoryStore store;
  late Directory temp;

  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = MemoryStore();
    temp = await Directory.systemTemp.createTemp('nr-sync-reading-memory');
    addTearDown(() => temp.delete(recursive: true));
  });

  test('settings sync carries cold-start tastes but not AI rerank consent', () {
    expect(
      SettingsSync.keys,
      containsAll([
        RecommendationSettings.bootstrapCategoriesKey,
        RecommendationSettings.bootstrapAuthorsKey,
      ]),
    );
    expect(
      SettingsSync.keys,
      isNot(contains(RecommendationSettings.aiRerankEnabledKey)),
    );
    expect(
      SettingsSync.keys,
      isNot(contains(RecommendationSettings.aiRerankConsentKey)),
    );
  });

  test('reading statuses push, pull and newest updatedAt wins', () async {
    final a = phone('a', temp, store);
    final b = phone('b', temp, store);

    await a.dao.setStatus(
      recordName: '書A',
      bookUrl: 'https://a.test/1',
      status: BookReadingStatus.finished,
      now: DateTime.fromMillisecondsSinceEpoch(100),
    );
    await a.sync.syncAll();
    await b.sync.syncAll();

    final onB = await b.dao.getStatus('書A');
    expect(onB?.status, BookReadingStatus.finished);
    expect(onB?.bookUrl, 'https://a.test/1');
    expect(onB?.updatedAt, 100);
    expect(store.files.keys, contains('reading_statuses.json'));

    // 兩台離線各自改，較新的 updatedAt 贏，不管誰先同步。
    await a.dao.setStatus(
      recordName: '書A',
      status: BookReadingStatus.finished,
      now: DateTime.fromMillisecondsSinceEpoch(500),
    );
    await b.dao.setStatus(
      recordName: '書A',
      status: BookReadingStatus.dropped,
      now: DateTime.fromMillisecondsSinceEpoch(300),
    );
    await b.sync.syncAll();
    await a.sync.syncAll();
    await b.sync.syncAll();

    expect((await a.dao.getStatus('書A'))?.status, BookReadingStatus.finished);
    expect((await b.dao.getStatus('書A'))?.status, BookReadingStatus.finished);
    expect((await b.dao.getStatus('書A'))?.updatedAt, 500);
  });

  test('last chapter prompt merges forward without losing status', () async {
    final a = phone('a', temp, store);
    final b = phone('b', temp, store);

    await a.dao.applyStatus(
      const ReadingStatusRecord(
        recordName: '書B',
        bookUrl: 'https://b.test/1',
        status: BookReadingStatus.reading,
        updatedAt: 100,
        lastChapterPromptedAt: 150,
      ),
    );
    await a.sync.syncAll();
    await b.sync.syncAll();

    final onB = await b.dao.getStatus('書B');
    expect(onB?.status, BookReadingStatus.reading);
    expect(onB?.lastChapterPromptedAt, 150);
  });

  test('feedback pushes, pulls and deletion propagates', () async {
    final a = phone('a', temp, store);
    final b = phone('b', temp, store);

    await a.dao.setFeedback(
      recordName: '書C',
      bookUrl: 'https://c.test/1',
      bookName: '書C',
      author: '作者C',
      kind: '武俠',
      action: RecommendationFeedbackAction.like,
      now: DateTime.fromMillisecondsSinceEpoch(100),
    );
    await a.sync.syncAll();
    await b.sync.syncAll();

    var onB = await b.dao.getAllFeedback();
    expect(onB.single.action, RecommendationFeedbackAction.like);
    expect(onB.single.bookName, '書C');
    expect(store.files.keys, contains('recommendation_feedback.json'));

    // B 改成不感興趣（原本的喜歡被刪掉），刪除要傳回 A。
    await b.dao.setFeedback(
      recordName: '書C',
      bookUrl: 'https://c.test/1',
      bookName: '書C',
      author: '作者C',
      kind: '武俠',
      action: RecommendationFeedbackAction.notInterested,
      now: DateTime.fromMillisecondsSinceEpoch(200),
    );
    await b.sync.syncAll();
    await a.sync.syncAll();

    onB = await b.dao.getAllFeedback();
    expect(onB.single.action, RecommendationFeedbackAction.notInterested);
    final onA = await a.dao.getAllFeedback();
    expect(onA.single.action, RecommendationFeedbackAction.notInterested);
    expect(onA.single.createdAt, 200);
  });

  test('newer like beats older notInterested across devices', () async {
    final a = phone('a', temp, store);
    final b = phone('b', temp, store);
    await a.sync.syncAll();
    await b.sync.syncAll();

    await a.dao.setFeedback(
      recordName: '書D',
      bookName: '書D',
      action: RecommendationFeedbackAction.like,
      now: DateTime.fromMillisecondsSinceEpoch(500),
    );
    await b.dao.setFeedback(
      recordName: '書D',
      bookName: '書D',
      action: RecommendationFeedbackAction.notInterested,
      now: DateTime.fromMillisecondsSinceEpoch(400),
    );
    await a.sync.syncAll();
    await b.sync.syncAll();
    await a.sync.syncAll();
    await b.sync.syncAll();

    final onA = await a.dao.getAllFeedback();
    final onB = await b.dao.getAllFeedback();
    expect(onA.single.action, RecommendationFeedbackAction.like);
    expect(onB.single.action, RecommendationFeedbackAction.like);
  });

  test('statuses and feedback round-trip through sync records', () async {
    final status = ReadingStatusSync(dao: phone('s', temp, MemoryStore()).dao);
    final statusRecord = ReadingStatusSync.recordOf(
      const ReadingStatusRecord(
        recordName: '書E',
        bookUrl: 'https://e.test/1',
        status: BookReadingStatus.dropped,
        updatedAt: 123,
        lastChapterPromptedAt: 150,
      ),
    );
    expect(statusRecord.time, 150);
    expect(
      ReadingStatusRecord.fromJson(Map<String, dynamic>.from(statusRecord.data))
          .status,
      BookReadingStatus.dropped,
    );

    final feedbackRecord = RecommendationFeedbackSync.recordOf(
      const RecommendationFeedbackRecord(
        recordName: '書E',
        bookUrl: 'https://e.test/1',
        bookName: '書E',
        author: '作者E',
        kind: '奇幻',
        action: RecommendationFeedbackAction.addedToShelf,
        createdAt: 222,
      ),
    );
    expect(feedbackRecord.time, 222);
    expect(
      RecommendationFeedbackRecord.fromJson(
        Map<String, dynamic>.from(feedbackRecord.data),
      ).action,
      RecommendationFeedbackAction.addedToShelf,
    );

    // A tombstone for a missing local status still lets newer remote apply.
    final local = await status.local();
    expect(local, isEmpty);
    final merged = await status.reconcile(
      local,
      {'書E': statusRecord},
      {
        '書E': SyncBaseEntry(
          local: status.fingerprint(statusRecord),
          remote: status.fingerprint(statusRecord),
          time: 100,
        ),
      },
    );
    expect(merged, isEmpty);
  });
}
