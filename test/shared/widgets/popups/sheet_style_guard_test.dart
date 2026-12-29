import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';

import '../../../support/lib_files.dart';
import '../../../support/opener.dart';
import '../../../support/sheet_edges.dart';

/// 守門：從底部滑上來的東西全 App 只有一種樣子（`AppBottomSheet`）。各個面板
/// 自己的測試打開後用 [expectSheetAligned] 量，這裡量共用的動作面板與說明
/// 面板，並擋下另外做一種。
void main() {
  Future<void> open(
    WidgetTester tester,
    Size size,
    double textScale,
    void Function(BuildContext context) show,
  ) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(const SizedBox());
    await pumpOpener(
      tester,
      show,
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expectSheetAligned(tester);
  }

  for (final (size, scale) in const [
    (Size(393, 852), 1.0),
    (Size(320, 640), 1.0),
    (Size(393, 852), 2.0),
    (Size(1024, 1366), 1.0),
  ]) {
    testWidgets('動作面板與說明面板的邊對齊（$size，字級 $scale）', (tester) async {
      await open(
        tester,
        size,
        scale,
        (context) => showAppActionSheet<int>(
          context: context,
          title: '點擊功能',
          message: '至少要留一格「喚起選單」',
          actions: const [
            AppSheetAction(label: '選單', value: 0, selected: true),
            AppSheetAction(label: '下一頁', value: 1, selected: false),
            AppSheetAction(label: '灰的', value: 2, enabled: false),
          ],
        ),
      );
      await open(
        tester,
        size,
        scale,
        (context) => showAppActionSheet<int>(
          context: context,
          title: '字型',
          actions: const [
            AppSheetAction(label: '匯入', value: 0, icon: Icons.add_rounded),
            AppSheetAction(
              label: '刪除',
              value: 1,
              icon: Icons.delete_outline_rounded,
              destructive: true,
            ),
          ],
        ),
      );
      await open(
        tester,
        size,
        scale,
        (context) => GroupedHelpRow.show(
          context,
          title: '會送出什麼',
          sections: const [
            (heading: null, items: ['書名', '章名']),
            (heading: '什麼時候', items: ['按下開始']),
          ],
        ),
      );
    });
  }

  testWidgets('動作面板點一列就收起、傳回那一項；停用的點不動', (tester) async {
    int? picked;
    await pumpOpener(
      tester,
      (context) async {
        picked = await showAppActionSheet<int>(
          context: context,
          title: '字型',
          actions: const [
            AppSheetAction(label: '灰的', value: 1, enabled: false),
            AppSheetAction(label: '可以', value: 2),
          ],
        );
      },
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('灰的'));
    await tester.pumpAndSettle();
    expect(find.byType(GroupedSection), findsOneWidget, reason: '還開著');
    await tester.tap(find.text('可以'));
    await tester.pumpAndSettle();
    expect(find.byType(GroupedSection), findsNothing);
    expect(picked, 2);
  });

  test('底部面板只有一種做法', () {
    // 路由只在 popup_routes.dart 建，只有 AppBottomSheet 用它。
    const allowed = {
      'showModalBottomSheet': <String>{},
      'ModalBottomSheetRoute': {'popup_routes.dart'},
      'pushAppSheet': {'popup_routes.dart', 'app_bottom_sheet.dart'},
      'showBottomSheet': <String>{},
      'CupertinoActionSheet': <String>{},
      'showCupertinoModalPopup': <String>{},
      'DraggableScrollableSheet': <String>{},
      'showDragHandle': <String>{},
    };
    expect(
      [
        for (final file in libDartFiles())
          for (final MapEntry(key: name, value: files) in allowed.entries)
            if (!files.contains(file.uri.pathSegments.last) &&
                RegExp('\\b$name\\b').hasMatch(_code(file)))
              '${file.path}：$name',
      ],
      isEmpty,
      reason: '用 AppBottomSheet 或 showAppActionSheet',
    );
  });

  test('面板裡的卡片不自己寫外距', () {
    // 左右外距由面板統一留（GroupedMarginScope）；這兩處不在面板裡。
    const allowed = {'expandable_rows.dart', 'startup_failure_panel.dart'};
    expect([
      for (final file in libDartFiles())
        if (!allowed.contains(file.uri.pathSegments.last) &&
            RegExp(r'GroupedSection\([^()]*margin: EdgeInsets\.zero')
                .hasMatch(_code(file)))
          file.path,
    ], isEmpty);
  });
}

/// 拿掉註解的原始碼。
String _code(File file) =>
    file.readAsStringSync().replaceAll(RegExp(r'//[^\n]*'), '');
