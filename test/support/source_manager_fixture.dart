import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';

const sampleSourceCount = 300;

/// 三百個網站各一個書源（同網站同類的會自動合併，ADR 0062）；分組、發現、
/// 備註與停用的都有一些。
BookSource _sampleSource(int i) => BookSource.fromJson({
  'bookSourceUrl': 'https://www$i.site${i % 30}.example/path',
  'bookSourceName': '書源 $i',
  'bookSourceGroup': i % 4 == 0
      ? '常用'
      : i % 7 == 0
      ? '繁體,精選'
      : null,
  'bookSourceComment': i % 11 == 0 ? '備註 $i' : null,
  // 0 留給巡檢共用的已啟用書源，避免首列與停用的第 0 筆同序。
  'customOrder': i + 1,
  'enabled': i % 5 != 0,
  'searchUrl': '/search?q={{key}}',
  'exploreUrl': i % 3 == 0 ? '最新::/new' : null,
  'ruleBookInfo': {'name': 'tag.h1@text'},
  'ruleToc': {'chapterList': 'class.toc@tag.a'},
  'ruleContent': {'content': 'id.content@html'},
});

Future<void> seedManagerSources() => getIt<BookSourceDao>().upsertAll([
  for (var i = 0; i < sampleSourceCount; i++) _sampleSource(i),
]);

/// 書源都讀好的書源管理，測試結束時一起釋放。
Future<SourceManagerProvider> loadedSourceManager() async {
  final provider = SourceManagerProvider(entrance: Future<void>.value());
  addTearDown(provider.dispose);
  while (provider.isLoading || provider.totalSourceCount == 0) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  return provider;
}
