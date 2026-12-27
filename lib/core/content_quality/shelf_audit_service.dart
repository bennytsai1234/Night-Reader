import 'package:drift/drift.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';

import 'book_preflight_service.dart';
import 'book_title_validator.dart';
import 'shelf_audit_report.dart';

class ShelfAuditFixOutcome {
  const ShelfAuditFixOutcome({required this.fixed, required this.message});
  final bool fixed;
  final String message;
}

class ShelfAuditService {
  ShelfAuditService({
    BookDao? bookDao,
    Future<BookSource?> Function(String origin)? sourceByUrl,
    Future<List<BookSource>> Function()? enabledSources,
    BookPreflightService? preflight,
    ShelfAuditStore? store,
    DateTime Function()? now,
  }) : _bookDao = bookDao ?? getIt<BookDao>(),
       _sourceByUrl = sourceByUrl,
       _store = store ?? _defaultStore(),
       _now = now ?? DateTime.now,
       _preflight =
           preflight ??
           BookPreflightService(
             sourceByUrl: sourceByUrl,
             enabledSources: enabledSources,
           );

  static ShelfAuditStore _defaultStore() {
    if (getIt.isRegistered<SharedPreferences>()) {
      return PrefsShelfAuditStore(prefs: getIt<SharedPreferences>());
    }
    return MemoryShelfAuditStore();
  }

  final BookDao _bookDao;
  final Future<BookSource?> Function(String origin)? _sourceByUrl;
  final ShelfAuditStore _store;
  final DateTime Function() _now;
  final BookPreflightService _preflight;
  static const BookTitleValidator _titleValidator = BookTitleValidator();

