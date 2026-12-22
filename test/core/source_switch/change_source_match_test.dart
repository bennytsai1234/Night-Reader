import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/source_switch/same_book.dart';

/// 手動換源與單章借源的「校驗作者」照 Legado `ChangeBookSourceViewModel`：
/// 搜到的作者「含」這本書的作者就算；自動換源照 ADR 0069 要完全一樣。
void main() {
  test('校驗作者時，搜到的作者含這本書的作者就列', () {
    bool match(String author) =>
        isChangeSourceMatch('雪夜行舟', author, '雪夜行舟', '青燈說書人', checkAuthor: true);
    expect(match('青燈說書人'), isTrue);
    expect(match('青燈說書人（著）'), isTrue);
    expect(match('青燈說書人／某人'), isTrue);
    expect(match('某人'), isFalse);
    expect(match(''), isFalse);
  });

  test('不校驗作者時只比書名', () {
    expect(
      isChangeSourceMatch('雪夜行舟', '某人', '雪夜行舟', '青燈說書人', checkAuthor: false),
      isTrue,
    );
    expect(
      isChangeSourceMatch(
        '雪夜行舟外傳',
        '青燈說書人',
        '雪夜行舟',
        '青燈說書人',
        checkAuthor: true,
      ),
      isFalse,
    );
  });

  test('自動換源仍要作者完全一樣（ADR 0069）', () {
    expect(
      isSameBook('雪夜行舟', '青燈說書人（著）', '雪夜行舟', '青燈說書人', checkAuthor: true),
      isFalse,
    );
  });
}
