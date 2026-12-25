import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/features/search/search_model.dart';

import '../../support/pending_searches.dart';

/// 記下每個書源送出的順序。
class _RecordingCallback implements SearchModelCallback {
  final List<String> started = [];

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
  void onSearchFinish({required bool isEmpty}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(ChineseUtils.initialize);
  final writes = searchesInMemory();
  test('sources that answered fast last time are searched first; unmeasured '
      'ones follow in the user order', () async {
    BookSource source(String name, int order, int respondTime) => BookSource(
      bookSourceUrl: 'https://$name.example',
      bookSourceName: name,
      customOrder: order,
    )..respondTime = respondTime;

    final callback = _RecordingCallback();
    await SearchModel(
      callback: callback,
      onResponseWrite: writes.track,
      loader: (_, _, {cancelToken, page = 1}) async => const [],
    ).searchSources(
      key: '夜讀',
      sources: [
        source('未量甲', 0, 180000),
        source('慢', 1, 5000),
        source('舊校驗', 2, 0),
        source('快', 3, 200),
      ],
      precisionSearch: false,
    );

    expect(callback.started, ['快', '慢', '未量甲', '舊校驗']);
  });
}
