import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/download/download_failure.dart';
import 'package:night_reader/core/engine/source_isolate/isolate_channel.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/network/cloudflare.dart';
import 'package:night_reader/core/source/source_interaction.dart';

DioException response(int code) {
  final options = RequestOptions(path: 'https://book.example/c/1');
  return DioException.badResponse(
    statusCode: code,
    requestOptions: options,
    response: Response<void>(requestOptions: options, statusCode: code),
  );
}

DownloadFailure content(Object error) =>
    DownloadFailure.of(error, part: DownloadPart.content);

void main() {
  final options = RequestOptions(path: 'https://book.example/c/1');

  // 每一種都要說清楚發生什麼、讀者能怎麼處理，不落到含糊的說法。
  final cases = <String, (Object, String, String)>{
    '403': (response(403), '網站拒絕', '換源'),
    '404': (response(404), '網站找不到', '校驗書源'),
    '429': (response(429), '網站限制頻率', '隔一段時間再重試'),
    '503': (response(503), '網站出錯', '稍後重試'),
    'timeout': (
      DioException.connectionTimeout(
        timeout: const Duration(seconds: 15),
        requestOptions: options,
      ),
      '網站回應太慢',
      '稍後重試',
    ),
    'offline': (
      DioException.connectionError(
        requestOptions: options,
        reason: 'Failed host lookup',
        error: const SocketException('Failed host lookup'),
      ),
      '連不上網站',
      '檢查網路',
    ),
    'cloudflare checkbox': (
      DioException(
        requestOptions: options,
        error: HumanVerificationRequiredException(),
      ),
      '網站要真人驗證',
      '換源',
    ),
    'login wall': (LoginCheckException('目錄需要登入後閱讀'), '要登入', '登入書源'),
    'rule js error': (
      RuleJsException('TypeError: Cannot read property "text" of null'),
      '書源抓不到正文',
      'AI 修復',
    ),
    'empty content': (ContentEmptyException('章節內容為空'), '書源抓不到正文', '校驗'),
    // #693：回應超過夜讀的大小上限，只有這一章失敗，說得出原因。
    'content too large': (
      ResourceLimitException('這一頁的內容太大，超過夜讀的大小上限（24 MiB），沒有載入'),
      '內容太大',
      '上限',
    ),
    'content too large wrapped by dio': (
      DioException(
        requestOptions: options,
        type: DioExceptionType.unknown,
        error: ResourceLimitException('這一頁的內容太大，超過夜讀的大小上限（24 MiB），沒有載入'),
      ),
      '內容太大',
      '上限',
    ),
    'content too large as text from another isolate': (
      IsolateTaskError('這一頁的內容太大，超過夜讀的大小上限（24 MiB），沒有載入'),
      '內容太大',
      '上限',
    ),
    'disk full': (
      const FileSystemException(
        'Cannot write',
        '/data/book.txt',
        OSError('No space left on device', 28),
      ),
      '空間不足',
      '清出空間',
    ),
    'a 403 wrapped by a failing cookie save': (
      DioException(
        requestOptions: options,
        response: Response<void>(requestOptions: options, statusCode: 403),
        error: Exception('cookie jar is read-only'),
      ),
      '網站拒絕',
      '換源',
    ),
    'a Dio error wrapping another one': (
      DioException(requestOptions: options, error: response(404)),
      '網站找不到',
      '校驗書源',
    ),
    'offline, as text from another isolate': (
      IsolateTaskError('SocketException: Failed host lookup: book.example'),
      '連不上網站',
      '檢查網路',
    ),
    'a connection timeout, as text from another isolate': (
      IsolateTaskError(
        'DioException [connection timeout]: The request connection took '
        'longer than 0:00:15.000000 and it was aborted.',
      ),
      '網站回應太慢',
      '稍後重試',
    ),
    for (final kind in ['send', 'receive', 'transform'])
      'a $kind timeout, as text from another isolate': (
        IsolateTaskError('DioException [$kind timeout]: took too long'),
        '網站回應太慢',
        '稍後重試',
      ),
    'a connection error, as text from another isolate': (
      IsolateTaskError(
        'DioException [connection error]: The connection errored: '
        'Connection closed before full header was received',
      ),
      '連不上網站',
      '檢查網路',
    ),
    'a bad certificate, as text from another isolate': (
      IsolateTaskError(
        'DioException [bad certificate]: The certificate of the response '
        'is not approved.',
      ),
      '網站憑證有問題',
      '換源',
    ),
    // 開頭的 Dio 種類不搶先：後面帶著排在前面的原因時照那個原因。
    'a connection error caused by a handshake, as text': (
      IsolateTaskError(
        'DioException [connection error]: The connection errored: '
        'HandshakeException: Handshake error in client',
      ),
      '網站憑證有問題',
      '換源',
    ),
    'a timeout on a response over the size limit, as text': (
      IsolateTaskError('DioException [receive timeout]: 回應超過夜讀的大小上限'),
      '內容太大',
      '大小上限',
    ),
    // 書源規則的錯誤訊息引用到 Dio 的字樣：不是連線錯誤。
    'a JS error quoting a Dio error, as text from another isolate': (
      IsolateTaskError('throw "DioException [connection error]"'),
      '夜讀出錯',
      'App 日誌',
    ),
    // 規則解析錯誤只剩文字時和保有種類時一樣：引用的規則與原始錯誤裡有
    // 連線錯誤的字也算書源的問題。
    'a parsing error quoting a connection error, as text': (
      IsolateTaskError(
        ParsingException(
          '解析字串失敗',
          mode: 'js',
          rule: 'throw "DioException [connection error]"',
          originalError: DioException(
            requestOptions: options,
            type: DioExceptionType.connectionError,
            error: const SocketException('Network is unreachable'),
          ),
        ).toString(),
      ),
      '書源抓不到正文',
      '換源',
    ),
    'a captcha the source wants typed in': (
      SourceVerificationException(null),
      '要輸入驗證碼',
      '登入書源',
    ),
    'text from another isolate': (
      IsolateTaskError(HumanVerificationRequiredException().message),
      '網站要真人驗證',
      '換源',
    ),
  };
  for (final MapEntry(key: name, value: (error, reason, remedy))
      in cases.entries) {
    test('$name: $reason, $remedy', () {
      final failure = content(error);
      expect(failure.reason, reason);
      expect(failure.message, contains(remedy));
      expect(failure.message, isNot(contains('未預期')));
    });
  }

  test('a bug in 夜讀 itself says so and how to report it', () {
    Object? error;
    try {
      (null as dynamic).text;
    } catch (e) {
      error = e;
    }
    final failure = content(error!);
    expect(failure, same(DownloadFailure.appError));
    expect(failure.message, contains('重試'));
    expect(failure.message, contains('App 日誌'));
  });

  test('a comic page with no images, or an image URL that returns a page, '
      'is the source not giving images', () {
    for (final error in [
      const FormatException('這一話的正文裡沒有圖'),
      const FormatException('網站回的不是圖：https://book.example/1.jpg'),
    ]) {
      final failure = DownloadFailure.of(error, part: DownloadPart.images);
      expect(failure.reason, '書源抓不到圖片');
      expect(failure.message, contains('換源'));
    }
  });

  test('a source that returns no TOC names the TOC', () {
    expect(
      DownloadFailure.of(
        TocEmptyException('目錄為空'),
        part: DownloadPart.toc,
      ).message,
      startsWith('書源抓不到目錄'),
    );
  });

  test('an already classified failure passes through unchanged', () {
    expect(
      content(DownloadFailure.sourceDeleted),
      DownloadFailure.sourceDeleted,
    );
  });
}
