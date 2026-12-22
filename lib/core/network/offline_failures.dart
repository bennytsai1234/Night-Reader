import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:night_reader/core/exception/app_exception.dart';

import 'device_network.dart';

/// [error] 是不是「連不上網路」會造成的失敗：連線失敗、逾時，或書源程式自己
/// 接住連線失敗、最後什麼都沒拿到。網站有回應（狀態碼）、要登入或驗證、付費
/// 章節、憑證、檔案與資料庫的錯都不是。
///
/// 只說得出有沒有可能；真的是手機沒網路還要看 [DeviceNetwork]。
bool isNetworkFailure(Object? error) => switch (error) {
  DioException(:final type, :final response, error: final inner) =>
    response == null &&
        switch (type) {
          DioExceptionType.connectionTimeout ||
          DioExceptionType.sendTimeout ||
          DioExceptionType.receiveTimeout ||
          DioExceptionType.connectionError => inner is! AppException,
          DioExceptionType.unknown =>
            inner == null ||
                (inner is! DioException && isNetworkFailure(inner)),
          DioExceptionType.transformTimeout ||
          DioExceptionType.badCertificate ||
          DioExceptionType.badResponse ||
          DioExceptionType.cancel => false,
        },
  SocketException() || HttpException() || HandshakeException() => true,
  // 含規則等網站等過時限（RuleJsStageTimeoutException）。
  TimeoutException() => true,
  NetworkException(:final statusCode) => statusCode == null,
  RuleJsResourceLimitException() => false,
  ContentEmptyException() ||
  TocEmptyException() ||
  SourceException() ||
  RuleJsException() ||
  ParsingException() => true,
  _ => false,
};

/// 一個閱讀頁裡因為手機沒有網路而失敗的地方，與替讀者重試過沒有。
///
/// 一處（開書、一話、一張圖）每次失敗只自動重試一次：重試後又失敗就照一般
/// 失敗處理，讀者自己再試過才重新算。失敗記在這裡，什麼時候重試由畫面上的
/// `OfflineRetry` 決定，沒有畫出來的地方不會重試。
class OfflineFailures extends ChangeNotifier {
  OfflineFailures({DeviceNetwork? network})
    : network = network ?? DeviceNetwork.instance {
    this.network.addListener(_onNetwork);
  }

  final DeviceNetwork network;
  final Map<Object, _Failure> _places = {};

  /// [place] 失敗了；[network] 是 [isNetworkFailure]。
  void failed(Object place, {required bool network}) {
    final automatic = _places.remove(place)?.retrying ?? false;
    if (!network || automatic) return;
    final failure = _places[place] = _Failure(this.network.now());
    failure.offline = this.network.wasOfflineAround(failure.at);
  }

  /// [place] 好了，或不再是要讀的地方。
  void cleared(Object place) => _places.remove(place);

  void clear() => _places.clear();

  /// [place] 這次失敗是因為手機沒有網路，畫面照這樣說明。重試還沒有結果時
  /// 不變，退場中的失敗畫面不會換字。
  bool isOffline(Object? place) => _places[place]?.offline ?? false;

  /// [place] 還在等網路回來替讀者重試。
  bool isWaiting(Object? place) {
    final failure = _places[place];
    return failure != null && failure.offline && !failure.retrying;
  }

  /// 正要替讀者重試 [place]：下一次失敗照一般失敗處理。
  void retrying(Object place) => _places[place]?.retrying = true;

  /// 失敗之後系統才說沒有網路：剛失敗的補認。
  void _onNetwork() {
    var changed = false;
    for (final failure in _places.values) {
      if (failure.offline || !network.wasOfflineAround(failure.at)) continue;
      failure.offline = changed = true;
    }
    if (changed) notifyListeners();
  }

  @override
  void dispose() {
    network.removeListener(_onNetwork);
    super.dispose();
  }
}

class _Failure {
  _Failure(this.at);

  final DateTime at;
  bool offline = false;
  bool retrying = false;
}
