// 跳章失敗（目標章沒有正文）後，排版管線不再對同一個視窗反覆請求、重排：
// 一次失敗只准留下和視窗章數同一個量級的 reconcile／requestChapter 次數。
//
// 以前目錄點到沒有正文的章節時，requestWindow 會對同一個章節的每個 block
// 各請求一次，每次 materialize 完成又 reconcile 再請求，主執行緒在一次
// pump 裡跑幾十萬次（2026-11-29 的動畫調查錄到 16 秒）。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/features/reader/layout/reader_layout_spec.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_progress_controller.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/text_view/pipeline/layout_pipeline.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/text/chapter_text_window.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';
import 'package:night_reader/features/reader/viewport/reader_viewport_controller.dart';

import '../../../support/reader_interaction.dart';

const Size _viewport = Size(400, 800);

/// 目標章沒有正文，其他章都正常。章數和視窗半徑（前後各 2 章）讓目標
/// 和開書的位置隔好幾章，跳章開始時的 demand 會先把原本那幾章的文字放掉。
const int _chapterCount = 40;
const int _openChapter = 3;
const int _missingChapter = 30;

String _chapterText(int index) => [
  for (var p = 0; p < 120; p++)
    '第 $index 章第 $p 段，夜深人靜時翻開書頁，字句在燈下慢慢展開，'
        '「你說呢？」他問。風從窗外吹進來，紙頁輕輕翻動。',
].join('\n');

BookChapter _chapter(int index) => BookChapter(
  url: 'chapter_$index',
  title: '第 $index 章',
  bookUrl: 'http://failed-jump.test',
  index: index,
);

void main() {
  testWidgets('a failed jump settles without a reconcile storm', (
    tester,
  ) async {
    tester.view.physicalSize = _viewport;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final book = Book(
      bookUrl: 'http://failed-jump.test',
      name: '量測',
      author: '作者',
      origin: 'local',
      originName: '本地',
    );
    final bookDao = FakeReaderBookDao();
    final repository = ReaderChapterRepository(
      book: book,
      initialChapters: List<BookChapter>.generate(_chapterCount, _chapter),
      contentLoader: (index, chapter) async {
        if (index == _missingChapter) {
          throw const ReaderContentUnavailableException('章節內容為空');
        }
        return _chapterText(index);
      },
      bookDao: bookDao,
      chapterDao: FakeReaderChapterDao(),
      sourceDao: FakeReaderSourceDao(),
    );
    final runtime = ReaderRuntime(
      book: book,
      repository: repository,
      progressController: ReaderProgressController(
        book: book,
        repository: repository,
        bookDao: bookDao,
      ),
      initialLayoutSpec: ReaderLayoutSpec.fromViewport(
        viewportSize: _viewport,
        style: ReaderLayoutStyle(
          fontSize: readerTestStyle.fontSize,
          lineHeight: readerTestStyle.lineHeight,
          letterSpacing: readerTestStyle.letterSpacing,
          paragraphSpacing: readerTestStyle.paragraphSpacing,
          paddingTop: readerTestStyle.paddingTop,
          paddingBottom: readerTestStyle.paddingBottom,
          paddingLeft: readerTestStyle.paddingLeft,
          paddingRight: readerTestStyle.paddingRight,
          textIndent: readerTestStyle.textIndent,
        ),
      ),
      initialLocation: const ReaderLocation(
        chapterIndex: _openChapter,
        charOffset: 0,
      ),
    );
    addTearDown(runtime.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderTextView(
          runtime: runtime,
          backgroundColor: Colors.white,
          textColor: Colors.black,
          style: readerTestStyle,
          viewportController: ReaderViewportController(),
          enableDiskCache: false,
          preprocessor: const TextPreprocessor(useIsolate: false),
        ),
      ),
    );
    unawaited(runtime.openBook());
    for (var f = 0; f < 3000 && !runtime.state.hasStableWorld; f++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(runtime.state.hasStableWorld, isTrue, reason: '開書沒有排好');
    // 開書的紙掀完、前後章排好。
    for (var f = 0; f < 300; f++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    LayoutPipeline.debugReconcileCallCount = 0;
    LayoutPipeline.debugRequestChapterCallCount = 0;
    ChapterTextWindow.debugPrefetchCallCount = 0;

    unawaited(runtime.jumpToChapter(_missingChapter));
    var pumps = 0;
    while (runtime.stateMachine.currentOperation != null && pumps < 2000) {
      await tester.pump(const Duration(milliseconds: 16));
      pumps++;
    }
    expect(
      runtime.stateMachine.currentOperation,
      isNull,
      reason: '跳章失敗後 $pumps 次 pump 還沒結束',
    );
    expect(pumps, lessThan(200), reason: '跳章失敗用了 $pumps 次 pump');
    // 讓失敗後的還原與紙掀開做完。
    for (var f = 0; f < 200; f++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(runtime.state.visibleLocation.chapterIndex, _openChapter);
    // 視窗是 5 章（前後各 2 章）；一次失敗的請求數不該隨 block 數乘開。
    // 正常是 chapters 加個位數的請求、個位數的 reconcile。
    expect(
      LayoutPipeline.debugRequestChapterCallCount,
      lessThan(50),
      reason:
          '一次失敗的跳章請求了 '
          '${LayoutPipeline.debugRequestChapterCallCount} 次章節',
    );
    expect(
      LayoutPipeline.debugReconcileCallCount,
      lessThan(50),
      reason:
          '一次失敗的跳章 reconcile 了 '
          '${LayoutPipeline.debugReconcileCallCount} 次',
    );
    // 視窗中心失敗後留在原本那一章：一次失敗只重新預取附近幾章，不會把
    // 目標和舊章之間整段都載進來。
    expect(
      ChapterTextWindow.debugPrefetchCallCount,
      lessThan(20),
      reason:
          '一次失敗的跳章預取了 '
          '${ChapterTextWindow.debugPrefetchCallCount} 章',
    );
  });
}
