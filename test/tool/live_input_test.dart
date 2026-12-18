import 'package:flutter_test/flutter_test.dart';

import '../live/live_input.dart';

void main() {
  test('並行數只有未指定才採用預設值', () {
    expect(positiveSetting({}, 'NR_PARALLEL', 4), 4);
    expect(positiveSetting({'NR_PARALLEL': '2'}, 'NR_PARALLEL', 4), 2);
    for (final raw in ['', '0', '-1', 'abc']) {
      expect(
        () => positiveSetting({'NR_PARALLEL': raw}, 'NR_PARALLEL', 4),
        throwsArgumentError,
      );
    }
  });

  test('章節從零起算，保留順序並拒絕混有無效項目的清單', () {
    expect(chapterSelection(null), [0, 5, 20]);
    expect(chapterSelection('2, 0,2'), [2, 0]);
    for (final raw in ['', '0,', '1,-1', 'a,2']) {
      expect(() => chapterSelection(raw), throwsArgumentError);
    }
  });
}
