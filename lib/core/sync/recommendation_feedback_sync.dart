import 'package:night_reader/core/database/dao/recommendation_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/recommendation/reading_status.dart';
import 'package:night_reader/core/models/recommendation/recommendation_models.dart';
import 'package:night_reader/core/sync/sync_kind.dart';
import 'package:night_reader/core/sync/sync_records.dart';

/// 推薦回饋的同步：一本書的一種回饋一筆（`recordName` + `action` 為鍵），
/// `createdAt` 新的贏。喜歡與不感興趣互斥，同一本書同時出現時只留較新的
/// 一邊（同時間固定留不感興趣，兩台才不會來回互蓋）。
class RecommendationFeedbackSync extends SyncKind {
  RecommendationFeedbackSync({RecommendationDao? dao})
    : _dao = dao ?? getIt<RecommendationDao>();

  static const String kind = 'recommendation_feedback';

  final RecommendationDao _dao;

  @override
  String get name => kind;

  @override
  bool get hasOwnTime => true;

  static String keyOf(String recordName, RecommendationFeedbackAction action) =>
      '$recordName\u0000${action.name}';

  static ({String recordName, RecommendationFeedbackAction action})? _parseKey(
    String key,
  ) {
    final separator = key.lastIndexOf('\u0000');
    if (separator <= 0) return null;
    final recordName = key.substring(0, separator);
    final rawAction = key.substring(separator + 1);
    final action = RecommendationFeedbackAction.values
        .where((value) => value.name == rawAction)
        .firstOrNull;
    if (action == null) return null;
    return (recordName: recordName, action: action);
  }

  static SyncRecord recordOf(RecommendationFeedbackRecord record) =>
      SyncRecord(time: record.createdAt, data: record.toJson());

  @override
  Future<Map<String, SyncRecord>> local() async => {
    for (final record in await _dao.getAllFeedback())
      keyOf(record.recordName, record.action): recordOf(record),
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
    _resolveExclusive(merged, remote, base);
    return merged;
  }

  void _resolveExclusive(
    Map<String, SyncRecord> local,
    Map<String, SyncRecord> remote,
    Map<String, SyncBaseEntry> base,
  ) {
    final recordNames = <String>{};
    for (final entry in local.entries) {
      if (entry.value.deleted) continue;
      final parsed = _parseKey(entry.key);
      if (parsed == null) continue;
      if (parsed.action == RecommendationFeedbackAction.addedToShelf) continue;
      recordNames.add(parsed.recordName);
    }
    for (final entry in remote.entries) {
      if (entry.value.deleted) continue;
      final parsed = _parseKey(entry.key);
      if (parsed == null) continue;
      if (parsed.action == RecommendationFeedbackAction.addedToShelf) continue;
      recordNames.add(parsed.recordName);
    }
    for (final recordName in recordNames) {
      final likeKey = keyOf(recordName, RecommendationFeedbackAction.like);
      final notKey = keyOf(
        recordName,
        RecommendationFeedbackAction.notInterested,
      );
      final localLike = _live(local[likeKey]);
      final localNot = _live(local[notKey]);
      final remoteLike = _live(remote[likeKey]);
      final remoteNot = _live(remote[notKey]);
      final likeTime = _maxTime(localLike, remoteLike);
      final notTime = _maxTime(localNot, remoteNot);
      if (likeTime < 0 || notTime < 0) continue;
      final notWins = notTime >= likeTime;
      final winnerTime = notWins ? notTime : likeTime;
      final loserKey = notWins ? likeKey : notKey;
      final localLoser = _live(local[loserKey]);
      final remoteLoser = _live(remote[loserKey]);
      if (localLoser == null && remoteLoser == null) continue;
      final tombstone = SyncRecord(
        time: winnerTime,
        data: const {},
        deleted: true,
      );
      final decision = decideSync(
        local: tombstone,
        remote: remote[loserKey],
        base: base[loserKey],
        fingerprint: fingerprint,
      );
      if (decision != SyncDecision.apply) {
        local[loserKey] = tombstone;
      }
    }
  }

  static SyncRecord? _live(SyncRecord? record) =>
      record == null || record.deleted ? null : record;

  static int _maxTime(SyncRecord? a, SyncRecord? b) {
    final ta = a?.time ?? -1;
    final tb = b?.time ?? -1;
    return ta > tb ? ta : tb;
  }

  @override
  Future<Map<String, SyncRecord>> apply(Map<String, SyncRecord> remote) async {
    final applied = <String, SyncRecord>{};
    final entries = remote.entries.toList()
      ..sort((a, b) => a.value.time.compareTo(b.value.time));
    for (final MapEntry(:key, :value) in entries) {
      if (value.deleted) {
        final parsed = _parseKey(key);
        if (parsed != null) {
          await _dao.removeFeedback(parsed.recordName, parsed.action);
        }
      } else {
        final record = RecommendationFeedbackRecord.fromJson(
          Map<String, dynamic>.from(value.data),
        );
        await _dao.applyFeedback(record);
      }
      applied[key] = value;
    }
    // 套用後再收一次互斥：喜歡與不感興趣只留較新的（同時間留不感興趣）。
    final all = await _dao.getAllFeedback();
    final byRecord = <String, List<RecommendationFeedbackRecord>>{};
    for (final record in all) {
      if (record.action == RecommendationFeedbackAction.addedToShelf) continue;
      (byRecord[record.recordName] ??= []).add(record);
    }
    for (final MapEntry(key: key, value: records) in byRecord.entries) {
      if (records.length < 2) continue;
      final like = records
          .where((r) => r.action == RecommendationFeedbackAction.like)
          .firstOrNull;
      final not = records
          .where((r) => r.action == RecommendationFeedbackAction.notInterested)
          .firstOrNull;
      if (like == null || not == null) continue;
      final loser = not.createdAt >= like.createdAt ? like : not;
      await _dao.removeFeedback(key, loser.action);
      final loserKey = keyOf(key, loser.action);
      final inApplied = applied[loserKey];
      if (inApplied != null && !inApplied.deleted) {
        applied[loserKey] = SyncRecord(
          time: inApplied.time,
          data: const {},
          deleted: true,
        );
      }
    }
    return applied;
  }
}
