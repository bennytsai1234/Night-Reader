// 先只收字典原文、第一次轉換才解析（書源 isolate 用）。字典是整個 isolate
// 共用的靜態變數，每一項在自己的 isolate 裡跑。

import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';

import '../../support/source_isolate_harness.dart';

/// 記下解析時讀了哪幾份的字典原文。
class _Watched extends ListBase<String> {
  _Watched()
    : _data = [
        for (final path in ChineseUtils.dictionaryAssetPaths)
          File(path).readAsStringSync(),
      ];

  final List<String> _data;
  final List<int> read = [];
  bool failNext = false;

  @override
  int get length => _data.length;

  @override
  set length(int value) => throw UnsupportedError('固定四份');

  @override
  String operator [](int index) {
    if (failNext) {
      failNext = false;
      throw StateError('這次讀不出來');
    }
    read.add(index);
    return _data[index];
  }

  @override
  void operator []=(int index, String value) => throw UnsupportedError('不改內容');
}

void main() {
  test('沒有要轉換的字時不解析，要哪個方向才解析哪個方向', () async {
    final steps = await Isolate.run(() {
      final data = _Watched();
      ChineseUtils.deferDictionaryData(data);
      final steps = <(String, String)>[];
      void step(String result) {
        steps.add((result, data.read.join(',')));
        data.read.clear();
      }

      step('${ChineseUtils.isInitialized}');
      step(ChineseUtils.s2t('') + ChineseUtils.t2s(''));
      step(ChineseUtils.t2s('漢語書畫'));
      step(ChineseUtils.t2s('頭髮很長'));
      step(ChineseUtils.s2t('头发很长'));
      step(ChineseUtils.s2t('汉语书画'));
      step('${ChineseUtils.isInitialized}');
      return steps;
    });
    expect(steps[0], ('true', ''));
    expect(steps[1], ('', ''));
    expect(steps[2], ('汉语书画', '2,3'));
    expect(steps[3], ('头发很长', ''));
    expect(steps[4], ('頭髮很長', '0,1'));
    expect(steps[5], ('漢語書畫', ''));
    expect(steps[6], ('true', ''));
  });

  test('解析失敗時原文還在，下一次轉換再試', () async {
    final result = await Isolate.run(() {
      final data = _Watched()..failNext = true;
      ChineseUtils.deferDictionaryData(data);
      var failed = false;
      try {
        ChineseUtils.s2t('头发');
      } on StateError {
        failed = true;
      }
      return (failed, ChineseUtils.s2t('头发'), ChineseUtils.t2s('頭髮'));
    });
    expect(result, (true, '頭髮', '头发'));
  });

  test('四條書源 isolate 同時第一次轉換都正確', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final isolates = SourceIsolateHarness();
    await isolates.start();
    addTearDown(isolates.stop);
    final results = await Future.wait([
      for (var i = 0; i < SourceIsolate.workerCount; i++) _convert(i.isEven),
    ]);
    expect(
      results.map((result) => result.$1).toSet(),
      hasLength(SourceIsolate.workerCount),
      reason: '每一條各轉一次',
    );
    for (final (_, simplified, traditional) in results) {
      expect((simplified, traditional), ('汉语书画', '漢語書畫'));
    }
  });
}

/// 在書源 isolate 兩個方向各轉一次，連同是哪一條一起傳回。
Future<(String, String, String)> _convert(bool simplifiedFirst) =>
    SourceIsolate.run((_) async {
      String simplify() => ChineseUtils.t2s('漢語書畫');
      final before = simplifiedFirst ? simplify() : null;
      final traditional = ChineseUtils.s2t('汉语书画');
      return (
        Isolate.current.debugName ?? '',
        before ?? simplify(),
        traditional,
      );
    });
