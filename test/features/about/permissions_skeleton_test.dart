// 權限狀態查完前不知道各列寫什麼，骨架留白；查完直接換場成內容（ADR 0100）。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/platform/app_permission_service.dart';
import 'package:night_reader/features/about/privacy_pages.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

class _DelayedGateway implements AppPermissionGateway {
  final Completer<AppPermissionState> notification = Completer();

  @override
  Future<AppPermissionState> status(AppPermissionTarget target) =>
      notification.future;

  @override
  Future<AppPermissionState> request(AppPermissionTarget target) async =>
      AppPermissionState.granted;

  @override
  Future<bool> openSystemSettings() async => true;
}

void main() {
  testWidgets('權限狀態查完前留白，查完直接換成內容', (tester) async {
    tester.view.physicalSize = const Size(393, 852) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final gateway = _DelayedGateway();
    final service = AppPermissionService(
      gateway: gateway,
      isAndroid: () => true,
      isIOS: () => false,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => PermissionsPage(service: service),
                  ),
                ),
                child: const Text('開啟'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開啟'));
    await tester.pump();
    final list = find.byType(GroupedListView, skipOffstage: false);
    final route = ModalRoute.of(tester.element(list))!;
    while (!route.animation!.isCompleted) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    // 系統權限查詢比換頁慢時：不轉圈、不畫估的骨架。
    List<Rect> marks() => [
      for (final element
          in find
              .descendant(of: list, matching: find.byType(SkeletonShapes))
              .evaluate())
        ...(element.widget as SkeletonShapes)
            .shapes((element.renderObject! as RenderBox).size)
            .map((shape) => shape.rect),
    ];
    await tester.pump(const Duration(seconds: 1));
    expect(marks(), isEmpty);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('開啟系統設定'), findsNothing);

    gateway.notification.complete(AppPermissionState.granted);
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(marks(), isEmpty, reason: '第 $i 格');
    }
    await tester.pumpAndSettle();
    expect(find.byType(SkeletonShapes), findsNothing);
    expect(find.text('已允許'), findsOneWidget);
    expect(find.text('開啟系統設定'), findsOneWidget);
    // 同一張卡片有一列帶列首圖示，其他列也帶（docs/design/components.md
    // 「分組清單」）。
    for (final row in tester.widgetList<GroupedRow>(
      find.descendant(of: list, matching: find.byType(GroupedRow)),
    )) {
      expect(row.leading, isNotNull, reason: '「${row.title}」少了列首圖示');
    }
  });
}
