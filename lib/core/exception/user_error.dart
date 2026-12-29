import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart'
    show CouldNotRollBackException, DriftWrappedException;
import 'package:drift/native.dart' show SqliteException;
import 'package:drift/isolate.dart' show DriftRemoteException;
import 'package:flutter/services.dart' show PlatformException;
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';

/// 「[action]失敗：原因」給畫面用，原始錯誤寫進 App 日誌。
///
/// 呼叫端自己已經寫過日誌時改用 [userErrorReason]，免得同一個錯誤記兩次。
String failureMessage(String action, Object error, [StackTrace? stackTrace]) {
  final logged = loggableError(error);
  AppLog.e('$action失敗: $logged', error: logged, stackTrace: stackTrace);
  return '$action失敗：${userErrorReason(error)}';
}

/// 進度、換源和下載共用。書庫在背景執行時，寫入失敗會由
/// [DriftRemoteException] 帶回；直接讀寫本機書庫則收到原本的錯。
bool isStorageFailure(Object error) =>
    error is FileSystemException ||
    error is SqliteException ||
    error is DriftWrappedException ||
    error is DriftRemoteException ||
    error is CouldNotRollBackException;

/// 資料庫寫不進去，因為手機空間滿了。資料本身不對、讀不出來、唯讀、結構損壞
/// 這類不算。
bool isStorageFull(Object error) => _writeRefused.contains(_sqliteCode(error));

/// SQLITE_FULL，與寫檔、同步、配置共用記憶體失敗的 SQLITE_IOERR。
const Set<int> _writeRefused = {13, 778, 1034, 1290, 1546, 4618, 4874};

/// 寫進日誌的錯誤。資料庫的錯誤原文帶著整句 SQL 與全部參數（整本書的簡介、
/// 變數），只留錯誤代碼與說明；其他照原樣。
Object loggableError(Object error) => switch (_sqliteError(error)) {
  null => error,
  final text => text.split('\n').first,
};

int? _sqliteCode(Object error) => switch (_sqliteError(error)) {
  null => null,
  final text => int.parse(_sqlitePrefix.firstMatch(text)!.group(1)!),
};

/// 書庫在另一個 isolate 時，原本的錯誤可能只剩它的文字。
String? _sqliteError(Object error) => switch (error) {
  DriftWrappedException(:final cause?) => _sqliteError(cause),
  DriftRemoteException(:final remoteCause) => _sqliteError(remoteCause),
  // 空間滿時 SQLite 自己就撤回整筆，Drift 再撤回一次會失敗；看原本的原因。
  CouldNotRollBackException(:final cause) => _sqliteError(cause),
  SqliteException() ||
  String() when _sqlitePrefix.hasMatch('$error') => '$error',
  _ => null,
};

final RegExp _sqlitePrefix = RegExp(r'^SqliteException\((\d+)\)');

/// 給使用者看的一句錯誤原因。
///
/// 書源與 App 自己丟出的錯誤本來就是中文，照原文（解析錯誤常把英文的
/// 底層錯誤包進來，那種寫「書源解析失敗」）；網路、檔案、格式與
/// 資料庫這類系統錯誤的原文是英文技術訊息，換成固定的白話說法；其他
/// 認不出的一律「發生未預期的錯誤」，細節看日誌。
String userErrorReason(Object error) {
  return switch (error) {
    ParsingException(:final message) => _chinese(message) ?? '書源解析失敗',
    AppException(:final message) => _chinese(message) ?? '發生未預期的錯誤',
    DioException() => _networkReason(error),
    SocketException() || HttpException() || HandshakeException() => '網路連線失敗',
    TimeoutException() => '連線逾時',
    FormatException() => '資料格式不對',
    FileSystemException() => '讀寫檔案失敗',
    _ when isStorageFull(error) => '存不進手機，可能是空間不足',
    _ when isStorageFailure(error) => '資料庫存取失敗',
    PlatformException() => '系統功能呼叫失敗',
    _ => _chineseMessage(error) ?? '發生未預期的錯誤',
  };
}

String _networkReason(DioException error) {
  return switch (error.type) {
    DioExceptionType.connectionTimeout ||
    DioExceptionType.sendTimeout ||
    DioExceptionType.receiveTimeout ||
    DioExceptionType.transformTimeout => '連線逾時',
    DioExceptionType.connectionError => '網路連線失敗',
    DioExceptionType.badCertificate => '網站憑證有問題',
    DioExceptionType.badResponse => switch (error.response?.statusCode) {
      final code? => '伺服器回應錯誤（$code）',
      null => '伺服器回應錯誤',
    },
    DioExceptionType.cancel => '已取消',
    DioExceptionType.unknown => switch (error.error) {
      final Object inner when inner is! DioException => userErrorReason(inner),
      _ => '網路錯誤',
    },
  };
}

/// 程式裡 `throw Exception('中文')`、`StateError('中文')` 這類訊息：去掉
/// Dart 加上的英文前綴後，有中文就照用。
String? _chineseMessage(Object error) => _chinese(error.toString());

String? _chinese(String message) {
  final text = message.replaceFirst(_dartPrefix, '').trim();
  return _cjk.hasMatch(text) ? text : null;
}

final RegExp _dartPrefix = RegExp(
  r'^(Exception|Bad state|Invalid argument\(s\)|Unsupported operation)'
  r'(\s*\([^)]*\))?:\s*',
);
final RegExp _cjk = RegExp(r'[㐀-鿿]');
