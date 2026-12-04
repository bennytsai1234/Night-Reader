import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/search/ai_find_record.dart';

import 'sync_kind.dart';
import 'sync_records.dart';

/// 過去的找書的同步（ADR 0060）：一次找書一筆，用開始時配的編號對上；
/// 新的贏、刪除也同步（同標註，ADR 0039、0046）。
class AiFindSync extends SyncKind {
  AiFindSync({AiFindDao? dao}) : _dao = dao ?? getIt<AiFindDao>();

  final AiFindDao _dao;

  static const String kind = 'aiFinds';

  @override
  String get name => kind;

  static SyncRecord recordOf(AiFindRecord record) =>
      SyncRecord(time: 0, data: record.toJson()..remove('id'));

  /// 排除的書是後來才加的欄位：指紋把缺鍵與空陣列算同一份，才不會升級後
  /// 所有舊紀錄的指紋都變了、重傳並可能復活已經刪掉的紀錄。
  @override
  SyncFingerprint get fingerprint => _fingerprintOf;

  static String _fingerprintOf(SyncRecord record) {
    if (record.deleted) return record.fingerprint;
    final data = Map<String, Object?>.from(record.data);
    final passed = data['passed'];
    if (passed is List && passed.isEmpty) data.remove('passed');
    return SyncRecord.fingerprintOf(data);
  }

  @override
  Future<Map<String, SyncRecord>> local() async => {
    for (final record in await _dao.getAll()) record.id: recordOf(record),
  };

  @override
  Future<Map<String, SyncRecord>> apply(Map<String, SyncRecord> remote) async {
    final upserts = <AiFindRecord>[];
    final deleted = <String>[];
    final applied = <String, SyncRecord>{};
    // 舊版上傳的紀錄沒有 passed：保留這台的，不當成清空。
    Map<String, List<dynamic>>? localPassed;
    for (final MapEntry(:key, value: record) in remote.entries) {
      if (key.isEmpty) continue;
      if (record.deleted) {
        deleted.add(key);
        applied[key] = record;
      } else {
        final data = Map<String, Object?>.from(record.data);
        if (!data.containsKey('passed')) {
          localPassed ??= {
            for (final local in await _dao.getAll())
              local.id: switch (local.toJson()['passed']) {
                final List<dynamic> passed => passed,
                _ => const <dynamic>[],
              },
          };
          final passed = localPassed[key];
          if (passed != null && passed.isNotEmpty) data['passed'] = passed;
        }
        final find = AiFindRecord.fromJson({...data, 'id': key});
        upserts.add(find);
        applied[key] = recordOf(find);
      }
    }
    if (upserts.isNotEmpty) await _dao.upsertAll(upserts);
    if (deleted.isNotEmpty) await _dao.deleteByIds(deleted);
    return applied;
  }
}
