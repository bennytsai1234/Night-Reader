import 'dart:async';

import 'package:flutter/material.dart';

import 'package:night_reader/core/content_quality/shelf_audit_report.dart';
import 'package:night_reader/core/content_quality/shelf_audit_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/features/book_detail/widgets/change_source_sheet.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

Future<void> showShelfAuditSheet(
  BuildContext context,
  BookshelfProvider provider, {
  ShelfAuditService? service,
}) {
  return AppBottomSheet.showCustom<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _ShelfAuditSheet(
      provider: provider,
      service: service ?? ShelfAuditService(),
    ),
  );
}

class _ShelfAuditSheet extends StatefulWidget {
  const _ShelfAuditSheet({required this.provider, required this.service});

  final BookshelfProvider provider;
  final ShelfAuditService service;

  @override
  State<_ShelfAuditSheet> createState() => _ShelfAuditSheetState();
}

class _ShelfAuditSheetState extends State<_ShelfAuditSheet> {
  ShelfAuditReport? _report;
  bool _running = false;
  int _done = 0;
  int _total = 0;
  bool _cancelled = false;
  final Set<String> _busy = <String>{};
  final Set<String> _ignored = <String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_loadThenAudit());
  }

  @override
  void dispose() {
    _cancelled = true;
    super.dispose();
  }

  Future<void> _loadThenAudit() async {
    final saved = await widget.service.loadReport();
    final ignored = await widget.service.loadIgnored();
    if (!mounted) return;
    setState(() {
      _report = saved;
      _ignored
        ..clear()
        ..addAll(ignored);
    });
    await _runAudit();
  }

  Future<void> _runAudit() async {
    if (_running) return;
    setState(() {
      _running = true;
      _done = 0;
      _total = widget.provider.books.length;
      _cancelled = false;
    });
    try {
      final report = await widget.service.auditAll(
        isCancelled: () => _cancelled || !mounted,
        onProgress: (done, total) {
          if (!mounted) return;
          setState(() {
            _done = done;
            _total = total;
          });
        },
      );
      if (!mounted) return;
      setState(() => _report = report);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText('書架檢查失敗：$error')));
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Book? _findBook(String bookUrl) {
    for (final book in widget.provider.books) {
      if (book.bookUrl == bookUrl) return book;
    }
    return null;
  }

  Future<void> _withEntryBusy(
    String bookUrl,
    Future<void> Function() action,
  ) async {
    if (_busy.contains(bookUrl)) return;
    setState(() => _busy.add(bookUrl));
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy.remove(bookUrl));
    }
  }

  Future<void> _autoFix(ShelfAuditEntry entry) async {
    final book = _findBook(entry.bookUrl);
    if (book == null) return;
    await _withEntryBusy(entry.bookUrl, () async {
      final outcome = await widget.service.autoFix(book);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(outcome.message)));
      await widget.provider.loadBooks();
      if (!mounted) return;
      final updated = _findBook(book.bookUrl);
      if (updated != null) {
        final refreshed = await widget.service.auditBook(
          updated,
          ignored: _ignored.contains(updated.bookUrl),
        );
        _replaceEntry(refreshed);
      }
    });
  }

  void _replaceEntry(ShelfAuditEntry entry) {
    final report = _report;
    if (!mounted || report == null) return;
    final entries = [
      for (final item in report.entries)
        item.bookUrl == entry.bookUrl ? entry : item,
    ];
    final updated = ShelfAuditReport(
      startedAt: report.startedAt,
      finishedAt: DateTime.now().millisecondsSinceEpoch,
      total: report.total,
      entries: entries,
    );
    setState(() => _report = updated);
    unawaited(widget.service.saveReport(updated));
  }

  Future<void> _changeSource(ShelfAuditEntry entry) async {
    final book = _findBook(entry.bookUrl);
    if (book == null) return;
    await _withEntryBusy(entry.bookUrl, () async {
      final switcher = SourceSwitchService();
      await ChangeSourceSheet.showForSwitch(
        context: context,
        book: book,
        switchTo: (candidate, toc) async {
          final prepared = await switcher.prepareSwitch(
            book,
            candidate,
            targetChapterIndex: book.chapterIndex,
            targetChapterTitle: book.durChapterTitle,
            toc: toc,
          );
          await switcher.commitSwitch(book, prepared);
          return prepared;
        },
      );
      if (!mounted) return;
      await widget.provider.loadBooks();
    });
  }

  Future<void> _remove(ShelfAuditEntry entry) async {
    await _withEntryBusy(entry.bookUrl, () async {
      await widget.provider.deleteBooks({entry.bookUrl});
      if (!mounted) return;
      final report = _report;
      if (report != null) {
        _replaceEntry(entry.copyWith(problems: const []));
      }
    });
  }

  Future<void> _ignore(ShelfAuditEntry entry) async {
    await _withEntryBusy(entry.bookUrl, () async {
      final next = !_ignored.contains(entry.bookUrl);
      await widget.service.setIgnored(entry.bookUrl, next);
      if (!mounted) return;
      setState(() {
        if (next) {
          _ignored.add(entry.bookUrl);
        } else {
          _ignored.remove(entry.bookUrl);
        }
      });
      _replaceEntry(entry.copyWith(ignored: next));
    });
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    final problems = report?.problems ?? const <ShelfAuditEntry>[];
    final chrome = AppChrome.of(context);
    return AppBottomSheet(
      title: '書架檢查',
      maxHeightFactor: 0.86,
      trailing: GlassTextButton(
        label: _running ? '檢查中…' : '重新檢查',
        onPressed: _running ? null : _runAudit,
      ),
      children: [
        GroupedSection(
          topGap: 0,
          children: [
            GroupedRow(
              title: _running
                  ? '正在檢查 $_done / $_total'
                  : report == null
                  ? '尚未檢查'
                  : report.allClean
                  ? '共 ${report.total} 本，全部正常'
                  : '共 ${report.total} 本，${report.problemCount} 本有問題',
              translateTitle: false,
              showChevron: false,
            ),
          ],
        ),
        if (_running)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: LinearProgressIndicator(
              value: _total == 0 ? null : _done / _total,
            ),
          ),
        if (!_running && report != null && problems.isEmpty)
          const GroupedSection(
            children: [
              GroupedRow(title: '沒有發現壞書名、缺封面或讀不到的書', showChevron: false),
            ],
          ),
        for (final entry in problems)
          GroupedSection(
            children: [
              GroupedRow(
                title: entry.name.isEmpty ? '（無書名）' : entry.name,
                subtitle: [
                  if (entry.originName.isNotEmpty) entry.originName,
                  ...entry.problems.map((problem) => problem.message),
                ].join('\n'),
                translateTitle: false,
                translateSubtitle: false,
                showChevron: false,
                maxSubtitleLines: 6,
                trailing: _busy.contains(entry.bookUrl)
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : null,
              ),
              if (!_busy.contains(entry.bookUrl))
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      if (entry.problems.any((item) => item.canAutoFix))
                        GlassTextButton(
                          label: '自動修復',
                          emphasized: true,
                          onPressed: () => unawaited(_autoFix(entry)),
                        ),
                      if (!(_findBook(entry.bookUrl)?.isLocal ?? false))
                        GlassTextButton(
                          label: '換源',
                          onPressed: () => unawaited(_changeSource(entry)),
                        ),
                      GlassTextButton(
                        label: '移除',
                        destructive: true,
                        onPressed: () => unawaited(_remove(entry)),
                      ),
                      GlassTextButton(
                        label: _ignored.contains(entry.bookUrl) ? '取消忽略' : '忽略',
                        onPressed: () => unawaited(_ignore(entry)),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        if (report != null && _ignored.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: UiText(
              '已忽略 ${_ignored.length} 本，之後檢查不會再提示。',
              style: AppTextStyles.uiSm.copyWith(color: chrome.sectionText),
            ),
          ),
      ],
    );
  }
}
