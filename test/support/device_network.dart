// 測試裡的手機網路：代替原生端回答有沒有網路，並讓網站跟著連得上或連不上。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/network/device_network.dart';
import 'package:night_reader/core/network/network_service.dart';

/// 原生端的 `DeviceNetwork`；測試結束自動拆掉。
class FakeDeviceNetwork {
  FakeDeviceNetwork({this.online = true}) {
    _messenger.setMockMethodCallHandler(DeviceNetwork.channel, (call) async {
      calls.add(call.method);
      return call.method == 'watch' ? online : null;
    });
    addTearDown(
      () => _messenger.setMockMethodCallHandler(DeviceNetwork.channel, null),
    );
  }

  static TestDefaultBinaryMessenger get _messenger =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// null 是系統查不到。
  bool? online;
  final List<String> calls = [];

  /// 系統通知有沒有網路變了。
  Future<void> change(bool? online) {
    this.online = online;
    return _messenger.handlePlatformMessage(
      DeviceNetwork.channel.name,
      DeviceNetwork.channel.codec.encodeMethodCall(
        MethodCall('changed', online),
      ),
      (_) {},
    );
  }
}

/// 手機沒有網路時，連網站拿到的錯誤。
DioException unreachable(RequestOptions options) =>
    DioException.connectionError(
      requestOptions: options,
      reason: 'offline',
      error: const SocketException('Network is unreachable'),
    );

/// App 的連線換成記憶體裡的網站：[reachable] 時每一頁都回 [html]，否則連線
/// 失敗。在 `tester.runAsync` 裡 [install]。
class FakeWebsite implements HttpClientAdapter {
  FakeWebsite({this.html = '', this.reachable = true});

  String html;
  bool reachable;
  int status = 200;

  /// 收到幾次請求。
  int requests = 0;

  Future<void> install() async {
    await NetworkService().init(ephemeral: true);
    NetworkService().dio
      ..interceptors.clear()
      ..httpClientAdapter = this;
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    if (!reachable) throw unreachable(options);
    return ResponseBody.fromBytes(
      utf8.encode(html),
      status,
      headers: {
        Headers.contentTypeHeader: ['text/html; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
