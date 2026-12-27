import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/content_quality/book_title_validator.dart';

void main() {
  const validator = BookTitleValidator();

  group('BookTitleValidator', () {
    test('accepts normal titles unchanged', () {
      final result = validator.validate('斗破蒼穹');
      expect(result.isValid, isTrue);
      expect(result.repaired, '斗破蒼穹');
      expect(result.issues, isEmpty);
    });

    test('repairs search query placeholder prefix', () {
      final result = validator.validate('全文检索 关键字：原来我是仙道天骄');
      expect(result.isValid, isTrue);
      expect(result.repaired, '原来我是仙道天骄');
      expect(result.issues, contains(BookTitleIssue.searchQuery));
    });

    test('rejects bare search placeholder', () {
      final result = validator.validate('全文检索 关键字');
      expect(result.isValid, isFalse);
      expect(result.blockingIssues, isNotEmpty);
    });

    test('decodes HTML entities and strips tags', () {
      final result = validator.validate('&lt;b&gt;我的魔法沒有上限！&lt;/b&gt;');
      expect(result.isValid, isTrue);
      expect(result.repaired, '我的魔法沒有上限！');
      expect(result.issues, contains(BookTitleIssue.htmlEntity));
      expect(result.issues, contains(BookTitleIssue.rawHtml));
    });

    test('rejects titles made only of HTML or empty', () {
      expect(validator.validate('<div></div>').isValid, isFalse);
      expect(validator.validate('   ').isValid, isFalse);
    });

    test('rejects URL titles', () {
      final result = validator.validate('https://example.com/book/123');
      expect(result.isValid, isFalse);
      expect(result.issues, contains(BookTitleIssue.url));
    });

    test('strips latest chapter suffix', () {
      final result = validator.validate('從魔法少女開始獨斷萬古 最新章节列表');
      expect(result.isValid, isTrue);
      expect(result.repaired, '從魔法少女開始獨斷萬古');
      expect(result.issues, contains(BookTitleIssue.latestChapterMarker));
    });

    test('collapses duplicate punctuation and trims trailing punctuation', () {
      final result = validator.validate('斗破蒼穹！！！！！！！');
      expect(result.isValid, isTrue);
      expect(result.repaired, '斗破蒼穹');
      expect(result.issues, contains(BookTitleIssue.duplicatePunctuation));
    });

    test('rejects absurd titles', () {
      expect(validator.validate('啊' * 70).isValid, isFalse);
      expect(validator.validate('！！！！！！！！').isValid, isFalse);
    });

    test('cleans control characters', () {
      final result = validator.validate('\u0000斗破\n蒼穹');
      expect(result.isValid, isTrue);
      expect(result.repaired, '斗破 蒼穹');
      expect(result.issues, contains(BookTitleIssue.controlChars));
    });
  });
}
