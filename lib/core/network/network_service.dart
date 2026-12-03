import 'dart:io';

import 'package:dio/dio.dart';
import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:night_reader/core/network/interceptors/app_interceptor.dart';
import 'package:night_reader/core/network/interceptors/cloudflare_interceptor.dart';
import 'package:night_reader/core/network/interceptors/lenient_cookie_manager.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/source_proxy.dart';
import 'package:night_reader/core/utils/network_utils.dart';

/// 書源的連線（[dio]：Cookie、轉址、Cloudflare 攔截器，憑證不驗，見
/// [sourceHttpClient]），和夜讀自己的服務用的連線（[appDio]）。[dio] 的請求
/// 照它的 [SourceNetPolicy] 擋本機與區域網路，沒有書源的請求一律擋；使用者
/// 自己操作的請求帶 [SourceNetPolicy.anyNetwork]（ADR 0089）。
class NetworkService {
  static final NetworkService _instance = NetworkService._internal();
  factory NetworkService() => _instance;
  NetworkService._internal();

  late Dio _dio;
  late CookieJar _cookieJar;

  Dio get dio => _dio;
  CookieJar get cookieJar => _cookieJar;

  /// 夜讀自己的服務（App 更新）用的連線：照常驗憑證，不帶書源的 Cookie 與
  /// 攔截器。書源的請求走 [dio]。
  final Dio appDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 15),
    ),
  );

  bool _isInitialized = false;

  /// [cookieJar] 給了就用它：書源 isolate 用一個轉給主 isolate 的 jar，
  /// Cookie 檔只有主 isolate 寫（ADR 0028）。
  Future<void> init({bool ephemeral = false, CookieJar? cookieJar}) async {
    if (_isInitialized) return;

    if (cookieJar != null) {
      _cookieJar = cookieJar;
    } else if (ephemeral) {
      // 背景 isolate：用記憶體 cookie jar，避開 path_provider (platform channel)，
      // 並避免多個校驗 isolate 同時寫入同一個 .cookies 檔造成競爭。
      _cookieJar = CookieJar();
    } else {
      final appDocDir = await _resolveCookieDirectoryRoot();
      final cookiePath = p.join(appDocDir.path, '.cookies');
      final dir = Directory(cookiePath);
      if (!await dir.exists()) await dir.create(recursive: true);

      _cookieJar = PersistCookieJar(storage: FileStorage(cookiePath));
    }

    _dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 15),
      ),
    )..httpClientAdapter = SourceProxyAdapter();

    // 最先：中文網域換成 punycode，Cookie 與後面的攔截器看到的是送出的網址；
    // 記下請求屬於哪個書源（能不能連區域網路），轉址與重送照它。
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          options.path = NetworkUtils.toRequestUrl(options.path);
          SourceNetPolicy.stamp(options);
          // AI 試跑時規則讀過登入資料，就不能連原本沒用到的網站（ADR
          // 0054）。轉址的下一站是網站給的，不擋：登入資料在轉到別的網站
          // 時已經拿掉（AppInterceptor）。
          if (!options.extra.containsKey(
            AppInterceptor.manualRedirectCountKey,
          )) {
            try {
              SourceNetPolicy.of(options)
                  .checkCredentialLeak(options.uri.toString());
            } on CredentialLeakBlockedException catch (error) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  error: error,
                  message: error.message,
                ),
              );
              return;
            }
          }
          AppInterceptor.rememberSourceCookie(options);
          handler.next(options);
        },
      ),
    );
    _dio.interceptors.add(LenientCookieManager(_cookieJar));
    // 在 Cookie 管理器之後：看得到載入的通行 Cookie，也先存下檢查頁的 Cookie。
    _dio.interceptors.add(
      CloudflareInterceptor(_dio, _cookieJar.saveFromResponse),
    );
    _dio.interceptors.add(AppInterceptor());

    _isInitialized = true;
  }

  Future<Directory> _resolveCookieDirectoryRoot() async {
    try {
      return await getApplicationDocumentsDirectory();
    } on MissingPluginException {
      final fallbackDir = Directory(
        p.join(Directory.systemTemp.path, 'night_reader'),
      );
      if (!await fallbackDir.exists()) {
        await fallbackDir.create(recursive: true);
      }
      return fallbackDir;
    }
  }

  /// 快速 GET 請求
  Future<Response> get(
    String url, {
    Map<String, dynamic>? queryParameters,
    Options? options,
  }) async {
    return await _dio.get(
      url,
      queryParameters: queryParameters,
      options: options,
    );
  }

  /// 快速 POST 請求
  Future<Response> post(String url, {dynamic data, Options? options}) async {
    return await _dio.post(url, data: data, options: options);
  }

  /// 手動保存 Cookie (用於 WebView 同步等場景)
  Future<void> saveCookies(String url, String cookieStr) async {
    final uri = Uri.parse(url);
    final cookie = parseSetCookieValueLenient(
      cookieStr,
      ignoreInvalidCookies: true,
    );
    if (cookie == null) return;
    await _cookieJar.saveFromResponse(uri, [cookie]);
  }
}
