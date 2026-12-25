import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/features/downloads/download_manager_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:provider/provider.dart';

/// 下載服務，資料庫裡的任務載入完才回來。
Future<DownloadService> openDownloadService() async {
  final service = DownloadService();
  final loaded = Completer<void>();
  void onLoaded() => loaded.complete();
  service.addListener(onLoaded);
  await loaded.future;
  service.removeListener(onLoaded);
  return service;
}

Future<void> pumpDownloadManager(
  WidgetTester tester,
  DownloadService service, {
  ThemeData? theme,
}) => tester.pumpWidget(
  ChangeNotifierProvider<DownloadService>.value(
    value: service,
    child: MaterialApp(
      theme: theme ?? buildAppTheme(AppStyle.paper, Brightness.light),
      home: const DownloadManagerPage(),
    ),
  ),
);
