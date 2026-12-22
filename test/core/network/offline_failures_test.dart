import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/network/device_network.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/offline_failures.dart';

import '../../support/device_network.dart';

final _options = RequestOptions(path: 'https://site.test/1');

DioException _dio(DioExceptionType type, {Object? error, int? status}) =>
    DioException(
      requestOptions: _options,
      type: type,
      error: error,
      response: status == null
          ? null
          : Response<void>(requestOptions: _options, statusCode: status),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('連不上網路會造成的失敗', () {
    test('給讀者看的原因是連線失敗或逾時的都算', () {
      for (final error in <Object>[
        unreachable(_options),
        _dio(DioExceptionType.connectionTimeout),
        _dio(DioExceptionType.sendTimeout),
        _dio(DioExceptionType.receiveTimeout),
        _dio(DioExceptionType.unknown),
        _dio(
          DioExceptionType.unknown,
          error: const SocketException('Software caused connection abort'),
        ),
        const SocketException('Failed host lookup'),
        const HttpException('Connection closed'),
        const HandshakeException('Connection terminated during handshake'),
        TimeoutException('等網站回應超過這一段的時限'),
      ]) {
        expect(
          userErrorReason(error),
          anyOf('網路連線失敗', '連線逾時', '網路錯誤'),
          reason: '$error',
        );
        expect(isNetworkFailure(error), isTrue, reason: '$error');
      }
    });

    test('書源程式接住連線失敗、最後什麼都沒拿到的也算', () {
      for (final error in <Object>[
        ContentEmptyException('章節內容為空'),
        TocEmptyException('目錄為空'),
        SourceException('沒有取得音訊網址'),
        ParsingException('解析失敗'),
        RuleJsException('規則出錯'),
      ]) {
        expect(isNetworkFailure(error), isTrue, reason: '$error');
      }
    });

    test('網站有回應、要登入、付費、憑證、檔案、上限與取消都不算', () {
      for (final error in <Object?>[
        null,
        _dio(DioExceptionType.badResponse, status: 503),
        _dio(DioExceptionType.unknown, status: 403),
        _dio(DioExceptionType.badCertificate),
        _dio(DioExceptionType.cancel),
        _dio(
          DioExceptionType.connectionError,
          error: LocalNetworkBlockedException('192.168.0.2'),
        ),
        _dio(DioExceptionType.unknown, error: ResourceLimitException('回應太大')),
        LoginCheckException('需要登入'),
        LockedChapterException(),
        LocalBookContentException('原檔不在'),
        RuleJsResourceLimitException(RuleJsLimit.time),
        const FileSystemException('讀不到'),
        StateError('找不到書源'),
      ]) {
        expect(isNetworkFailure(error), isFalse, reason: '$error');
      }
    });
  });

  group('哪一處等網路回來', () {
    late DateTime now;
    late DeviceNetwork network;
    late OfflineFailures failures;
    var notified = 0;

    setUp(() {
      now = DateTime(2026, 12, 23, 8);
      notified = 0;
      network = DeviceNetwork(now: () => now);
      failures = OfflineFailures(network: network)
        ..addListener(() => notified++);
      addTearDown(failures.dispose);
    });

    Future<void> tick() => Future<void>.delayed(Duration.zero);

    test('沒有網路時失敗才等；有網路、查不到或不是網路造成的都不等', () async {
      final phone = FakeDeviceNetwork(online: null);
      await tick();
      failures.failed('a', network: true);
      expect(failures.isWaiting('a'), isFalse, reason: '查不到');
      await phone.change(true);
      failures.failed('a', network: true);
      expect(failures.isWaiting('a'), isFalse, reason: '有網路、網站壞掉');
      now = now.add(const Duration(minutes: 1));
      await phone.change(false);
      expect(failures.isWaiting('a'), isFalse, reason: '失敗很久以後才斷網');
      failures.failed('a', network: false);
      expect(failures.isWaiting('a'), isFalse, reason: '不是網路造成的');
      failures.failed('a', network: true);
      expect(failures.isWaiting('a'), isTrue);
      expect(failures.isOffline('a'), isTrue);
      expect(failures.isWaiting('b'), isFalse);
      expect(failures.isWaiting(null), isFalse);
    });

    test('失敗之後系統馬上才說沒有網路：補認並通知', () async {
      final phone = FakeDeviceNetwork();
      await tick();
      failures.failed('a', network: true);
      now = now.add(const Duration(seconds: 1));
      await phone.change(false);
      expect(failures.isWaiting('a'), isTrue);
      expect(notified, 1);
    });

    test('自動重試過又失敗就不再等，讀者自己再試過才重新算', () async {
      final phone = FakeDeviceNetwork();
      await tick();
      await phone.change(false);
      failures
        ..failed('a', network: true)
        ..retrying('a');
      expect(failures.isWaiting('a'), isFalse);
      expect(failures.isOffline('a'), isTrue, reason: '還沒有結果，畫面不換字');
      failures.failed('a', network: true);
      expect(failures.isWaiting('a'), isFalse);
      expect(failures.isOffline('a'), isFalse);
      failures.failed('a', network: true);
      expect(failures.isWaiting('a'), isTrue);
      failures.cleared('a');
      expect(failures.isOffline('a'), isFalse);
    });
  });
}
