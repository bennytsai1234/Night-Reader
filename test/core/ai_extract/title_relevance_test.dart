import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_extract/title_relevance.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';

void main() {
  setUpAll(() {
    ChineseUtils.initializeFromDictionaryData([
      '',
      '',
      '',
      '詭\t诡\n祕\t秘\n鬥\t斗\n蒼\t苍\n書\t书\n',
    ]);
  });

  group('titleRelevanceOf exact', () {
    test(
      'traditional, simplified, punctuation, spaces and book marks match',
      () {
        expect(titleRelevanceOf('诡秘之主', '诡秘之主'), TitleRelevance.exact);
        expect(titleRelevanceOf('《 詭祕之主 》', '诡秘之主'), TitleRelevance.exact);
        expect(
          titleRelevanceOf('诡秘之主：宿命之环', '诡秘之主 宿命之环'),
          TitleRelevance.exact,
        );
      },
    );

    test(
      'leading sequence numbers, edition suffixes and volume labels normalize',
      () {
        expect(titleRelevanceOf('1. 《诡秘之主》', '诡秘之主'), TitleRelevance.exact);
        expect(titleRelevanceOf('（1）诡秘之主', '诡秘之主'), TitleRelevance.exact);
        expect(titleRelevanceOf('诡秘之主（精校版）', '诡秘之主'), TitleRelevance.exact);
        expect(titleRelevanceOf('斗破苍穹（第1部）', '斗破苍穹 第一卷'), TitleRelevance.exact);
        expect(titleRelevanceOf('诡秘之主', '诡秘之主 第一卷'), TitleRelevance.exact);
        expect(
          titleRelevanceOf('诡秘之主（第一卷）', '《诡秘之主》第1卷'),
          TitleRelevance.exact,
        );
      },
    );

    test(
      'same title with different explicit volumes is approximate, not exact',
      () {
        expect(
          titleRelevanceOf('斗破苍穹（第1部）', '斗破苍穹（第2部）'),
          TitleRelevance.approximate,
        );
        expect(titleRelevanceOf('三体', '三体2'), TitleRelevance.approximate);
        expect(titleRelevanceOf('三体2', '三体'), TitleRelevance.approximate);
      },
    );
  });

  group('titleRelevanceOf approximate', () {
    test('containment and one-character variants are kept as approximate', () {
      expect(titleRelevanceOf('诡秘之主', '诡秘之主同人'), TitleRelevance.approximate);
      expect(titleRelevanceOf('诡秘之主', '重生之诡秘之主'), TitleRelevance.approximate);
      expect(titleRelevanceOf('诡秘之主', '诡秘之住'), TitleRelevance.approximate);
    });
  });

  group('titleRelevanceOf unrelated', () {
    test('unrelated site results are rejected', () {
      for (final result in ['战神殿', '前妻当婚', '圣皇传']) {
        expect(
          titleRelevanceOf('我不是戏神', result),
          TitleRelevance.unrelated,
          reason: result,
        );
      }
      expect(titleRelevanceOf('诡秘之主', '宿命之环'), TitleRelevance.unrelated);
      expect(titleRelevanceOf('诡秘之主', '斗破苍穹'), TitleRelevance.unrelated);
    });

    test('empty titles are unrelated', () {
      expect(titleRelevanceOf('', '诡秘之主'), TitleRelevance.unrelated);
      expect(titleRelevanceOf('诡秘之主', ''), TitleRelevance.unrelated);
      expect(titleRelevanceOf('《》', '诡秘之主'), TitleRelevance.unrelated);
    });
  });

  test('canonicalTitleKey normalizes punctuation and keeps parts distinct', () {
    expect(canonicalTitleKey('《詭祕之主》'), canonicalTitleKey('诡秘之主'));
    expect(
      canonicalTitleKey('斗破苍穹（第1部）'),
      isNot(canonicalTitleKey('斗破苍穹（第2部）')),
    );
    expect(isExactTitleMatch('诡秘之主', '《诡秘之主》'), isTrue);
    expect(isRelevantTitleMatch('诡秘之主', '诡秘之主同人'), isTrue);
    expect(isRelevantTitleMatch('我不是戏神', '战神殿'), isFalse);
  });
}
