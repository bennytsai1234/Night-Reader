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

  test('切到分頁時：第一次不自己重讀，再切來才重讀；讀到了就不再讀', () async {
    var reads = 0;
    final marks = _Marks(
      const Stream.empty(),
      () => ++reads == 1 ? Stream.error(StateError('讀不到')) : Stream.value([1]),
    );
    addTearDown(marks.dispose);
    await pumpEventQueue();
    expect(marks.readFailed, isTrue);
    marks.visit();
    await pumpEventQueue();
    expect(reads, 1);
    marks.visit();
    await pumpEventQueue();
    expect(marks.value, [1]);
    expect(reads, 2);
    marks.visit();
    await pumpEventQueue();
    expect(reads, 2);
  });

  test('原頁重試與匯出同時讀只查一次，確認空白才能顯示沒有資料', () async {
    final results = StreamController<List<int>>(sync: true);
    final retry = Completer<List<int>>();
    var reads = 0;
    final marks = _Marks(
      const Stream.empty(),
      () => ++reads == 1 ? results.stream : Stream.fromFuture(retry.future),
    );
    addTearDown(marks.dispose);
    results.addError(StateError('讀不到'));
    expect(marks.readFailed, isTrue);
    final first = marks.retryRead();
    final export = marks.pendingUpdate();
    expect(export, isNotNull);
    retry.complete([]);
    await first;
    await export;
    expect(reads, 2);
    expect(marks.value, isEmpty);
    expect(marks.readFailed, isFalse);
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