  Future<ShelfAuditReport> auditAll({
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final startedAt = _now().millisecondsSinceEpoch;
    final books = await _bookDao.getInBookshelf();
    final ignored = await _store.loadIgnored();
    final entries = <ShelfAuditEntry>[];
    for (var i = 0; i < books.length; i++) {
      if (isCancelled?.call() == true) break;
      final book = books[i];
      entries.add(
        await auditBook(book, ignored: ignored.contains(book.bookUrl)),
      );
      onProgress?.call(i + 1, books.length);
    }
    final report = ShelfAuditReport(
      startedAt: startedAt,
      finishedAt: _now().millisecondsSinceEpoch,
      total: books.length,
      entries: entries,
    );
    await _store.saveReport(report);
    return report;
  }

  Future<ShelfAuditEntry> auditBook(Book book, {bool ignored = false}) async {
    final problems = <ShelfAuditProblem>[];
    final validation = _titleValidator.validate(book.name);
    String? repairedTitle;
    if (!validation.isValid) {
      problems.add(
        ShelfAuditProblem(
          kind: ShelfAuditIssue.invalidTitle,
          message: validation.reason,
          canAutoFix: false,
        ),
      );
    } else if (validation.repaired != book.name.trim() ||
        validation.issues.isNotEmpty) {
      repairedTitle = validation.repaired;
      problems.add(
        ShelfAuditProblem(
          kind: ShelfAuditIssue.repairableTitle,
          message: '書名格式異常，可自動修正為「${validation.repaired}」',
          severity: ShelfAuditSeverity.warning,
          canAutoFix: true,
        ),
      );
    }

    if (!book.isLocal) {
      if (!_hasCover(book)) {
        problems.add(
          const ShelfAuditProblem(
            kind: ShelfAuditIssue.coverMissing,
            message: '缺少封面',
            severity: ShelfAuditSeverity.warning,
            canAutoFix: true,
          ),
        );
      }
      if (!_hasMetadata(book)) {
        problems.add(
          const ShelfAuditProblem(
            kind: ShelfAuditIssue.metadataMissing,
            message: '缺少簡介、字數或連載狀態',
            severity: ShelfAuditSeverity.warning,
            canAutoFix: true,
          ),
        );
      }
      final source = await _sourceFor(book.origin);
      if (source == null) {
        problems.add(
          const ShelfAuditProblem(
            kind: ShelfAuditIssue.sourceMissing,
            message: '找不到原本的書源',
          ),
        );
      } else if (!source.enabled) {
        problems.add(
          const ShelfAuditProblem(
            kind: ShelfAuditIssue.sourceDisabled,
            message: '書源已停用',
          ),
        );
      } else {
        final preflight = await _preflight.checkSource(source, book);
        if (!preflight.ok) {
          final mapped = _mapPreflightFailure(preflight.failure);
          final duplicateTitle =
              mapped == ShelfAuditIssue.invalidTitle &&
              problems.any((item) => item.kind == ShelfAuditIssue.invalidTitle);
          if (!duplicateTitle) {
            problems.add(
              ShelfAuditProblem(
                kind: mapped,
                message: preflight.reason ?? preflight.displayReason,
                canAutoFix: false,
              ),
            );
          }
        } else if (repairedTitle == null &&
            preflight.book.name.trim().isNotEmpty &&
            preflight.book.name.trim() != book.name.trim()) {
          repairedTitle = preflight.book.name.trim();
          problems.add(
            ShelfAuditProblem(
              kind: ShelfAuditIssue.repairableTitle,
              message: '來源詳情書名為「$repairedTitle」，可自動修正',
              severity: ShelfAuditSeverity.warning,
              canAutoFix: true,
            ),
          );
        }
      }
    } else if (validation.isValid && validation.repaired != book.name.trim()) {
      repairedTitle = validation.repaired;
    }

    return ShelfAuditEntry(
      bookUrl: book.bookUrl,
      name: book.name,
      author: book.author,
      originName: book.originName,
      checkedAt: _now().millisecondsSinceEpoch,
      problems: problems,
      repairedTitle: repairedTitle,
      ignored: ignored,
    );
  }

  Future<ShelfAuditFixOutcome> autoFix(Book book) async {
    final validation = _titleValidator.validate(book.name);
    var fixedName = validation.isValid && validation.repaired.isNotEmpty
        ? validation.repaired
        : book.name;
    Book? refreshed;
    if (!book.isLocal) {
      final source = await _sourceFor(book.origin);
      if (source != null && source.enabled) {
        final result = await _preflight.prepare(
          book.copyWith(name: fixedName),
          currentSource: source,
          allowFallback: false,
        );
        if (result.ok) {
          refreshed = result.book;
          if (result.book.name.trim().isNotEmpty) {
            fixedName = result.book.name.trim();
          }
        } else if (result.failure != PreflightFailureKind.invalidTitle) {
          // 即使正文檢查失敗，詳情頁抓到的書名、封面與簡介仍可先補上。
          refreshed = result.book;
        }
      }
    }
    if (refreshed == null && fixedName == book.name) {
      return const ShelfAuditFixOutcome(fixed: false, message: '沒有可自動修正的書名或資訊');
    }
    final target = (refreshed ?? book).copyWith(name: fixedName);
    await _bookDao.writeFields(
      book,
      BooksCompanion(
        name: Value(fixedName),
        author: Value(
          (target.author.trim().isEmpty ? book.author : target.author).trim(),
        ),
        coverUrl: Value(target.coverUrl),
        intro: Value(target.intro),
        wordCount: Value(target.wordCount),
        wordCountInt: Value(target.wordCountInt),
        latestChapterTitle: Value(target.latestChapterTitle),
        tocUrl: Value(target.tocUrl),
      ),
    );
    return ShelfAuditFixOutcome(
      fixed: true,
      message: refreshed == null ? '已修正書名為「$fixedName」' : '已更新書名與書籍資訊',
    );
  }

  Future<void> setIgnored(String bookUrl, bool ignored) =>
      _store.setIgnored(bookUrl, ignored);

  Future<void> saveReport(ShelfAuditReport report) => _store.saveReport(report);

  Future<ShelfAuditReport?> loadReport() => _store.loadReport();

  Future<Set<String>> loadIgnored() => _store.loadIgnored();

  bool _hasCover(Book book) =>
      (book.customCoverLocalPath?.trim().isNotEmpty ?? false) ||
      (book.customCoverUrl?.trim().isNotEmpty ?? false) ||
      (book.coverUrl?.trim().isNotEmpty ?? false);

  bool _hasMetadata(Book book) =>
      (book.intro?.trim().isNotEmpty ?? false) ||
      book.wordCountInt != null ||
      (book.shelfStatus?.trim().isNotEmpty ?? false);

  Future<BookSource?> _sourceFor(String origin) async {
    if (_sourceByUrl != null) return _sourceByUrl(origin);
    if (getIt.isRegistered<BookSourceDao>()) {
      return getIt<BookSourceDao>().getByUrl(origin);
    }
    return null;
  }

  ShelfAuditIssue _mapPreflightFailure(PreflightFailureKind failure) =>
      switch (failure) {
        PreflightFailureKind.none => ShelfAuditIssue.contentUnusable,
        PreflightFailureKind.invalidTitle => ShelfAuditIssue.invalidTitle,
        PreflightFailureKind.sourceMissing ||
        PreflightFailureKind.sourceDisabled => ShelfAuditIssue.sourceMissing,
        PreflightFailureKind.detailFailed => ShelfAuditIssue.detailFailed,
        PreflightFailureKind.tocFailed => ShelfAuditIssue.tocFailed,
        PreflightFailureKind.tocEmpty => ShelfAuditIssue.tocEmpty,
        PreflightFailureKind.chapterFailed => ShelfAuditIssue.chapterFailed,
        PreflightFailureKind.contentEmpty => ShelfAuditIssue.contentEmpty,
        PreflightFailureKind.loginRequired => ShelfAuditIssue.loginRequired,
        PreflightFailureKind.paywall => ShelfAuditIssue.paywall,
        PreflightFailureKind.antiTheft => ShelfAuditIssue.antiTheft,
        PreflightFailureKind.wrongBook => ShelfAuditIssue.wrongBook,
        PreflightFailureKind.garbled => ShelfAuditIssue.garbled,
        PreflightFailureKind.network => ShelfAuditIssue.network,
        PreflightFailureKind.contentUnusable => ShelfAuditIssue.contentUnusable,
        PreflightFailureKind.allSourcesFailed =>
          ShelfAuditIssue.contentUnusable,
      };
}
