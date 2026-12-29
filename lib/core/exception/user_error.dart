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
    error is CouldNotRollBackException ||
    (error is String && _sqliteHeader.hasMatch(error));

/// SQLITE_FULL 明確表示已滿。寫檔、同步、截斷或共用記憶體失敗也可能另有
/// 原因，必須同時有空間不足的訊息，才允許未上架的新書只在畫面上顯示。
bool isStorageFull(Object error) {
  final sqlite = _sqliteError(error);
  if (sqlite == null) return false;
  return sqlite.code == 13 ||
      (_writeErrors.contains(sqlite.code) && _noSpace.hasMatch(sqlite.message));
}

const _writeErrors = {778, 1034, 1290, 1546, 4618, 4874};
final _noSpace = RegExp(
  r'\b(database or disk is full|no space left on device|ENOSPC)\b',
  caseSensitive: false,
);

/// 寫進日誌的錯誤。資料庫的錯誤原文帶著整句 SQL 與全部參數（整本書的簡介、
/// 變數），只留錯誤代碼與說明；資料格式不對時，原文會帶一段讀到的內容，只留
/// 說明與位置。其他照原樣。
Object loggableError(Object error) => switch (_sqliteError(error)) {
  final sqlite? => 'SqliteException(${sqlite.code}): ${sqlite.message}',
  null => switch (error) {
    FormatException(:final message, :final offset) =>
      'FormatException: $message${offset == null ? '' : ' (at offset $offset)'}',
    _ => error,
  },
};

/// 直接讀錯誤欄位，不展開 SQL 和參數。書庫在背景、只傳回文字時，也只讀
/// 第一行，避免把簡介裡的字當成錯誤原因或寫進日誌。
({int code, String message})? _sqliteError(Object error) {
  switch (error) {
    case DriftWrappedException(:final cause?):
    case CouldNotRollBackException(:final cause):
      // SQLite 有時已經自己撤回整筆，Drift 再撤回失敗仍要看原本的原因。
      return _sqliteError(cause);
    case DriftRemoteException(:final remoteCause):
      return _sqliteError(remoteCause);
    case SqliteException():
      return (
        code: error.extendedResultCode,
        message: [
          if (error.operation case final operation?) 'while $operation',
          error.message,
          ?error.explanation,
        ].join(', ').split('\n').first,
      );
    case String():
      final header = _sqliteHeader.firstMatch(error);
      if (header == null) return null;
      final code = int.tryParse(header[1]!);
      if (code != null) return (code: code, message: header[2]!);
  }
  return null;
}

final _sqliteHeader = RegExp(r'^SqliteException\((\d+)\)(?:: *)?([^\r\n]*)');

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
