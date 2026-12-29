import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/reader_marks.dart';

class _Marks extends ReaderMarks<int> {
  _Marks(Stream<void> changes, Stream<List<int>> Function() load) {
    watch(changes, load);
  }
}

void main() {
  test('清單交回前又變動，不能用較早的那份匯出', () async {
    final changes = StreamController<void>(sync: true);
    final results = StreamController<List<int>>(sync: true);
    var reads = 0;
    final marks = _Marks(changes.stream, () {
      if (++reads == 1) return results.stream;
      return Stream.value([3]);
    });
    addTearDown(marks.dispose);
    results.add([1]);
    expect(marks.pendingUpdate(), isNull);
    changes.add(null);
    changes.add(null);
    final pending = marks.pendingUpdate();
    expect(pending, isNotNull);
    results.add([2]);
    await pending;
    await marks.pendingUpdate();
    expect(marks.value, [3]);
    expect(marks.pendingUpdate(), isNull);
    expect(reads, 2);
    await changes.close();
    await results.close();
  });

  test('監看讀取錯誤不沿用舊資料，仍可重試', () async {
    final results = StreamController<List<int>>(sync: true);
    var reads = 0;
    final marks = _Marks(
      const Stream.empty(),
      () => switch (++reads) {
        1 => results.stream,
        2 => Stream.error(StateError('讀不到')),
        _ => Stream.value([]),
      },
    );
    addTearDown(marks.dispose);
    results.add([1]);
    results.addError(StateError('讀不到'));
    await expectLater(marks.pendingUpdate(), throwsStateError);
    await marks.pendingUpdate();
    expect(marks.value, isEmpty);
    expect(marks.pendingUpdate(), isNull);
    await results.close();
  });
}
