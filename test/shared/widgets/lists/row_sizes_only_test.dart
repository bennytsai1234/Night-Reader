// 替晚建的列佔位時只量大小：高度和平常量的、實際畫出來的都一樣。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

void main() {
  final long = '很長的一段字，會換行。' * 30;
  GroupedTextFieldRow field(
    String text, {
    String? label,
    int max = 1,
    int? min,
    String? hint,
  }) => GroupedTextFieldRow(
    label: label,
    controller: TextEditingController(text: text),
    maxLines: max,
    minLines: min,
    hintText: hint,
  );
  // 沒有字也沒有提示字的框，骨架不畫字。
  const blank = '空的多行輸入框';
  final rows = <String, Widget Function()>{
    '單行輸入框': () => field('短', label: '書名', min: 1),
    '字很長的單行輸入框': () => field(long, label: '目錄網址', min: 1),
    '空的輸入框': () => field('', label: '分類', hint: '沒有填'),
    '多行輸入框': () => field('兩行\n字', max: 8, min: 3),
    '多行輸入框超過上限': () => field(long, max: 8, min: 3),
    blank: () => field('', max: 8, min: 3),
    '會跟著長高的輸入框': () => field('一行', max: 6, min: 1),
    '一般的列': () => GroupedRow(title: '簡介', showChevron: false),
    '有說明的列': () => GroupedRow(title: '標題', subtitle: long),
  };

  for (final scale in [1.0, 1.6]) {
    for (final MapEntry(key: name, value: row) in rows.entries) {
      testWidgets('$name，字級 $scale 倍：只量大小也一樣高', (tester) async {
        late BuildContext context;
        final shown = row();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(AppStyle.paper, Brightness.light),
            home: MediaQuery.withClampedTextScaling(
              minScaleFactor: scale,
              child: Material(
                child: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 360,
                    child: Builder(
                      builder: (inner) {
                        context = inner;
                        return shown;
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        GroupedItemShape of() =>
            GroupedItemShape.of(shown, context: context, width: 360);
        final bare = GroupedItemShape.sizesOnly(of);
        final whole = of();
        expect(bare.height, whole.height);
        expect(bare.height, tester.getSize(find.byWidget(shown)).height);
        // 先只量過大小的字，之後的骨架照樣畫得出來。
        expect(whole.marks, name == blank ? isEmpty : isNotEmpty);
      });
    }
  }
}
