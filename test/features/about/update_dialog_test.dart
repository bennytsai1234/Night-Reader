import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/app_update/app_update_installer.dart';
import 'package:night_reader/core/app_update/app_update_service.dart';
import 'package:night_reader/features/about/update_dialog.dart';

class _FakeInstaller extends AppUpdateInstaller {
  _FakeInstaller({this.failDownload = false}) : super(dio: Dio());

  final bool failDownload;
  final installed = <File>[];

  @override
  Future<File> download(
    UpdateInfo info, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) async {
    if (failDownload) throw StateError('offline');
    onProgress?.call(info.assetSize, info.assetSize);
    return File('night-reader-${info.tagName}.apk');
  }

  @override
  Future<void> install(File apk) async => installed.add(apk);
}

/// 下載一直進行到被取消。
class _HangingInstaller extends _FakeInstaller {
  @override
  Future<File> download(
    UpdateInfo info, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) {
    onProgress?.call(info.assetSize ~/ 4, info.assetSize);
    final cancelled = Completer<File>();
    cancelToken!.whenCancel.then(cancelled.completeError);
    return cancelled.future;
  }
}

const _info = UpdateInfo(
  versionName: '0.4.0',
  tagName: 'v0.4.0',
  updateLog: '- 修正閱讀位置',
  downloadUrl: 'https://example.com/night-reader.apk',
  assetSize: 1024,
  releasePageUrl: 'https://example.com/release',
);

Future<void> _pumpDialog(WidgetTester tester, AppUpdateInstaller installer) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: UpdateDialog(info: _info, installer: installer),
      ),
    ),
  );
}

void main() {
  testWidgets('立即更新 downloads in the app and opens the installer', (
    tester,
  ) async {
    final installer = _FakeInstaller();
    await _pumpDialog(tester, installer);

    expect(find.text('發現新版 0.4.0'), findsOneWidget);
    expect(find.text('• 修正閱讀位置'), findsOneWidget);

    await tester.tap(find.text('立即更新'));
    await tester.pumpAndSettle();

    expect(installer.installed.single.path, 'night-reader-v0.4.0.apk');
    expect(find.text('下載完成，請在系統畫面確認安裝。'), findsOneWidget);

    // 在系統安裝畫面取消後回來，可以再按一次安裝。
    await tester.tap(find.text('安裝'));
    await tester.pumpAndSettle();
    expect(installer.installed, hasLength(2));
  });

  testWidgets('a failed download offers cancel and the release page', (
    tester,
  ) async {
    await _pumpDialog(tester, _FakeInstaller(failDownload: true));

    await tester.tap(find.text('立即更新'));
    await tester.pumpAndSettle();

    expect(find.text('下載失敗，請改到下載頁下載。'), findsOneWidget);
    expect(find.text('重試'), findsNothing);
    expect(find.text('取消'), findsOneWidget);
    expect(find.text('前往下載頁'), findsOneWidget);
  });

  testWidgets('下載中按取消下載：停下回到可以再更新，不安裝', (tester) async {
    final installer = _HangingInstaller();
    await _pumpDialog(tester, installer);

    await tester.tap(find.text('立即更新'));
    await tester.pump();
    expect(find.text('取消下載'), findsOneWidget);
    expect(find.text('立即更新'), findsNothing);

    await tester.tap(find.text('取消下載'));
    await tester.pumpAndSettle();
    expect(find.text('取消下載'), findsNothing);
    expect(find.text('立即更新'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
    expect(installer.installed, isEmpty);
  });

  testWidgets('下載失敗後按前往下載頁：用瀏覽器開下載頁，提示框留著', (tester) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final opened = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      final arguments = call.arguments as Map;
      // 用外部瀏覽器開，不在 App 裡開。
      expect(call.method, 'launch');
      expect(arguments['useWebView'], isFalse);
      expect(arguments['useSafariVC'], isFalse);
      opened.add(arguments['url']);
      return true;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await _pumpDialog(tester, _FakeInstaller(failDownload: true));

    await tester.tap(find.text('立即更新'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('前往下載頁'));
    await tester.pumpAndSettle();

    expect(opened, ['https://example.com/release']);
    expect(find.text('前往下載頁'), findsOneWidget);
  });
}
