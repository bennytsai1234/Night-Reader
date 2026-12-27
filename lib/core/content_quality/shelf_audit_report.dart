import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

enum ShelfAuditSeverity { warning, blocking }

enum ShelfAuditIssue {
  invalidTitle,
  repairableTitle,
  coverMissing,
  metadataMissing,
  sourceMissing,
  sourceDisabled,
  detailFailed,
  tocFailed,
  tocEmpty,
  chapterFailed,
  contentEmpty,
  contentUnusable,
  loginRequired,
  paywall,
  antiTheft,
  wrongBook,
  garbled,
  network,
}

class ShelfAuditProblem {
  const ShelfAuditProblem({
    required this.kind,
    required this.message,
    this.severity = ShelfAuditSeverity.blocking,
    this.canAutoFix = false,
    this.canChangeSource = true,
  });

  final ShelfAuditIssue kind;
  final String message;
  final ShelfAuditSeverity severity;
  final bool canAutoFix;
  final bool canChangeSource;

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'message': message,
    'severity': severity.name,
    'canAutoFix': canAutoFix,
    'canChangeSource': canChangeSource,
  };

  factory ShelfAuditProblem.fromJson(Map<String, dynamic> json) {
    ShelfAuditIssue issueByName(Object? value) =>
        ShelfAuditIssue.values.firstWhere(
          (item) => item.name == value,
          orElse: () => ShelfAuditIssue.contentUnusable,
        );
    return ShelfAuditProblem(
      kind: issueByName(json['kind']),
      message: json['message'] as String? ?? '檢查失敗',
      severity: json['severity'] == ShelfAuditSeverity.warning.name
          ? ShelfAuditSeverity.warning
          : ShelfAuditSeverity.blocking,
      canAutoFix: json['canAutoFix'] == true,
      canChangeSource: json['canChangeSource'] != false,
    );
  }
}

class ShelfAuditEntry {
  const ShelfAuditEntry({
    required this.bookUrl,
    required this.name,
    required this.author,
    required this.originName,
    required this.checkedAt,
    required this.problems,
    this.repairedTitle,
    this.ignored = false,
    this.suggestedSourceName,
  });

  final String bookUrl;
  final String name;
  final String author;
  final String originName;
  final int checkedAt;
  final List<ShelfAuditProblem> problems;
  final String? repairedTitle;
  final bool ignored;
  final String? suggestedSourceName;

  bool get ok => problems.isEmpty;
  bool get hasBlocking => problems.any(
    (problem) => problem.severity == ShelfAuditSeverity.blocking,
  );

  Map<String, Object?> toJson() => {
    'bookUrl': bookUrl,
    'name': name,
    'author': author,
    'originName': originName,
    'checkedAt': checkedAt,
    'problems': problems.map((item) => item.toJson()).toList(),
    if (repairedTitle != null) 'repairedTitle': repairedTitle,
    'ignored': ignored,
    if (suggestedSourceName != null) 'suggestedSourceName': suggestedSourceName,
  };

  factory ShelfAuditEntry.fromJson(Map<String, dynamic> json) =>
      ShelfAuditEntry(
        bookUrl: json['bookUrl'] as String? ?? '',
        name: json['name'] as String? ?? '',
        author: json['author'] as String? ?? '',
        originName: json['originName'] as String? ?? '',
        checkedAt: (json['checkedAt'] as num?)?.toInt() ?? 0,
        problems: [
          for (final item in (json['problems'] as List? ?? const []))
            if (item is Map<String, dynamic>) ShelfAuditProblem.fromJson(item),
        ],
        repairedTitle: json['repairedTitle'] as String?,
        ignored: json['ignored'] == true,
        suggestedSourceName: json['suggestedSourceName'] as String?,
      );

  ShelfAuditEntry copyWith({
    bool? ignored,
    List<ShelfAuditProblem>? problems,
  }) => ShelfAuditEntry(
    bookUrl: bookUrl,
    name: name,
    author: author,
    originName: originName,
    checkedAt: checkedAt,
    problems: problems ?? this.problems,
    repairedTitle: repairedTitle,
    ignored: ignored ?? this.ignored,
    suggestedSourceName: suggestedSourceName,
  );
}

class ShelfAuditReport {
  const ShelfAuditReport({
    required this.startedAt,
    required this.finishedAt,
    required this.total,
    required this.entries,
  });

  final int startedAt;
  final int finishedAt;
  final int total;
  final List<ShelfAuditEntry> entries;

  List<ShelfAuditEntry> get problems => [
    for (final entry in entries)
      if (!entry.ok && !entry.ignored) entry,
  ];

  int get problemCount => problems.length;
  bool get allClean => problemCount == 0;

  Map<String, Object?> toJson() => {
    'startedAt': startedAt,
    'finishedAt': finishedAt,
    'total': total,
    'entries': entries.map((entry) => entry.toJson()).toList(),
  };

  factory ShelfAuditReport.fromJson(Map<String, dynamic> json) =>
      ShelfAuditReport(
        startedAt: (json['startedAt'] as num?)?.toInt() ?? 0,
        finishedAt: (json['finishedAt'] as num?)?.toInt() ?? 0,
        total: (json['total'] as num?)?.toInt() ?? 0,
        entries: [
          for (final item in (json['entries'] as List? ?? const []))
            if (item is Map<String, dynamic>) ShelfAuditEntry.fromJson(item),
        ],
      );
}

abstract class ShelfAuditStore {
  Future<ShelfAuditReport?> loadReport();
  Future<void> saveReport(ShelfAuditReport report);
  Future<Set<String>> loadIgnored();
  Future<void> setIgnored(String bookUrl, bool ignored);
}

class MemoryShelfAuditStore implements ShelfAuditStore {
  ShelfAuditReport? report;
  final Set<String> ignored = <String>{};

  @override
  Future<ShelfAuditReport?> loadReport() async => report;

  @override
  Future<void> saveReport(ShelfAuditReport value) async => report = value;

  @override
  Future<Set<String>> loadIgnored() async => Set<String>.of(ignored);

  @override
  Future<void> setIgnored(String bookUrl, bool value) async {
    if (value) {
      ignored.add(bookUrl);
    } else {
      ignored.remove(bookUrl);
    }
  }
}

class PrefsShelfAuditStore implements ShelfAuditStore {
  PrefsShelfAuditStore({SharedPreferences? prefs}) {
    _prefs = prefs;
  }

  static const String reportKey = 'shelf_audit_report_v1';
  static const String ignoredKey = 'shelf_audit_ignored_v1';

  SharedPreferences? _prefs;
  Future<SharedPreferences> get _store async =>
      _prefs ??= await SharedPreferences.getInstance();

  @override
  Future<ShelfAuditReport?> loadReport() async {
    final raw = (await _store).getString(reportKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return ShelfAuditReport.fromJson(decoded);
      }
    } catch (_) {
      // 壞掉的舊報告就當作沒有，重新檢查一次。
    }
    return null;
  }

  @override
  Future<void> saveReport(ShelfAuditReport report) async {
    await (await _store).setString(reportKey, jsonEncode(report.toJson()));
  }

  @override
  Future<Set<String>> loadIgnored() async {
    final raw = (await _store).getStringList(ignoredKey) ?? const <String>[];
    return raw.toSet();
  }

  @override
  Future<void> setIgnored(String bookUrl, bool ignored) async {
    final prefs = await _store;
    final current = (prefs.getStringList(ignoredKey) ?? <String>[]).toSet();
    if (ignored) {
      current.add(bookUrl);
    } else {
      current.remove(bookUrl);
    }
    await prefs.setStringList(ignoredKey, current.toList());
  }
}
