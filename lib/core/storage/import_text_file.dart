import 'dart:io';

import 'package:night_reader/core/exception/app_exception.dart';

/// 從外面拿來匯入的文字檔（書源、書架、替換規則的 JSON）一次讀進記憶體的
/// 上限（#693）。量到最大的是 3000 個書源的檔，16.7 MiB；JSON 解開後在記憶體
/// 裡還要再多好幾倍，取和同步資料檔同一個數字。
const int maxImportTextFileBytes = 64 * 1024 * 1024;

/// 匯入的文字檔超過 [maxImportTextFileBytes]。
class ImportFileTooLargeException extends AppException {
  ImportFileTooLargeException()
    : super('檔案太大（超過 ${maxImportTextFileBytes ~/ (1024 * 1024)} MiB），沒有匯入');
}

/// 讀要匯入的文字檔；讀之前先看檔長，太大就丟 [ImportFileTooLargeException]。
Future<String> readImportTextFile(
  String path, {
  int maxBytes = maxImportTextFileBytes,
}) async {
  final file = File(path);
  if (await file.length() > maxBytes) throw ImportFileTooLargeException();
  return file.readAsString();
}
