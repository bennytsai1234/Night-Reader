import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/book_detail/widgets/book_toc_chapter_row.dart';
import 'package:night_reader/features/reader/features/highlight/reader_highlight_sheet.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/book/toc_volume_row.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_labeled_row.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

/// 分組卡片的單行列只有一種高度，骨架也是；右側小圖示的字形和文字同一條右緣。
void main() {
  Widget segmented({bool expand = true}) => GlassSegmented<int>(
    expand: expand,
    segments: const [GlassSegment(0, '甲'), GlassSegment(1, '乙')],
    selected: 0,
    onChanged: (_) {},
  );
  const tile = GroupedIconTile(Icons.folder_rounded, tint: AppTint.gold);

  final rows = <String, Widget>{
    '一般': GroupedRow(title: '列', onTap: () {}),
    '帶值': const GroupedRow(title: '列', value: '值'),
    '圖示方塊': GroupedRow(title: '列', leading: tile, onTap: () {}),
    '開關': GroupedSwitchRow(title: '列', value: true, onChanged: (_) {}),
    '圖示方塊加開關': GroupedSwitchRow(
      title: '列',
      leading: tile,
      value: true,
      onChanged: (_) {},
    ),
    '打勾': GroupedCheckRow(title: '列', selected: true, onTap: () {}),
    '展開': const GroupedRow(
      title: '列',
      trailing: ExpandChevron(turn: AlwaysStoppedAnimation(0)),
    ),
    '說明': const GroupedHelpRow(title: '列', sections: []),
    '步進': GroupedContent(
      padding: GroupedContent.stepperPadding,
      child: NumberStepperRow(
        label: '列',
        value: 1,
        min: 0,
        max: 9,
        step: 1,
        onChanged: (_) {},
      ),
    ),
    '標籤加分段': GroupedLabeledRow(label: '列', child: segmented(expand: false)),
    '整列分段': GroupedContent(
      padding: GroupedContent.segmentedPadding,
      child: segmented(),
    ),
    '輸入框': const GroupedTextFieldRow(label: '列'),
    '密碼框': GroupedTextFieldRow(
      label: '列',
      obscureText: true,
      suffix: PasswordRevealButton(revealed: false, onPressed: () {}),
    ),
    '色票': HighlightColorRow(
      selected: HighlightColor.values.first,
      onSelected: (_) {},
    ),
    '章節': BookTocChapterRow(
      title: '列',
      isCurrent: true,
      isLocked: false,
      onTap: () {},
    ),
    '分卷': TocVolumeRow(title: '列', count: 2, collapsed: true, onToggle: () {}),
  };

  Future<void> pump(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(393, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    );
  }

  testWidgets('每一種單行列都是 48 高，同一張卡片與逐列建的卡片都一樣，骨架也是', (tester) async {
    for (final sliced in [false, true]) {
      final section = GroupedSection(
        topGap: 0,
        children: [
          for (final MapEntry(:key, :value) in rows.entries)
            KeyedSubtree(key: ValueKey(key), child: value),
        ],
      );
      await pump(
        tester,
        sliced ? Column(children: section.slices().rows) : section,
      );
      for (final MapEntry(:key, :value) in rows.entries) {
        final row = find.byWidget(value);
        expect(tester.getSize(row).height, 48, reason: '$key，逐列建 $sliced');
        final shape = GroupedItemShape.of(
          value,
          context: tester.element(row),
          width: tester.getSize(row).width,
        );
        expect(shape.height, 48, reason: '$key 的骨架');
      }
    }
  });

  testWidgets('會跟著字長高的輸入框，只有一行字時字在列的正中間，骨架也是', (tester) async {
    final controller = TextEditingController(text: '一行字');
    addTearDown(controller.dispose);
    final row = GroupedTextFieldRow(
      controller: controller,
      minLines: 1,
      maxLines: 5,
    );
    await pump(tester, row);
    final center = tester.getCenter(find.byType(GroupedTextFieldRow)).dy;
    expect(tester.getSize(find.byType(GroupedTextFieldRow)).height, 48);
    expect(
      tester.getCenter(find.byType(EditableText)).dy,
      moreOrLessEquals(center, epsilon: 0.5),
    );
    void expectSkeletonSame() {
      final shape = GroupedItemShape.of(
        row,
        context: tester.element(find.byType(GroupedTextFieldRow)),
        width: 393,
      );
      final box = tester.getRect(find.byType(GroupedTextFieldRow));
      expect(shape.height, moreOrLessEquals(box.height, epsilon: 0.01));
      expect(
        shape.marks.first.rect.top,
        inInclusiveRange(
          tester.getRect(find.byType(EditableText)).top - box.top,
          tester.getRect(find.byType(EditableText)).top - box.top + 4,
        ),
      );
    }

    expectSkeletonSame();
    final top = tester.getTopLeft(find.byType(EditableText)).dy;
    // 長到第二行時，第一行留在原位。
    controller.text = '第一行\n第二行';
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byType(EditableText)).dy, top);
    expect(
      tester.getSize(find.byType(GroupedTextFieldRow)).height,
      greaterThan(48),
    );
    expectSkeletonSame();
  });

  testWidgets('帶副標的列照舊 60', (tester) async {
    for (final leading in [null, tile]) {
      await pump(
        tester,
        GroupedRow(title: '列', subtitle: '副標', leading: leading),
      );
      expect(tester.getSize(find.byType(GroupedRow)).height, 60);
    }
  });

  testWidgets('箭頭、展開箭頭、打勾與眼睛的字形右緣都停在列的內距', (tester) async {
    await tester.runAsync(_loadIcons);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final scale in [1.0, 2.0]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      for (final key in ['一般', '展開', '打勾', '密碼框', '分卷']) {
        final boundary = GlobalKey();
        await pump(
          tester,
          RepaintBoundary(
            key: boundary,
            child: Material(color: Colors.white, child: rows[key]),
          ),
        );
        final ink = await _rightmostInk(tester, boundary);
        expect(
          ink,
          moreOrLessEquals(393 - AppGrouped.rowPadding, epsilon: 0.5),
          reason: '$key，字級 $scale',
        );
      }
    }
  });
}

Future<void> _loadIcons() async {
  final root = Platform.environment['FLUTTER_ROOT']!;
  final bytes = File(
    '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  ).readAsBytesSync();
  await (FontLoader(
    'MaterialIcons',
  )..addFont(Future.value(ByteData.sublistView(bytes)))).load();
}

/// 畫面上最右邊看得清楚的墨在哪裡。
Future<double> _rightmostInk(WidgetTester tester, GlobalKey boundary) async {
  const scale = 4.0;
  final box =
      boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final (width, bytes) = (await tester.runAsync(() async {
    final image = await box.toImage(pixelRatio: scale);
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final width = image.width;
    image.dispose();
    return (width, data!);
  }))!;
  var right = 0;
  for (var i = 0; i < bytes.lengthInBytes; i += 4) {
    if (bytes.getUint8(i + 1) > 200) continue;
    final x = (i ~/ 4) % width;
    if (x > right) right = x;
  }
  return (right + 1) / scale;
}
