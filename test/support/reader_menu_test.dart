import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_layout.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

import 'reader_menu.dart';

void main() {
  testWidgets('空畫面、其他滑動面板、缺少下方選單都不能算到位', (tester) async {
    expect(readerMenuAt(1), isFalse);
    expect(readerMenuAt(0), isFalse);
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    Widget slide(AxisDirection edge) =>
        GlassSlide(shown: 1, edge: edge, child: const SizedBox(height: 48));
    await tester.pumpWidget(
      Stack(
        alignment: Alignment.topLeft,
        children: [
          ReaderMenuLayout(
            controlsVisible: visible,
            brightnessSide: 0,
            top: slide(AxisDirection.up),
            bottom: const SizedBox.shrink(),
          ),
          slide(AxisDirection.down),
        ],
      ),
    );
    expect(readerMenuAt(1), isFalse);
    await expectLater(
      () => waitForReaderMenu(tester, shown: true),
      throwsStateError,
    );
  });
}
