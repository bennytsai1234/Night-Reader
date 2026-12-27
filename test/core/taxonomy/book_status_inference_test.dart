import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_classification.dart';
import 'package:night_reader/core/taxonomy/book_status_inference.dart';
import 'package:night_reader/core/taxonomy/book_taxonomy.dart';

Book _book({
  String? latestChapterTitle,
  String? kind,
  String? customTag,
  String? shelfStatus,
  String? name,
  String? intro,
  String? variable,
  bool locked = false,
}) => Book(
  bookUrl: 'https://status.test/1',
  origin: 'https://status.test',
  name: name ?? '書名',
  intro: intro,
  latestChapterTitle: latestChapterTitle,
  kind: kind,
  customTag: customTag,
  variable: variable,
  shelfStatus: shelfStatus,
  shelfStatusLocked: locked,
);

void main() {
  test('latest chapter endings imply completed', () {
    for (final title in [
      '第101章 大结局',
      '第99章 最终章',
      '第88章 終章',
      '第20章 后记',
      '完本感言',
    ]) {
      expect(
        BookStatusInference.statusOf(_book(latestChapterTitle: title)),
        ShelfStatus.completed,
        reason: title,
      );
    }
  });

  test('kind, customTag and tags infer ongoing or completed', () {
    expect(
      BookStatusInference.statusOf(_book(kind: '玄幻,连载中')),
      ShelfStatus.ongoing,
    );
    expect(
      BookStatusInference.statusOf(_book(kind: '都市', customTag: '更新中')),
      ShelfStatus.ongoing,
    );
    expect(
      BookStatusInference.statusOf(_book(kind: '玄幻'), tags: const ['完结']),
      ShelfStatus.completed,
    );
    expect(
      BookStatusInference.statusOf(_book(kind: '玄幻'), tags: const ['完本']),
      ShelfStatus.completed,
    );
  });

  test('negated ongoing text is not mistaken for completed', () {
    expect(
      BookStatusInference.statusOf(_book(kind: '玄幻,未完结')),
      ShelfStatus.ongoing,
    );
    expect(
      BookStatusInference.statusOf(_book(kind: '玄幻'), tags: const ['未完本']),
      ShelfStatus.ongoing,
    );
  });

  test('source detail fields win over last chapter title keywords', () {
    expect(
      BookStatusInference.statusOf(
        _book(latestChapterTitle: '第200章 大结局', kind: '玄幻,连载中'),
      ),
      ShelfStatus.ongoing,
    );
  });

  test('source variable status is a detail field', () {
    expect(
      BookStatusInference.statusOf(
        _book(latestChapterTitle: '第200章 未完本', variable: '{"status":"已完结"}'),
      ),
      ShelfStatus.completed,
    );
    expect(
      BookStatusInference.statusOf(
        _book(latestChapterTitle: '第200章 大结局', variable: '{"連載狀態":"連載中"}'),
      ),
      ShelfStatus.ongoing,
    );
  });

  test('name and intro are the last status fallback', () {
    expect(
      BookStatusInference.statusOf(_book(name: '都市神醫（連載中）')),
      ShelfStatus.ongoing,
    );
    expect(
      BookStatusInference.statusOf(_book(intro: '本書已完結，番外連載中。')),
      ShelfStatus.completed,
    );
    expect(
      BookStatusInference.statusOf(_book(name: '完結之後', intro: '一個關於完結之後的故事')),
      ShelfStatus.unknown,
    );
  });

  test('source detail fields beat name and intro keywords', () {
    expect(
      BookStatusInference.statusOf(
        _book(name: '大結局', intro: '已完結', kind: '都市,連載中'),
      ),
      ShelfStatus.ongoing,
    );
  });

  test('no clues stays unknown instead of guessing from the title', () {
    expect(
      BookStatusInference.statusOf(_book(kind: '玄幻', customTag: '古典仙侠')),
      ShelfStatus.unknown,
    );
  });

  test('explicit stored status and manual lock are respected', () {
    expect(
      BookStatusInference.statusOf(
        _book(latestChapterTitle: '第10章 大结局', shelfStatus: 'ongoing'),
      ),
      ShelfStatus.ongoing,
    );
    expect(
      BookStatusInference.statusOf(
        _book(
          latestChapterTitle: '第10章 大结局',
          shelfStatus: 'ongoing',
          locked: true,
        ),
      ),
      ShelfStatus.ongoing,
    );
    expect(
      BookStatusInference.statusOf(
        _book(
          latestChapterTitle: '第10章 大结局',
          shelfStatus: 'unknown',
          locked: true,
        ),
      ),
      ShelfStatus.unknown,
    );
  });

  test('taxonomy status_keywords are used when provided', () {
    final taxonomy = BookTaxonomy.fromJson({
      'version': 1,
      'categories': [
        {'id': 'xuanhuan', 'name': '玄幻', 'mediaType': 'novel', 'sort': 1},
      ],
      'tags': ['完結'],
      'status_keywords': {
        'completed': ['完結'],
        'serializing': ['連載中'],
      },
    });
    expect(
      BookStatusInference.statusOf(
        _book(),
        tags: const ['完結'],
        taxonomy: taxonomy,
      ),
      ShelfStatus.completed,
    );
    expect(
      BookStatusInference.statusOf(_book(kind: '連載中'), taxonomy: taxonomy),
      ShelfStatus.ongoing,
    );
  });
}
