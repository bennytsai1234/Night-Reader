import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/session/progress_write_queue.dart';

void main() {
  testWidgets('continuous movement cannot postpone a checkpoint forever', (
    tester,
  ) async {
    final saved = <int>[];
    final queue = ProgressWriteQueue<int>(
      write: (value) async {
        saved.add(value);
      },
    );
    for (var i = 0; i < 8; i++) {
      queue.schedule(i);
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(saved, [7]);
    queue.schedule(8);
    await tester.pump(const Duration(milliseconds: 400));
    expect(saved, [7, 8]);
  });

  test('flush awaits active and newer writes in order', () async {
    final gate = Completer<void>();
    final started = <int>[];
    final saved = <int>[];
    final queue = ProgressWriteQueue<int>(
      write: (value) async {
        started.add(value);
        if (value == 1) await gate.future;
        saved.add(value);
      },
    );
    final first = queue.saveImmediately(1);
    queue.schedule(2);
    var done = false;
    final flushing = queue.flush().then((_) => done = true);
    await pumpEventQueue();
    expect(started, [1]);
    expect(done, isFalse);
    gate.complete();
    await first;
    await flushing;
    expect(saved, [1, 2]);
  });

  testWidgets('saving immediately ends after its own write and leaves '
      'positions scheduled meanwhile to the debounce timer', (tester) async {
    final gate = Completer<void>();
    final started = <int>[];
    final saved = <int>[];
    final queue = ProgressWriteQueue<int>(
      write: (value) async {
        started.add(value);
        if (value == 1) await gate.future;
        saved.add(value);
      },
    );
    var done = false;
    final saving = queue.saveImmediately(1).then((_) => done = true);
    await tester.pump();
    queue.schedule(2);
    gate.complete();
    await tester.pump();
    await saving;
    expect(done, isTrue);
    expect(started, [1]);
    expect(saved, [1]);
    await tester.pump(const Duration(milliseconds: 399));
    expect(started, [1]);
    await tester.pump(const Duration(milliseconds: 1));
    expect(saved, [1, 2]);
  });

  test('flush also writes positions scheduled while it is writing', () async {
    final gate = Completer<void>();
    final saved = <int>[];
    final queue = ProgressWriteQueue<int>(
      write: (value) async {
        if (value == 1) await gate.future;
        saved.add(value);
      },
    );
    queue.schedule(1);
    final flushing = queue.flush();
    await pumpEventQueue();
    queue.schedule(2);
    gate.complete();
    await flushing;
    expect(saved, [1, 2]);
  });

  test('failed writes remain pending for a later flush', () async {
    var fail = true;
    final saved = <int>[];
    final queue = ProgressWriteQueue<int>(
      write: (value) async {
        if (fail) throw StateError('write failed');
        saved.add(value);
      },
    );
    await expectLater(queue.saveImmediately(1), throwsStateError);
    fail = false;
    await queue.flush();
    expect(saved, [1]);
  });

  // 磁碟滿、讀寫錯誤：舊位置寫失敗，不擋離開時寫最新的位置。
  test('flush writes the newer position after a failed write that was '
      'already in flight', () async {
    final gate = Completer<void>();
    final saved = <int>[];
    final queue = ProgressWriteQueue<int>(
      write: (value) async {
        if (value == 1) {
          await gate.future;
          throw StateError('database or disk is full');
        }
        saved.add(value);
      },
    );
    final first = queue.saveImmediately(1);
    queue.schedule(2);
    final flushing = queue.flush();
    gate.complete();
    await expectLater(first, throwsStateError);
    await flushing;
    expect(saved, [2]);
    expect(queue.hasPending, isFalse);
  });

  test('flush goes on to a position scheduled while its own write was '
      'failing', () async {
    final gate = Completer<void>();
    final saved = <int>[];
    final queue = ProgressWriteQueue<int>(
      write: (value) async {
        if (value == 1) {
          await gate.future;
          throw StateError('database or disk is full');
        }
        saved.add(value);
      },
    );
    queue.schedule(1);
    final flushing = queue.flush();
    await pumpEventQueue();
    queue.schedule(2);
    gate.complete();
    await flushing;
    expect(saved, [2]);
    expect(queue.hasPending, isFalse);
  });

  test('flush reports a failure with nothing newer to write, without '
      'retrying it endlessly', () async {
    var attempts = 0;
    final queue = ProgressWriteQueue<int>(
      write: (value) async {
        attempts++;
        throw StateError('database or disk is full');
      },
    );
    queue.schedule(1);
    await expectLater(queue.flush(), throwsStateError);
    expect(attempts, 1);
    expect(queue.hasPending, isTrue);
  });

  testWidgets('slow writes during nonstop movement neither overlap nor pile '
      'up, and leaving writes the latest position', (tester) async {
    var inFlight = 0;
    var maxInFlight = 0;
    final saved = <int>[];
    final queue = ProgressWriteQueue<int>(
      write: (value) async {
        inFlight++;
        if (inFlight > maxInFlight) maxInFlight = inFlight;
        await Future<void>.delayed(const Duration(milliseconds: 500));
        saved.add(value);
        inFlight--;
      },
    );
    // 每幀（16ms）一個新位置，連續十秒；每筆寫入要半秒。
    var value = 0;
    for (var frame = 0; frame < 625; frame++) {
      queue.schedule(value++);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(maxInFlight, 1);
    // 兩秒一次的定期寫入加上半秒的寫入時間：十秒內不超過五、六筆。
    expect(saved.length, inInclusiveRange(4, 6));
    expect(saved, orderedEquals([...saved]..sort()));
    final leaving = queue.flush();
    await tester.pump(const Duration(seconds: 2));
    await leaving;
    expect(saved.last, value - 1);
    expect(maxInFlight, 1);
  });
}
