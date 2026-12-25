import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';

void main() {
  /// [content] 這一段切成每塊最多 [maxBlockChars] 個字單位。
  Future<List<String>> split(String content, int maxBlockChars) async {
    final blocks = await const TextPreprocessor(useIsolate: false).process(
      ChapterText(
        id: 0,
        title: '',
        paragraphs: [content],
        displayText: content,
        contentHash: 'unicode-test',
      ),
      maxBlockChars: maxBlockChars,
    );
    return [for (final block in blocks.blocks) block.text];
  }

  test('長段落切塊不拆開組合 emoji 與結合音標', () async {
    const content = '甲👩‍💻乙e\u0301丙';
    final pieces = await split(content, 2);
    expect(pieces.join(), content);
    expect(pieces.where((piece) => piece.contains('👩‍💻')).length, 1);
    expect(pieces.where((piece) => piece.contains('e\u0301')).length, 1);
    expect(pieces.any((piece) => piece.startsWith('\u200D')), isFalse);
    expect(pieces.any((piece) => piece.endsWith('\u200D')), isFalse);
  });

  test('句末標點是可選斷點，仍保留整個字素', () async {
    const content = '「你好。」👨‍👩‍👦再見。';
    final pieces = await split(content, 5);
    expect(pieces.join(), content);
    expect(pieces.where((piece) => piece.contains('👨‍👩‍👦')).length, 1);
  });
}
