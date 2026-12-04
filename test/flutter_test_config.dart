import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// 每個測試檔開始前都會跑（`flutter test` 自動載入）。
///
/// 測試裡沒有真的平台，問「App 資料夾在哪」的平台呼叫在元件測試
/// （`testWidgets`）裡永遠等不到回覆：測試卡住，`--timeout` 也停不了它。
/// 所以每個測試檔一律先換成這裡的假資料夾，放在這個檔自己的暫存目錄，
/// 第一次有人問才建、跑完刪掉。要別的位置的測試照舊自己換
/// [PathProviderPlatform.instance]。
///
/// 不在開跑前就建：用名稱篩選時，一項都沒對到的檔案不跑 `tearDownAll`，
/// 先建好的空資料夾會一直留在暫存區。
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  final provider = TestPathProvider();
  PathProviderPlatform.instance = provider;
  // 介面字的轉換快取是全 App 共用的靜態表，每項測試從空的開始。
  setUp(UiLanguageText.clearCache);
  // 讀本地書之前會先收上次沒做完的原檔更新，只收一次、要讀真的檔案系統：
  // 每項測試當成已經收過，要測收尾的直接呼叫它。
  setUp(LocalBookService.markRecoveredForTesting);
  // 開書時對過的 TXT 分章版本留在這次執行期間；每項測試的書都是新的。
  setUp(() => LocalBookService().forgetTxtChapterChecks());
  tearDownAll(provider.deleteRoot);
  await testMain();
}

/// 文件、支援、暫存、下載、外部儲存都放在 [root] 底下各自的子資料夾。
/// 每次問都建一次，測試刪掉資料夾後再問也拿得到。
class TestPathProvider extends PathProviderPlatform {
  /// 根目錄是系統暫存區裡的新資料夾，第一次問資料夾時才建。
  TestPathProvider();

  String? _root;

  String get root =>
      _root ??= Directory.systemTemp.createTempSync('night_reader_test_').path;

  /// 刪掉根目錄；還沒建過就什麼都不做。
  Future<void> deleteRoot() async {
    final root = _root;
    if (root == null) return;
    try {
      await Directory(root).delete(recursive: true);
    } on FileSystemException {
      // Windows 上檔案還被開著時刪不掉，留給系統清暫存。
    }
  }

  /// 和真的平台一樣，給出去的資料夾已經存在。
  String _dir(String name) {
    final path = p.join(root, name);
    Directory(path).createSync(recursive: true);
    return path;
  }

  @override
  Future<String?> getApplicationDocumentsPath() async => _dir('documents');

  @override
  Future<String?> getApplicationSupportPath() async => _dir('support');

  @override
  Future<String?> getApplicationCachePath() async => _dir('cache');

  @override
  Future<String?> getTemporaryPath() async => _dir('temporary');

  @override
  Future<String?> getLibraryPath() async => _dir('library');

  @override
  Future<String?> getDownloadsPath() async => _dir('downloads');

  @override
  Future<String?> getExternalStoragePath() async => _dir('external');

  @override
  Future<List<String>?> getExternalCachePaths() async => [
    _dir('external_cache'),
  ];

  @override
  Future<List<String>?> getExternalStoragePaths({
    StorageDirectory? type,
  }) async => [_dir('external')];
}
