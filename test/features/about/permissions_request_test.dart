import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/platform/app_permission_service.dart';
import 'package:night_reader/features/about/privacy_pages.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

/// 同 permission_handler：前一個還沒問完又問，平台會丟錯。
class _Gateway implements AppPermissionGateway {
  Completer<AppPermissionState>? asking;
  AppPermissionState current = AppPermissionState.denied;
  Object? error;
  int requests = 0;

  @override
  Future<AppPermissionState> status(AppPermissionTarget target) async =>
      current;

  @override
  Future<AppPermissionState> request(AppPermissionTarget target) async {
    requests++;
    if (error case final error?) throw error;
    if (asking != null) {
      throw PlatformException(code: 'PermissionHandler.PermissionManager');
    }
    final answer = asking = Completer();
    current = await answer.future;
    asking = null;
    return current;
  }

  @override
  Future<bool> openSystemSettings() async => true;
}

void main() {
  Future<void> open(WidgetTester tester, _Gateway gateway) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: PermissionsPage(
          service: AppPermissionService(
            gateway: gateway,
            isAndroid: () => true,
            isIOS: () => false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('連點「通知」只問一次，問完照樣換成新的狀態', (tester) async {
    final gateway = _Gateway();
    await open(tester, gateway);

    await tester.tap(find.text('通知'));
    await tester.tap(find.text('通知'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(gateway.requests, 1);

    gateway.asking!.complete(AppPermissionState.granted);
    await tester.pumpAndSettle();
    expect(find.text('已允許'), findsOneWidget);
  });

  testWidgets('系統問不出來時說明原因，還能再按', (tester) async {
    final gateway = _Gateway()..error = PlatformException(code: 'no_activity');
    await open(tester, gateway);

    await tester.tap(find.text('通知'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('系統功能呼叫失敗'), findsOneWidget);

    gateway.error = null;
    await tester.tap(find.text('通知'));
    await tester.pump();
    expect(gateway.requests, 2);
    gateway.asking!.complete(AppPermissionState.granted);
    await tester.pumpAndSettle(const Duration(seconds: 1));
  });
}
