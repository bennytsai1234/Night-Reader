import 'package:night_reader/core/database/dao/recommendation_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/recommendation/recommendation_models.dart';
import 'package:night_reader/core/sync/sync_kind.dart';
import 'package:night_reader/core/sync/sync_records.dart';

/// 閱讀狀態的同步：一本書一筆（以 `recordName` 為鍵），用 `updatedAt`
/// （或最後一章提示時間）當自己的時間，新的標記贏。刪除（改書名或清除）
/// 由上次同步的 base 補上刪除紀錄。
class ReadingStatusSync extends SyncKind {
  ReadingStatusSync({RecommendationDao? dao})
    : _dao = dao ?? getIt<RecommendationDao>();

  static const String kind = 'reading_statuses';

  final RecommendationDao _dao;

  @override
  String get name => kind;

  @override
  bool get hasOwnTime => true;

  static int _timeOf(ReadingStatusRecord record) {
    final prompted = record.lastChapterPromptedAt ?? 0;
    return prompted > record.updatedAt ? prompted : record.updatedAt;
  }

  static SyncRecord recordOf(ReadingStatusRecord record) =>
      SyncRecord(time: _timeOf(record), data: record.toJson());

  @override
  Future<Map<String, SyncRecord>> local() async => {
    for (final record in await _dao.getAllStatuses())
      record.recordName: recordOf(record),
  };

  @override
  Future<Map<String, SyncRecord>> reconcile(
    Map<String, SyncRecord> local,
    Map<String, SyncRecord> remote,
    Map<String, SyncBaseEntry> base,
  ) async {
    final merged = Map<String, SyncRecord>.of(local);
    for (final MapEntry(:key, :value) in base.entries) {
      if (local.containsKey(key)) continue;
      final remoteRecord = remote[key];
      // 遠端比上次同步新時留給一般合併套用，不要拿刪除紀錄壓過它。
      if (remoteRecord != null && remoteRecord.time > value.time) continue;
      final tombstone = SyncRecord(
        time: value.time,
        data: const {},
        deleted: true,
      );
      final decision = decideSync(
        local: tombstone,
        remote: remoteRecord,
        base: value,
        fingerprint: fingerprint,
      );
      if (decision != SyncDecision.apply) merged[key] = tombstone;
    }
    return merged;
  }

  @override
  Future<Map<String, SyncRecord>> apply(Map<String, SyncRecord> remote) async {
    final applied = <String, SyncRecord>{};
    for (final MapEntry(:key, :value) in remote.entries) {
      if (value.deleted) {
        await _dao.removeStatus(key);
      } else {
        final record = ReadingStatusRecord.fromJson(
          Map<String, dynamic>.from(value.data),
        );
        await _dao.applyStatus(
          record.recordName == key
              ? record
              : ReadingStatusRecord(
                  recordName: key,
                  bookUrl: record.bookUrl,
                  status: record.status,
                  updatedAt: record.updatedAt,
                  lastChapterPromptedAt: record.lastChapterPromptedAt,
                ),
        );
      }
      applied[key] = value;
    }
    return applied;
  }
}
