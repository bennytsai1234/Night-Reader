import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';

/// 建一個暫存資料夾，測試結束時刪掉。
Future<Directory> tempFolder([String prefix = 'nr_test']) async {
  final folder = await Directory.systemTemp.createTemp(prefix);
  addTearDown(() => folder.delete(recursive: true));
  return folder;
}

/// 同 [tempFolder]，給時間是假的、等不了檔案的測試。
Directory tempFolderSync() {
  final folder = Directory.systemTemp.createTempSync('nr_test');
  addTearDown(() => folder.deleteSync(recursive: true));
  return folder;
}

/// App 的文件、支援與暫存都放在一個暫存資料夾，測試結束時刪掉。
Future<Directory> useTempRoots() async {
  final root = await tempFolder();
  AppStoragePaths.useRoots((
    documents: root.path,
    support: root.path,
    temporary: root.path,
  ));
  return root;
}

/// 放本地書檔案的暫存資料夾；刪掉之前先關掉開著的書。
Future<Directory> localBookFolder() async {
  final folder = await tempFolder();
  addTearDown(LocalBookService().closeOpenFile);
  return folder;
}
