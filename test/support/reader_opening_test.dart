import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_harness.dart';

void main() {
  testWidgets('點書後閱讀頁沒出現，不能因為沒有載入遮罩就通過', (tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: GestureDetector(onTap: () {}, child: const Text('未開啟')),
      ),
    );
    await expectLater(
      () => openReader(tester, '未開啟', 5),
      throwsA(
        isA<StateError>().having((e) => e.message, "原因", contains("閱讀頁仍未就緒")),
      ),
    );
  });
}
