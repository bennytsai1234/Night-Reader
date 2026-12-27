import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_reader/core/di/injection.dart';

/// 單一書源的實際使用統計（只記加入前檢查與換源嘗試的結果）。
class SourceQualityRecord {
  const SourceQualityRecord({
    this.successes = 0,
    this.failures = 0,
    this.totalElapsedMs = 0,
    this.consecutiveFailures = 0,
    this.lastFailureAt,
    this.lastFailureReason,
  });

  final int successes;
  final int failures;
  final int totalElapsedMs;
  final int consecutiveFailures;
  final int? lastFailureAt;
  final String? lastFailureReason;

  int get attempts => successes + failures;

  double get successRate => attempts == 0 ? 0.5 : successes / attempts;

  int get averageElapsedMs => attempts == 0 ? 0 : totalElapsedMs ~/ attempts;

  bool get isDegraded =>
      consecutiveFailures >= 2 || (attempts >= 3 && successRate < 0.4);

  SourceQualityRecord copyWith({
    int? successes,
    int? failures,
    int? totalElapsedMs,
    int? consecutiveFailures,
    int? lastFailureAt,
    String? lastFailureReason,
  }) {
    return SourceQualityRecord(
      successes: successes ?? this.successes,
      failures: failures ?? this.failures,
      totalElapsedMs: totalElapsedMs ?? this.totalElapsedMs,
      consecutiveFailures: consecutiveFailures ?? this.consecutiveFailures,
      lastFailureAt: lastFailureAt ?? this.lastFailureAt,
      lastFailureReason: lastFailureReason ?? this.lastFailureReason,
    );
  }

  Map<String, Object?> toJson() => {
    'successes': successes,
    'failures': failures,
    'totalElapsedMs': totalElapsedMs,
    'consecutiveFailures': consecutiveFailures,
    'lastFailureAt': lastFailureAt,
    'lastFailureReason': lastFailureReason,
  };

  factory SourceQualityRecord.fromJson(Map<String, dynamic> json) {
    return SourceQualityRecord(
      successes: (json['successes'] as num?)?.toInt() ?? 0,
      failures: (json['failures'] as num?)?.toInt() ?? 0,
      totalElapsedMs: (json['totalElapsedMs'] as num?)?.toInt() ?? 0,
      consecutiveFailures: (json['consecutiveFailures'] as num?)?.toInt() ?? 0,
      lastFailureAt: (json['lastFailureAt'] as num?)?.toInt(),
      lastFailureReason: json['lastFailureReason'] as String?,
    );
  }
}

abstract class SourceQualityStore {
  Future<Map<String, SourceQualityRecord>> readAll();
  Future<void> write(String sourceUrl, SourceQualityRecord record);
}

class InMemorySourceQualityStore implements SourceQualityStore {
  InMemorySourceQualityStore([Map<String, SourceQualityRecord>? initial])
    : _records = {...?initial};

  final Map<String, SourceQualityRecord> _records;

  @override
  Future<Map<String, SourceQualityRecord>> readAll() async =>
      Map.unmodifiable(_records);

  @override
  Future<void> write(String sourceUrl, SourceQualityRecord record) async {
    _records[sourceUrl] = record;
  }
}

/// 存成 SharedPreferences 裡的一個 JSON 物件；讀不到或格式壞掉就當沒有紀錄。
class PrefsSourceQualityStore implements SourceQualityStore {
  PrefsSourceQualityStore({SharedPreferences? prefs}) {
    _prefs = prefs;
  }

  static const String _key = 'source_quality_stats_v1';

  SharedPreferences? _prefs;

  Future<SharedPreferences> _preferences() async =>
      _prefs ??= await SharedPreferences.getInstance();

  @override
  Future<Map<String, SourceQualityRecord>> readAll() async {
    final raw = (await _preferences()).getString(_key);
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      return {
        for (final entry in decoded.entries)
          if (entry.value is Map)
            '${entry.key}': SourceQualityRecord.fromJson(
              Map<String, dynamic>.from(entry.value as Map),
            ),
      };
    } catch (_) {
      return const {};
    }
  }

  @override
  Future<void> write(String sourceUrl, SourceQualityRecord record) async {
    final all = await readAll();
    final next = {...all, sourceUrl: record};
    await (await _preferences()).setString(
      _key,
      jsonEncode({for (final e in next.entries) e.key: e.value.toJson()}),
    );
  }
}

/// 書源品質分數與寫入紀錄。分數越高越優先：
/// 成功率、連續失敗、最近失敗、平均耗時、書源權重與回應時間一起算。
class SourceQualityTracker {
  SourceQualityTracker({SourceQualityStore? store, DateTime Function()? now})
    : _store = store ?? _defaultStore(),
      _now = now ?? DateTime.now;

  static SourceQualityStore _defaultStore() {
    if (getIt.isRegistered<SharedPreferences>()) {
      return PrefsSourceQualityStore(prefs: getIt<SharedPreferences>());
    }
    return InMemorySourceQualityStore();
  }

  final SourceQualityStore _store;
  final DateTime Function() _now;

  Future<SourceQualityRecord> recordOf(String sourceUrl) async {
    return (await _store.readAll())[sourceUrl] ?? const SourceQualityRecord();
  }

  Future<Map<String, SourceQualityRecord>> snapshot() => _store.readAll();

  Future<void> recordSuccess(String sourceUrl, {required int elapsedMs}) async {
    final current = await recordOf(sourceUrl);
    await _store.write(
      sourceUrl,
      current.copyWith(
        successes: current.successes + 1,
        totalElapsedMs: current.totalElapsedMs + elapsedMs,
        consecutiveFailures: 0,
      ),
    );
  }

  Future<void> recordFailure(
    String sourceUrl, {
    required String reason,
    int elapsedMs = 0,
  }) async {
    final current = await recordOf(sourceUrl);
    await _store.write(
      sourceUrl,
      current.copyWith(
        failures: current.failures + 1,
        totalElapsedMs: current.totalElapsedMs + elapsedMs,
        consecutiveFailures: current.consecutiveFailures + 1,
        lastFailureAt: _now().millisecondsSinceEpoch,
        lastFailureReason: reason,
      ),
    );
  }

  /// 以目前時間與書源本身資料算出的排序分數。
  double scoreOf(
    SourceQualityRecord? record, {
    int weight = 0,
    int respondTime = 180000,
  }) {
    var score = 50.0;
    if (record != null && record.attempts > 0) {
      score += (record.successRate - 0.5) * 100;
      score -= record.consecutiveFailures * 20;
      final avgSeconds = record.averageElapsedMs / 1000;
      score -= avgSeconds.clamp(0, 30);
      final lastFailure = record.lastFailureAt;
      if (lastFailure != null) {
        final ageMs = _now().millisecondsSinceEpoch - lastFailure;
        if (ageMs >= 0 && ageMs < const Duration(minutes: 30).inMilliseconds) {
          score -= 10;
        }
      }
    }
    score += weight.clamp(-500, 500) * 0.02;
    if (respondTime > 0) {
      score -= respondTime / 30000;
    }
    return score;
  }
}
