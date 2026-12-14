import 'package:flutter/material.dart';

import 'package:night_reader/core/ai_extract/find_state.dart';
import 'package:night_reader/core/ai_extract/title_normalizer.dart';
import 'package:night_reader/core/ai_extract/image_input.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/search/search_book.dart';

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

  /// 逐本搜尋：回傳找到的完全匹配那一本（沒有就 null）。收整筆 [ExtractedTitle]
  /// 好讓「作者對得上」的規則也能用上。App 裡接書源搜尋 + [pickBestAutoMatch] 判定。
  final Future<SearchBook?> Function(ExtractedTitle title)? onSearch;

  /// 自動加入書架並打上不自動下載標記（收到 [onSearch] 回傳的那一本）。
  final Future<void> Function(SearchBook book)? onAdd;

  /// 選圖後的抽取：把圖片送給模型抽書名（與文字分開，因為图片要多模態訊息）。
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

  Future<void> _runSearch() async {
    var state = _state.start();
    setState(() => _state = state);
    final search = widget.onSearch;
    final add = widget.onAdd;
    // 照狀態機佇列順序逐本搜，隨時可停止（停止時已完成的保留）。
    // 沒注入 onSearch 時（測試／預覽）照舊標為需確認，不自動加入。
    while (state.phase == FindPhase.searching && state.queue.isNotEmpty) {
      final title = state.queue.first;
      SearchBook? match;
      try {
        final extracted = _state.titles.firstWhere(
          (item) => item.title == title,
          orElse: () => (title: title, author: '', confidence: 'certain'),
        );
        match = await search?.call(extracted);
      } catch (error) {
        AppLog.w('ImageFindPage: 搜尋 $title 失敗：$error');
      }
      if (!mounted) return;
      if (match != null && add != null) {
        try {
          await add(match);
        } catch (error) {
          // 加入失敗時不當成「已加入」，留在結果頁給讀者自己挑。
          AppLog.w('ImageFindPage: 加入 $title 失敗：$error');
          match = null;
        }
      }
      if (!mounted) return;
      state = state.markDone(title, added: match != null);
      setState(() => _state = state);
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('以圖搜書')),
      body: switch (_state.phase) {
        FindPhase.confirming => _inputAndConfirm(),
        FindPhase.searching || FindPhase.results => _results(),
      },
    );
  }

  Widget _inputAndConfirm() => ListView(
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
        const Text('確認書名', style: TextStyle(fontWeight: FontWeight.bold)),
        for (final item in _state.titles)
          CheckboxListTile(
            title: Text(item.title),
            subtitle: item.author.isEmpty ? null : Text(item.author),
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

  Widget _results() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Text('已完成 ${_state.done} 本'),
      const SizedBox(height: 12),
      for (final title in _state.added)
        ListTile(
          leading: const Icon(Icons.check_circle, color: Colors.green),
          title: Text(title),
          subtitle: const Text('已加入書架（不下載）'),
        ),
      for (final title in _state.needsConfirm)
        ListTile(
          leading: const Icon(Icons.help_outline),
          title: Text(title),
          subtitle: const Text('需確認：請自己挑一本加入'),
        ),
      if (_state.phase == FindPhase.searching)
        Padding(
          padding: const EdgeInsets.all(16),
          child: OutlinedButton(
            onPressed: () => setState(() => _state = _state.stop()),
            child: const Text('結束'),
          ),
        ),
    ],
  );
}
