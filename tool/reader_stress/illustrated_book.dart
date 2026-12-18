import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/utils/illustration_markers.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/features/reader/chapter/reader_content.dart';
import 'package:night_reader/features/reader/session/reader_progress_controller.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/text_view/illustration/illustration_images.dart';

import '../../test/support/reader_interaction.dart';
import 'sampling.dart';

const _asset = 'assets/app-icon.png';

// 互動測試的文字載入器只傳字串。在同一套假資料庫之上交付含插圖的章，
// 仍由正式管線排版、留白、取圖和繪製。
class _Illustrated extends ReaderChapterRepository {
  _Illustrated(ReaderChapterRepository seed)
    : super(
        book: seed.book,
        bookDao: seed.bookDao,
        chapterDao: seed.chapterDao,
        sourceDao: seed.sourceDao,
        initialChapters: seed.chapters,
        currentShowIllustrations: () => true,
      );
  final _cache = <int, ReaderContent>{};
  @override
  ReaderContent? cachedContent(int chapterIndex) => _cache[chapterIndex];
  @override
  Future<ReaderContent> loadContent(int chapterIndex) async =>
      _cache.putIfAbsent(chapterIndex, () {
        final chapter = chapterAt(chapterIndex)!;
        return ReaderContent.fromRaw(
          chapterIndex: chapterIndex,
          title: chapter.title,
          rawText: '${IllustrationMarkers.placeholder(0)}\n${chapter.content}',
          illustrationSlots: const [
            (src: _asset, path: _asset, pixelWidth: 1024, pixelHeight: 1024),
          ],
        );
      });
}

ReaderRuntime illustratedBook() {
  final seed = makeReaderRuntime();
  final repo = _Illustrated(seed.repository);
  final book = ReaderRuntime(
    book: seed.book,
    repository: repo,
    progressController: ReaderProgressController(
      book: seed.book,
      repository: repo,
      bookDao: repo.bookDao,
    ),
    initialLayoutSpec: seed.state.layoutSpec,
  );
  seed.dispose();
  return book;
}

Future<void> withDecodedImage(
  WidgetTester tester,
  Future<void> Function() run,
) async {
  // 先把圖用正式解碼器載好。重播只讀快取，檔案版本查詢在同一拍完成。
  final width =
      ((readerTestSize.width -
                  readerTestStyle.paddingLeft -
                  readerTestStyle.paddingRight) *
              stressScale)
          .round();
  final image = await tester.runAsync(
    () => IllustrationImages.instance.load(_asset, width),
  );
  expect(image?.width, width);
  addTearDown(IllustrationImages.instance.clear);
  await IOOverrides.runZoned(
    run,
    stat: (path) async => FileStat.statSync(path),
  );
}
