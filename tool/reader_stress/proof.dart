// tool/flutter_test.sh --no-pub tool/reader_stress/proof.dart --dart-define=READER_FIXED_LAYOUT_COST=2
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

import 'fuzz.dart' show shortest;
import 'invariants.dart';
import 'latency.dart' show validLatencyWindow;

void main() {
  test('延後回收診斷必須確實拖動、停穩且只開關一次', () {
    bool probe(Map<int, bool> changes, {int? idle = 80, double moved = 99}) =>
        validLatencyWindow(
          requested: 100,
          moved: moved,
          firstMove: 3,
          settled: idle,
          transitions: changes,
        );
    const normal = {1: true, 85: false};
    expect(probe(normal), isTrue);
    expect(probe(normal, moved: 0), isFalse);
    expect(probe(normal, idle: null), isFalse);
    expect(probe({1: true, 72: false}), isFalse);
    expect(probe({4: true, 85: false}), isFalse);
    expect(probe({80: true, 85: false}), isFalse);
    expect(probe({81: true, 85: false}), isFalse);
    expect(probe({1: true, 2: false, 3: true, 85: false}), isFalse);
    expect(probe({}), isFalse);
  });
  testWidgets('只有固定成本隔離引擎計時', (tester) async {
    var calls = 0;
    void measure(List<ui.FrameTiming> timings) {
      calls++;
    }

    tester.binding.addTimingsCallback(measure);
    try {
      tester.platformDispatcher.onReportTimings?.call([
        ui.FrameTiming(
          vsyncStart: 0,
          buildStart: 0,
          buildFinish: 20000,
          rasterStart: 20000,
          rasterFinish: 40000,
          rasterFinishWallTime: 40000,
        ),
      ]);
      expect(
        calls,
        const int.fromEnvironment('READER_FIXED_LAYOUT_COST') > 0 ? 0 : 1,
      );
    } finally {
      tester.binding.removeTimingsCallback(measure);
    }
  });

  test('取樣缺段、重疊、空頁、重複或漏掉最後一列都要報錯', () {
    String? inspect(List<List<num>> blocks) =>
        ReadingSample.coverage(blocks, 100);
    expect(inspect([]), '空頁');
    expect(
      inspect([
        [0, 0, 0, double.nan],
      ]),
      '段落資料無效',
    );
    for (final key in [
      [0, 3],
      [0, 0],
      [2, 0],
      [1, 1],
    ]) {
      expect(
        inspect([
          [0, 1, 0, 50],
          [...key, 50, 100],
        ]),
        '段落順序錯誤',
      );
    }
    expect(
      inspect([
        [1, 0, 50, 100],
        [0, 1, 0, 50],
      ]),
      isNull,
    );
    expect(
      inspect([
        [0, 0, 0, 50],
        [0, 1, 51, 100],
      ]),
      '段落缺口',
    );
    expect(
      inspect([
        [0, 0, 0, 50],
        [0, 1, 49, 100],
      ]),
      '段落重疊',
    );
    expect(
      inspect([
        [0, 0, 0, 50],
        [0, 0, 50, 100],
      ]),
      '段落重複',
    );
    expect(
      inspect([
        [0, 0, 0, 99],
      ]),
      '底部缺段',
    );
    expect(
      inspect([
        [0, 0, .4, 99.8],
      ]),
      isNull,
    );
  });

  test('切換倍率按各段原始高度取整，仍能抓到一個實體像素的偏移', () {
    const at = ReaderLocation(chapterIndex: 0, charOffset: 3);
    final original = ReadingSample(0, at, {
      for (var i = 0; i < 6; i++) (0, i): (i - 1) * 10.5,
    });
    final grid = original.regrid(
      {for (final k in original.tops.keys) k: 10.1},
      5,
      3,
    );
    final expected = {for (var i = 0; i < 6; i++) (0, i): (i - 1) * 31 / 3};
    String? check() => original.movement(
      ReadingSample(0, at, expected),
      restored: true,
      regridded: grid,
    );
    expect(check(), isNull);
    expected[(0, 5)] = expected[(0, 5)]! + 1 / 3;
    expect(check(), '已顯示段落跳動');
  });

  test('跟手、進度、換行與還原分開判讀', () {
    ReadingSample page(
      double y,
      int char, {
      double shift = 0,
      double offset = 0,
      bool reflow = false,
      int line = 3,
    }) => ReadingSample(
      y,
      ReaderLocation(chapterIndex: 3, charOffset: char, visualOffsetPx: offset),
      {(3, 1): -y + shift, (3, 2): 200 - y + shift},
      line: (3, 1, line),
      reflowed: reflow,
    );
    final original = page(0, 10);
    expect(original.movement(page(0, 10, line: 4), restored: true), '定位線跳行');
    expect(original.movement(page(30, 11), expected: 30), isNull);
    expect(original.movement(page(29, 11), expected: 30), '未跟手');
    expect(original.movement(page(30, 9)), '進度反向');
    expect(page(0, 10, reflow: true).movement(page(1, 8, offset: 1)), isNull);
    expect(
      page(0, 10, reflow: true).movement(page(1, 8, offset: 1, line: 2)),
      '進度反向',
    );
    expect(
      original.movement(page(0, 10, shift: 27), restored: true),
      '已顯示段落跳動',
    );
    expect(
      original.movement(page(0, 10, offset: 8.064), restored: true),
      '重開位置偏移',
    );
    expect(original.movement(page(0, 11), restored: true), '重開位置偏移');
    expect(original.movement(page(30, 10, shift: 30), restored: true), isNull);
  });

  test('縮短保留必要的先後關係，找到比逐步刪除更短的重現', () async {
    final path = await shortest(
      ['font', 'drag', 'page', 'auto', 'scale'],
      'scale',
      (steps) async =>
          steps.last == 'scale' &&
          (steps.contains('font') ||
              steps.contains('page') && steps.contains('auto')),
    );
    expect(path, ['font', 'scale']);
  });
}
