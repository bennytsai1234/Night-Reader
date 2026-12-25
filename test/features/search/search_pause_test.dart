import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/features/search/search_model.dart';

import '../../support/pending_searches.dart';

/// 記下送出的書源與搜尋是否結束。
class _RecordingCallback implements SearchModelCallback {
  final List<String> started = [];
  bool finished = false;

  @override
  void onSearchProgress({
    required List<String> waitingSources,
    required int completed,
    required int total,
    required int failed,
  }) {
    for (final name in waitingSources) {
      if (!started.contains(name)) started.add(name);
    }
  }

  @override
  void onSearchStart() {}
  @override
  void onSearchSuccess(List<SearchBook> searchBooks) {}
  @override
  void onSearchFailure(SearchFailure failure) {}
  @override
  void onSearchFinish({required bool isEmpty}) => finished = true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(ChineseUtils.initialize);
  final writes = searchesInMemory();
  final sources = [
    for (final name in ['甲', '乙', '丙'])
      BookSource(bookSourceUrl: 'https://$name.example', bookSourceName: name),
  ];

  Future<(SearchModel, Future<void>)> startPaused(
    _RecordingCallback callback,
  ) async {
    final chosen = Completer<void>();
    final model = SearchModel(
      callback: callback,
      onResponseWrite: writes.track,
      loader: (_, _, {cancelToken, page = 1}) async => const [],
    )..pause();
    model.onSourcesChosen = (_) => chosen.complete();

    final search = model.searchSources(
      key: '夜讀',
      sources: sources,
      precisionSearch: false,
    );
    await chosen.future;
    // 讓已排定的書源都走到暫停點。
    await Future<void>(() {});
    return (model, search);
  }

  test('a paused search sends no source until it resumes', () async {
    final callback = _RecordingCallback();
    final (model, search) = await startPaused(callback);
    expect(callback.started, isEmpty);
    expect(callback.finished, isFalse);

    model.resume();
    await search;
    expect(callback.started, ['甲', '乙', '丙']);
    expect(callback.finished, isTrue);
  });

  test('leaving search while paused ends the waiting search', () async {
    final callback = _RecordingCallback();
    final (model, search) = await startPaused(callback);
    model.dispose();

    await search.timeout(const Duration(seconds: 1));
    expect(callback.started, isEmpty);
  });
}
