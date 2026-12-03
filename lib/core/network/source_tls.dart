import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:http/io_client.dart';
import 'package:night_reader/core/network/interceptors/app_interceptor.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/response_limits.dart';

/// 連書源網站的連線不驗憑證：過期、自簽、網域對不上的憑證都照樣連（同
/// Legado：書源的 OkHttp、Jsoup、封面與 WebView 都不驗，ADR 0063）。書源網站
/// 常放著憑證過期不管，驗了書就讀不到。夜讀自己的服務（App 更新、同步、AI）
/// 各用自己的連線，照常驗。閒置的連線 3 秒就關，同 dio 預設的連線。
///
/// 請求沒帶瀏覽器標識時送夜讀的預設（同 Legado `HttpHelper` 補上
/// `AppConfig.userAgent`）：網路封面與封面存檔不經 [AppInterceptor]，原本送
/// 的是 Dart 自己的標識。經過攔截器的請求已經照網址選好，這個用不到。
///
/// 預設連不到本機與區域網路（[guardedConnection]，ADR 0089）；
/// [allowLocalNetwork] 給書源網址在區域網路的書源與使用者自己的操作。兩種
/// 連線不共用：閒置的連線會被同一個網站的下一個請求接著用，不准連區域網路
/// 的請求不能借到准連的書源開好的連線。
HttpClient sourceHttpClient({bool allowLocalNetwork = false}) {
  final client = HttpClient()
    ..idleTimeout = const Duration(seconds: 3)
    ..badCertificateCallback = ((_, _, _) => true)
    ..userAgent = AppInterceptor.desktopUserAgent;
  if (!allowLocalNetwork) client.connectionFactory = guardedConnection;
  return client;
}

/// 給書源用的 dio 連線（[sourceHttpClient]）。
HttpClientAdapter sourceHttpClientAdapter({bool allowLocalNetwork = false}) =>
    IOHttpClientAdapter(
      createHttpClient: () =>
          sourceHttpClient(allowLocalNetwork: allowLocalNetwork),
    );

/// 網路封面改走 [sourceHttpClient]（連不到區域網路；區域網路書源的封面照
/// 書源抓，見 `SourceCoverLoader`）：在第一張封面載入前換掉
/// [CachedNetworkImageProvider.defaultCacheManager]，快取沿用原本那一份。
/// 開 App 失敗重試時會再呼叫，換上的一直是同一個。
void useSourceConnectionForCovers() {
  CachedNetworkImageProvider.defaultCacheManager = _coverCacheManager;
}

final CacheManager _coverCacheManager = CacheManager(
  Config(
    DefaultCacheManager.key,
    // 封面不經 dio，套不到請求選項的上限；這裡自己包一層（#693）。
    fileService: HttpFileService(
      httpClient: LimitedHttpClient(
        IOClient(sourceHttpClient()),
        ResponseLimits.bytes,
      ),
    ),
  ),
);
