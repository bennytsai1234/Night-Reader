import 'package:flutter/material.dart';

import 'package:night_reader/core/ai_extract/find_state.dart';
import 'package:night_reader/core/ai_extract/title_normalizer.dart';
import 'package:night_reader/core/ai_extract/image_input.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';

/// 以圖／文字搜書頁（ADR 0095）：貼文字或選圖 → 抽出書名 → 確認 → 逐本搜 →
/// 結果。事實與狀態由 [FindState] 驅動；抽取、搜尋、加入都注入回調，便於測試，
/// App 裡由 SearchPage 傳入接真服務的實作。
///
/// 視覺沿用既有玻璃元件與配色（docs/design/screens.md，ADR 0030 最克制）；
/// 全新頁面的候選圖在 `docs/proposals/image-book-search/`。
class ImageFindPage extends StatefulWidget {
  const ImageFindPage({
    super.key,
    this.initialText = '',
    required this.extract,
    this.extractImages,
    this.onSearch,
    this.onAdd,
  });

  /// 一進頁面就帶的文字（例如從外部貼上進來）。
  final String initialText;

  /// 抽書名：給文字（圖片輸入時呼叫端先把圖轉成文字提示也可）。回傳書名清單。
  final Future<List<ExtractedTitle>> Function(String text) extract;

  /// 逐本搜尋：回傳最佳完全匹配與所有候選。收整筆 [ExtractedTitle] 好讓
  /// 「作者對得上」的規則也能用上。App 裡接書源搜尋 + [pickBestAutoMatch]。
  final Future<FindSearchOutcome> Function(ExtractedTitle title)? onSearch;

  /// 加入書架並打上不自動下載標記（自動加入與從候選手動加入共用）。
  final Future<void> Function(SearchBook book)? onAdd;

  /// 選圖後的抽取：把圖片送給模型抽書名（與文字分開，因為圖片要多模態訊息）。
  /// App 裡用同一個「找書模型」+ `extractTitles(images:)`。
  final Future<List<ExtractedTitle>> Function(List<AiImage> images)?
  extractImages;

  @override
  State<ImageFindPage> createState() => _ImageFindPageState();
}

class _ImageFindPageState extends State<ImageFindPage> {
  final TextEditingController _text = TextEditingController();
  FindState _state = FindState.confirming([]);
  bool _extracting = false;
  String? _error;

  /// 結果頁被展開顯示全部候選（最多 20 本）的書名。
  final Set<String> _expanded = {};

  /// 正在手動加入或重搜的書名／候選鍵。
  final Set<String> _adding = {};
  final Set<String> _researching = {};

  /// 手動加入失敗或重搜提示，照書名／候選鍵記。
  final Map<String, String> _addErrors = {};

