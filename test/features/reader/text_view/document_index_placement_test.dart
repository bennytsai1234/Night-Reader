// 標註、書籤與朗讀高亮把行框記在文件座標上，只在既有段落的座標可能變了才
// 重算：兩側往外接新段落不算，其他都算。
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/measure/document_index.dart';

BlockKey _key(int chapter, int block) =>
    BlockKey(chapterIndex: chapter, blockIndex: block);

const _metrics = BlockMetrics(height: 40.3, lineCount: 1);

void main() {
  late DocumentIndex index;

  setUp(() {
    index = DocumentIndex(centerKey: _key(1, 1))
      ..admit(_key(1, 1), _metrics)
      ..admit(_key(1, 2), _metrics)
      ..admit(_key(1, 0), _metrics);
  });

  test('兩側往外接新段落，既有座標與世代都不變', () {
    final placement = index.placementRevision;
    final revision = index.revisionNumber;
    final tops = [for (var b = 0; b < 3; b++) index.topOf(_key(1, b))];
    index
      ..admit(_key(1, 3), _metrics)
      ..admit(_key(0, 9), _metrics);
    expect(index.revisionNumber, greaterThan(revision));
    expect(index.placementRevision, placement);
    expect([for (var b = 0; b < 3; b++) index.topOf(_key(1, b))], tops);
  });

  final moves = <String, void Function()>{
    '換像素倍率': () => index.pixelRatio = 2,
    '同一段換高度': () =>
        index.admit(_key(1, 1), const BlockMetrics(height: 80, lineCount: 2)),
    '整章失效': () => index.invalidateChapter(1),
    '重定中心': () => index.reset(centerKey: _key(3, 0)),
  };
  for (final MapEntry(key: name, value: move) in moves.entries) {
    test('$name 時換世代', () {
      final placement = index.placementRevision;
      move();
      expect(index.placementRevision, greaterThan(placement));
    });
  }
}
