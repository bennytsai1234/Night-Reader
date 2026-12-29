import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/comic_reader/comic_strip_model.dart';

import 'comic_test_pages.dart';

Future<void> _idle() => Future<void>.delayed(const Duration(milliseconds: 10));

/// 從 [chapterIndex] 開始的條漫，第一話載入完才回來。
Future<ComicStripModel> _strip(
  FakeComicSource source, {
  int chapterCount = 3,
  int chapterIndex = 0,
  int pageIndex = 0,
  bool Function(int index)? isReadable,
}) async {
  final model = ComicStripModel(
    source: source,
    chapterCount: chapterCount,
    chapterIndex: chapterIndex,
    pageIndex: pageIndex,
    isReadable: isReadable,
  )..start();
  addTearDown(model.dispose);
  await _idle();
  return model;
}

void main() {
  test('a neighbouring chapter that failed is not loaded again on its own; '
      'retry loads it', () async {
    final source = FakeComicSource()..failingChapters.add(1);
    final model = await _strip(source);
    // 畫面上的圖讀完後先拿前後兩話（條漫叫的）：第 1 話這時就失敗了。
    model.prefetchAround(0);
    await _idle();
    expect(model.stateOf(1), isA<ComicChapterFailed>());
    expect(source.requestedChapters.where((c) => c == 1), hasLength(1));

    // 先拿時失敗的，預載範圍伸到那裡時再試一次。
    model.loadNext();
    await _idle();
    expect(model.stateOf(1), isA<ComicChapterFailed>());
    expect(source.requestedChapters.where((c) => c == 1), hasLength(2));
    // 捲動每一幀都會問：再失敗的不再自己去抓。
    for (var i = 0; i < 5; i++) {
      model.loadNext();
    }
    await _idle();
    expect(source.requestedChapters.where((c) => c == 1), hasLength(2));

    source.failingChapters.clear();
    model.retry(1);
    await _idle();
    expect(model.stateOf(1), isA<ComicChapterReady>());
  });

  test('retryFailed loads every chapter that failed and leaves the loaded '
      'ones alone', () async {
    final source = FakeComicSource()..failingChapters.addAll([0, 1]);
    final model = await _strip(source);
    expect(model.stateOf(0), isA<ComicChapterFailed>());

    source.failingChapters.clear();
    model.retryFailed();
    await _idle();
    expect(model.stateOf(0), isA<ComicChapterReady>());
    // 錨點那一話放上去後，先拿前後各兩話的圖片清單。
    model.prefetchAround(0);
    await _idle();
    expect(source.requestedChapters, [0, 0, 1, 2]);

    // 沒有失敗的話時不再抓。
    model.retryFailed();
    await _idle();
    expect(source.requestedChapters, [0, 0, 1, 2]);
  });

  test('跳到遠處時，還在抓的那幾話圖片清單取消；跳回來照樣抓得到', () async {
    final source = FakeComicSource();
    final model = await _strip(source, chapterCount: 30, chapterIndex: 10);
    for (final c in [8, 9, 11, 12]) {
      source.chapterGates[c] = Completer<void>();
    }
    model.prefetchAround(10);
    await _idle();
    expect(source.cancelledChapters, isEmpty);

    // 往下跳一話：前後兩話內的照樣等，只有離太遠的不抓了。
    model.jumpTo(12);
    expect(source.cancelledChapters, [8, 9]);
    model.jumpTo(20);
    expect(source.cancelledChapters, [8, 9, 11, 12]);
    expect(model.stateOf(11), isNull);

    // 取消後晚到的不算；跳回來重新抓。
    source.chapterGates.values.toList().forEach((gate) => gate.complete());
    source.chapterGates.clear();
    await _idle();
    expect(model.stateOf(11), isNull);
    model.jumpTo(11);
    await _idle();
    expect(model.stateOf(11), isA<ComicChapterReady>());
    expect(model.pageCountOf(11), 4);
  });

  test('關掉閱讀器時，還在抓的圖片清單取消', () async {
    final source = FakeComicSource()..chapterGates[0] = Completer<void>();
    final model = ComicStripModel(
      source: source,
      chapterCount: 3,
      chapterIndex: 0,
    )..start();
    await _idle();
    model.dispose();
    expect(source.cancelledChapters, [0]);
  });

  test('a chapter with no pages (for example a broken file) is a failure '
      'with a retry, not an empty chapter', () async {
    final model = await _strip(
      FakeComicSource(pagesPerChapter: 0),
      chapterCount: 1,
    );

    expect(model.stateOf(0), isA<ComicChapterFailed>());
  });

  test('volume titles in the contents are skipped: opening on one starts at '
      'the next chapter, and the strip goes straight past them', () async {
    // 0 第一卷、1 第1話、2 第二卷、3 第2話
    const volumes = {0, 2};
    final source = FakeComicSource(pagesPerChapter: 1);
    final model = await _strip(
      source,
      chapterCount: 4,
      isReadable: (i) => !volumes.contains(i),
    );

    expect(model.anchorChapter, 1);
    model.loadNext();
    await _idle();
    expect(source.requestedChapters, [1, 3]);
    final transitions = model.after.whereType<ComicTransitionItem>().toList();
    expect(transitions.first.from, 1);
    expect(transitions.first.to, 3);
    expect(transitions.last.to, isNull);
  });

  test('原本讀到的那一話不能讀（付費、分卷）時換到別話，從那一話的第一張開始，'
      '不沿用原本的第幾張', () async {
    // 0 第1話、1 付費、2 第3話（20 張）
    final source = FakeComicSource(pagesPerChapter: 20);
    final model = await _strip(
      source,
      chapterIndex: 1,
      pageIndex: 10,
      isReadable: (i) => i != 1,
    );
    expect(model.anchorChapter, 2);
    expect(model.anchorPage, 0);
    expect(model.anchorMoved, isTrue);

    model.jumpTo(1, pageIndex: 7);
    expect((model.anchorChapter, model.anchorPage), (2, 0));
    model.jumpTo(2, pageIndex: 7);
    expect((model.anchorChapter, model.anchorPage), (2, 7));
    expect(model.anchorMoved, isFalse);
  });

  group('a jump to another phone\'s position knows where it landed', () {
    test('the chapter and page it asked for', () async {
      final model = await _strip(FakeComicSource());

      model.jumpTo(2, pageIndex: 3);
      expect(await model.landsAt(2, 3), isTrue);
    });

    test('a chapter that fails to load', () async {
      final source = FakeComicSource()..failingChapters.add(2);
      final model = await _strip(source);

      model.jumpTo(2, pageIndex: 1);
      expect(await model.landsAt(2, 1), isFalse);
    });

    test('a chapter that cannot be read moves the anchor to another', () async {
      final model = await _strip(
        FakeComicSource(),
        isReadable: (index) => index != 1,
      );

      model.jumpTo(1, pageIndex: 2);
      expect(model.anchorChapter, 2);
      expect(await model.landsAt(1, 2), isFalse);
    });

    test('a page past the end of the chapter', () async {
      final model = await _strip(FakeComicSource(pagesPerChapter: 4));

      model.jumpTo(1, pageIndex: 9);
      expect(await model.landsAt(1, 9), isFalse);
    });

    test('another jump while it loads', () async {
      final source = FakeComicSource();
      source.chapterGates[2] = Completer<void>();
      final model = await _strip(source);

      model.jumpTo(2, pageIndex: 1);
      final landing = model.landsAt(2, 1);
      model.jumpTo(0);
      source.chapterGates[2]!.complete();
      expect(await landing, isFalse);
    });
  });
}
