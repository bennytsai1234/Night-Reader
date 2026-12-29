import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show CouldNotRollBackException;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/exception/user_error.dart';

void main() {
  DioException dio(DioExceptionType type, {int? status, Object? error}) {
    final options = RequestOptions(path: 'https://s.example/shelf.json');
    return DioException(
      requestOptions: options,
      type: type,
      error: error,
      response: status == null
          ? null
          : Response(requestOptions: options, statusCode: status),
    );
  }

  test('network failures read as plain Chinese', () {
    expect(userErrorReason(dio(DioExceptionType.connectionError)), '網路連線失敗');
    expect(userErrorReason(dio(DioExceptionType.receiveTimeout)), '連線逾時');
    expect(
      userErrorReason(dio(DioExceptionType.badResponse, status: 403)),
      '伺服器回應錯誤（403）',
    );
    expect(
      userErrorReason(
        dio(
          DioExceptionType.unknown,
          error: const SocketException('Failed host lookup'),
        ),
      ),
      '網路連線失敗',
    );
  });

  test('a file that is not a backup reads as a format problem', () {
    expect(
      userErrorReason(const FormatException('Unexpected character', '<', 0)),
      '資料格式不對',
    );
    expect(
      userErrorReason(const PathNotFoundException('/x', OSError('gone'))),
      '讀寫檔案失敗',
    );
  });

  test('空間不足和其他資料庫錯誤分開，寫進日誌的不帶整句 SQL 與參數', () {
    SqliteException sqlite(int code) => SqliteException(
      extendedResultCode: code,
      message: 'database or disk is full',
      operation: 'executing statement',
      causingStatement: 'INSERT INTO books VALUES (?)',
      parametersToStatement: ['整本書的簡介'],
    );
    // 空間滿、寫檔失敗。
    for (final code in [13, 778]) {
      expect(isStorageFull(sqlite(code)), isTrue, reason: '$code');
    }
    // 一次寫好幾筆時，資料庫已經自己撤回，Drift 再撤回會失敗。
    final rolledBack = CouldNotRollBackException(
      sqlite(13),
      StackTrace.empty,
      sqlite(1),
    );
    expect(isStorageFull(rolledBack), isTrue);
    expect('${loggableError(rolledBack)}', isNot(contains('整本書的簡介')));
    // 唯讀、違反限制、檔案損壞、讀檔失敗。
    for (final code in [8, 1032, 19, 1555, 11, 266]) {
      expect(isStorageFull(sqlite(code)), isFalse, reason: '$code');
      expect(userErrorReason(sqlite(code)), '資料庫存取失敗');
    }
    expect(isStorageFull(StateError('SqliteException')), isFalse);
    expect(userErrorReason(sqlite(13)), '存不進手機，可能是空間不足');

    final logged = '${loggableError(sqlite(13))}';
    expect(logged, contains('SqliteException(13)'));
    expect(logged, isNot(contains('整本書的簡介')));
    expect(logged, isNot(contains('INSERT')));
    final other = StateError('別的錯');
    expect(loggableError(other), same(other));
  });

  test('資料格式不對時，日誌只留說明與位置，不留讀到的內容', () {
    try {
      jsonDecode('{"note": 合成備忘}');
      fail('應該解不開');
    } on FormatException catch (error) {
      expect('$error', contains('合成備忘'));
      expect(
        loggableError(error),
        'FormatException: ${error.message} '
        '(at offset 9)',
      );
    }
    expect(
      loggableError(const FormatException('備份格式有誤')),
      'FormatException: 備份格式有誤',
    );
  });

  test('一般寫入錯誤不能靠代碼或書籍參數判成空間不足', () {
    for (final code in [778, 1034, 1290, 1546, 4618, 4874]) {
      final error = SqliteException(
        extendedResultCode: code,
        message: 'disk I/O error',
        causingStatement: 'INSERT INTO books VALUES (?)',
        parametersToStatement: ['書籍簡介裡寫著 database or disk is full、ENOSPC'],
      );
      // 書庫在背景時可能只傳回文字。撤回也出錯時，仍照原本的原因判斷。
      for (final cause in [error, error.toString()]) {
        final wrapped = CouldNotRollBackException(
          cause,
          StackTrace.empty,
          SqliteException(
            extendedResultCode: 13,
            message: 'database or disk is full',
          ),
        );
        for (final input in [cause, wrapped]) {
          expect(isStorageFull(input), isFalse, reason: '$code');
          expect(userErrorReason(input), '資料庫存取失敗');
          expect(
            loggableError(input),
            'SqliteException($code): disk I/O error',
          );
        }
      }
    }
  });

  test('資料庫明確回報已滿，或寫入失敗另有空間不足的原因', () {
    expect(isStorageFull('SqliteException(13): write failed'), isTrue);
    for (final message in ['No space left on device', 'ENOSPC']) {
      final error = SqliteException(extendedResultCode: 778, message: message);
      expect(isStorageFull(error), isTrue);
      expect(isStorageFull(error.toString()), isTrue);
    }
  });

  test('messages the app already writes in Chinese are kept', () {
    expect(userErrorReason(NetworkException('書源回應異常')), '書源回應異常');
    expect(userErrorReason(Exception('找不到可匯入的資料')), '找不到可匯入的資料');
    expect(userErrorReason(StateError('找不到可閱讀書源')), '找不到可閱讀書源');
    expect(userErrorReason(ParsingException('目錄規則沒有結果')), '目錄規則沒有結果');
  });

  test('app errors wrapping English text do not show it', () {
    expect(
      userErrorReason(ParsingException('FormatException: Unexpected end')),
      '書源解析失敗',
    );
    expect(userErrorReason(NetworkException('Connection reset')), '發生未預期的錯誤');
  });

  test('anything else does not leak an English stack of words', () {
    expect(userErrorReason(StateError('Bad state of controller')), '發生未預期的錯誤');
    expect(failureMessage('匯入', ArgumentError('x')), '匯入失敗：發生未預期的錯誤');
  });
}
