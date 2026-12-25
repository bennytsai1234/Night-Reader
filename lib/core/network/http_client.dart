import 'package:dio/dio.dart';
import 'package:night_reader/core/network/network_service.dart';

/// HttpClient - 全域 HTTP 客戶端 (專業升級版)
/// 整合 NetworkService 以支援持久化 Cookie 與反爬蟲攔截
class HttpClient {
  static final HttpClient _instance = HttpClient._internal();
  factory HttpClient() => _instance;
  HttpClient._internal();

  Dio get client => NetworkService().dio;
}