  @override
  void initState() {
    super.initState();
    _text.text = widget.initialText;
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _runExtract() async {
    final input = _text.text.trim();
    if (input.isEmpty || _extracting) return;
    setState(() {
      _extracting = true;
      _error = null;
    });
    try {
      final titles = await widget.extract(input);
      if (!mounted) return;
      setState(() {
        _state = FindState.confirming(titles);
        _extracting = false;
        if (titles.isEmpty) {
          _error = '沒有認出任何書名，請換段文字再試';
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _extracting = false;
      });
    }
  }

  ExtractedTitle _extractedFor(String title) => _state.titles.firstWhere(
    (item) => item.title == title,
    orElse: () => (title: title, author: '', confidence: 'certain'),
  );

  List<SearchBook> _candidatesFor(
    FindSearchOutcome outcome, {
    required bool includeMatch,
  }) {
    final list = <SearchBook>[];
    final seen = <String>{};
    void addBook(SearchBook book) {
      final key =
          '${book.origin}|${book.bookUrl}|${book.name}|'
          '${book.author ?? ''}|${book.type}';
      if (seen.add(key)) list.add(book);
    }

    if (includeMatch && outcome.match != null) addBook(outcome.match!);
    for (final book in outcome.candidates) {
      addBook(book);
    }
    return list;
  }

  /// 搜一本並照規則加入最佳完全匹配：成功回傳 true；其餘留在結果頁給讀者挑。
  Future<({bool added, FindSearchOutcome outcome})> _searchAndAutoAdd(
    ExtractedTitle extracted, {
    bool Function()? cancelled,
  }) async {
    FindSearchOutcome outcome = const FindSearchOutcome();
    try {
      outcome =
          await widget.onSearch?.call(extracted) ?? const FindSearchOutcome();
    } catch (error) {
      AppLog.w('ImageFindPage: 搜尋 ${extracted.title} 失敗：$error');
    }
    if (cancelled?.call() == true) {
      return (added: false, outcome: outcome);
    }
    final match = outcome.match;
    final add = widget.onAdd;
    if (match != null && add != null) {
      try {
        await add(match);
        return (added: true, outcome: outcome);
      } catch (error) {
        // 加入失敗時不當成「已加入」，留在結果頁給讀者自己挑。
        AppLog.w('ImageFindPage: 加入 ${extracted.title} 失敗：$error');
      }
    }
    return (added: false, outcome: outcome);
  }

  Future<void> _runSearch() async {
    setState(() => _state = _state.start());
    // 照狀態機佇列順序逐本搜，隨時可停止（停止時已完成的保留）。
    while (mounted &&
        _state.phase == FindPhase.searching &&
        _state.queue.isNotEmpty) {
      final title = _state.queue.first;
      final extracted = _extractedFor(title);
      final result = await _searchAndAutoAdd(
        extracted,
        cancelled: () =>
            !mounted ||
            _state.phase != FindPhase.searching ||
            !_state.queue.contains(title),
      );
      if (!mounted || _state.phase != FindPhase.searching) return;
      final candidates = _candidatesFor(
        result.outcome,
        includeMatch: !result.added,
      );
      setState(() {
        _state = _state.markDone(
          title,
          added: result.added,
          book: result.added ? result.outcome.match : null,
          candidates: candidates,
        );
      });
    }
  }

  Future<void> _pickImage() async {
    if (_extracting) return;
    final extractImages = widget.extractImages;
    if (extractImages == null) {
      setState(() => _error = '目前不支援圖片辨識');
      return;
    }
    try {
      final image = await pickSearchImage();
      if (image == null || !mounted) return;
      setState(() {
        _extracting = true;
        _error = null;
      });
      final titles = await extractImages([image]);
      if (!mounted) return;
      setState(() {
        _state = FindState.confirming(titles);
        _extracting = false;
        if (titles.isEmpty) {
          _error = '沒有從圖片認出書名，請確認圖片清晰度或模型是否支援識圖';
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _extracting = false;
      });
    }
  }

  String _candidateKey(String title, SearchBook book) =>
      '$title\u0000${book.origin}\u0000${book.bookUrl}';

  Future<void> _addCandidate(String title, SearchBook book) async {
    final key = _candidateKey(title, book);
    if (_adding.contains(key)) return;
    final add = widget.onAdd;
    if (add == null) {
      setState(() => _addErrors[key] = '目前無法加入書架');
      return;
    }
    setState(() {
      _adding.add(key);
      _addErrors.remove(key);
    });
    try {
      await add(book);
      if (!mounted) return;
      setState(() {
        _adding.remove(key);
        _expanded.remove(title);
        _state = _state.markManualAdded(title, book);
      });
    } catch (error) {
      if (!mounted) return;
      AppLog.w('ImageFindPage: 手動加入 $title 失敗：$error');
      setState(() {
        _adding.remove(key);
        _addErrors[key] = '加入失敗，請重試';
      });
    }
  }

  Future<void> _editAndResearch(FindResultEntry entry) async {
    String? error;
    final typed = await showStatefulAppAlert<String>(
      context: context,
      fieldTexts: [entry.title],
      builder: (dialogContext, setDialogState, fields) => AppAlert<bool>(
        title: '改書名重搜',
        content: AlertTextField(
          controller: fields.single,
          autofocus: true,
          hintText: '輸入書名',
          errorText: error,
          onChanged: (_) {
            if (error != null) setDialogState(() => error = null);
          },
        ),
        actions: const [
          AppAlertAction(label: '取消', value: false),
          AppAlertAction(label: '確定', value: true, isDefault: true),
        ],
        onAction: (confirmed) {
          if (!confirmed) {
            Navigator.of(dialogContext).pop();
            return;
          }
          final text = fields.single.text.trim();
          if (text.isEmpty) {
            setDialogState(() => error = '請輸入書名');
            return;
          }
          Navigator.of(dialogContext).pop(text);
        },
      ),
    );
    if (typed == null || !mounted) return;
    final newTitle = typed.trim();
    if (newTitle.isEmpty) return;
    await _research(entry.title, newTitle);
  }

  Future<void> _research(String oldTitle, String newTitle) async {
    final old = _extractedFor(oldTitle);
    final extracted = (
      title: newTitle,
      author: old.author,
      confidence: 'certain',
    );
    setState(() {
      _researching.add(oldTitle);
      _addErrors.removeWhere((key, _) => key.startsWith('$oldTitle\u0000'));
    });
    final result = await _searchAndAutoAdd(extracted);
    if (!mounted) return;
    final candidates = _candidatesFor(
      result.outcome,
      includeMatch: !result.added,
    );
    setState(() {
      _researching.remove(oldTitle);
      _expanded.remove(oldTitle);
      _state = _state.replaceForRetry(
        oldTitle,
        newTitle,
        outcome: FindSearchOutcome(
          match: result.outcome.match,
          candidates: candidates,
        ),
        added: result.added,
        book: result.added ? result.outcome.match : null,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('以圖搜書'),
        actions: [
          if (_state.phase == FindPhase.searching)
            TextButton(
              onPressed: () => setState(() => _state = _state.stop()),
              child: const Text('結束'),
            ),
        ],
      ),
      body: switch (_state.phase) {
        FindPhase.confirming => _inputAndConfirm(),
        FindPhase.searching || FindPhase.results => _results(),
      },
    );
  }

  Widget _inputAndConfirm() {
    final allSelected =
        _state.titles.isNotEmpty &&
        _state.selected.length == _state.titles.length;
    return ListView(
      key: const PageStorageKey<String>('image-find-confirm'),
      padding: const EdgeInsets.all(16),
      children: [
        const Text('貼上一段文字，或從相簿選一張有書名的圖片。'),
        const SizedBox(height: 12),
        TextField(
          controller: _text,
          maxLines: 5,
          decoration: const InputDecoration(
            hintText: '貼上書名或一段推薦文字',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            FilledButton.icon(
              onPressed: _extracting ? null : _runExtract,
              icon: const Icon(Icons.auto_awesome),
              label: Text(_extracting ? '辨識中…' : '辨識書名'),
            ),
            const SizedBox(width: 12),
            OutlinedButton.icon(
              onPressed: _extracting ? null : _pickImage,
              icon: const Icon(Icons.image_outlined),
              label: const Text('選圖片'),
            ),
          ],
        ),
        if (_extracting) ...[
          const SizedBox(height: 12),
          const LinearProgressIndicator(),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: const TextStyle(color: Colors.red)),
        ],
        if (_state.titles.isNotEmpty) ...[
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: Text(
                  '確認書名（已選 ${_state.selected.length}／${_state.titles.length} 本）',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              TextButton(
                onPressed: () => setState(
                  () => _state = _state.setAllSelected(!allSelected),
                ),
                child: Text(allSelected ? '全不選' : '全選'),
              ),
            ],
          ),
          for (final item in _state.titles)
            CheckboxListTile(
              title: Text(item.title),
              subtitle: _confirmSubtitle(item),
              tileColor: item.confidence == 'likely'
                  ? Theme.of(context).colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.4)
                  : null,
              value: _state.selected.contains(item.title),
              onChanged: (_) =>
                  setState(() => _state = _state.toggle(item.title)),
            ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _state.selected.isEmpty ? null : _runSearch,
            child: Text('開始搜尋 ${_state.selected.length} 本'),
          ),
        ],
      ],
    );
  }

  Widget? _confirmSubtitle(ExtractedTitle item) {
    final parts = [
      if (item.confidence == 'likely') '可能是書名',
      if (item.author.isNotEmpty) item.author,
    ];
    return parts.isEmpty ? null : Text(parts.join(' · '));
  }

  Widget _results() {
    final searching = _state.phase == FindPhase.searching;
    return ListView(
      key: const PageStorageKey<String>('image-find-results'),
      padding: const EdgeInsets.all(16),
      children: [
        Text('已完成 ${_state.done}／${_state.total} 本'),
        if (searching) ...[
          const SizedBox(height: 4),
          Text(
            '正在搜尋；右上角可結束，已完成的結果會留下。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        const SizedBox(height: 12),
        for (final entry in _state.entries) _entryTile(entry),
        for (final (index, title) in _state.queue.indexed)
          ListTile(
            key: ValueKey('pending-$title'),
            leading: Icon(
              index == 0 ? Icons.hourglass_top : Icons.hourglass_empty,
            ),
            title: Text(title),
            subtitle: Text(index == 0 ? '搜尋中…' : '等待搜尋'),
          ),
      ],
    );
  }

  Widget _entryTile(FindResultEntry entry) {
    final isExpanded = _expanded.contains(entry.title);
    final visibleCandidates = isExpanded
        ? entry.candidates
        : entry.candidates.take(FindState.visibleCandidates).toList();
    final hasMore = entry.candidates.length > FindState.visibleCandidates;
    final retrying = _researching.contains(entry.title);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: switch (entry.status) {
            FindResultStatus.added => const Icon(
              Icons.check_circle,
              color: Colors.green,
            ),
            FindResultStatus.needsConfirm => const Icon(Icons.help_outline),
            FindResultStatus.notFound => const Icon(Icons.search_off),
            FindResultStatus.notSearched => const Icon(
              Icons.pause_circle_outline,
            ),
          },
          title: Text(entry.title),
          subtitle: Text(switch (entry.status) {
            FindResultStatus.added => '已加入書架（不下載）',
            FindResultStatus.needsConfirm => '需確認：請自己挑一本加入',
            FindResultStatus.notFound => '沒找到：可改書名重搜',
            FindResultStatus.notSearched => '未搜尋：按了結束前還沒搜這本',
          }),
          trailing:
              entry.status == FindResultStatus.notFound ||
                  entry.status == FindResultStatus.notSearched
              ? TextButton(
                  onPressed: retrying ? null : () => _editAndResearch(entry),
                  child: Text(
                    retrying
                        ? '搜尋中…'
                        : entry.status == FindResultStatus.notFound
                        ? '改書名重搜'
                        : '搜尋這本',
                  ),
                )
              : null,
        ),
        if (entry.status == FindResultStatus.needsConfirm &&
            entry.candidates.isNotEmpty) ...[
          for (final book in visibleCandidates)
            _candidateRow(entry.title, book),
          if (hasMore)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() {
                  if (isExpanded) {
                    _expanded.remove(entry.title);
                  } else {
                    _expanded.add(entry.title);
                  }
                }),
                child: Text(
                  isExpanded ? '收起' : '查看全部 ${entry.candidates.length} 本',
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _candidateRow(String title, SearchBook book) {
    final key = _candidateKey(title, book);
    final adding = _adding.contains(key);
    final error = _addErrors[key];
    final subtitleParts = [
      if ((book.author ?? '').trim().isNotEmpty) book.author!.trim(),
      if ((book.originName ?? '').trim().isNotEmpty) book.originName!.trim(),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          dense: true,
          contentPadding: const EdgeInsets.only(left: 24),
          title: Text(book.name),
          subtitle: subtitleParts.isEmpty
              ? null
              : Text(subtitleParts.join(' · ')),
          trailing: adding
              ? const SizedBox.square(
                  dimension: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : TextButton(
                  onPressed: () => _addCandidate(title, book),
                  child: const Text('加入'),
                ),
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(left: 24, bottom: 4),
            child: Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    );
  }
}
