import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/search/widgets/search_app_bar.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

/// 搜尋頁首那一排的膠囊由左到右都整顆露在螢幕上、互不重疊。
List<Rect> expectSearchCapsulesInView(WidgetTester tester) {
  final capsules = find.descendant(
    of: find.byType(SearchAppBar),
    matching: find.byType(GlassCapsule),
  );
  expect(capsules, findsNWidgets(4));
  final screen = tester.view.physicalSize.width / tester.view.devicePixelRatio;
  final rects = [for (var i = 0; i < 4; i++) tester.getRect(capsules.at(i))];
  var left = 0.0;
  for (final rect in rects) {
    expect(rect.left, greaterThanOrEqualTo(left - 0.01));
    left = rect.right;
  }
  expect(left, lessThanOrEqualTo(screen));
  return rects;
}
