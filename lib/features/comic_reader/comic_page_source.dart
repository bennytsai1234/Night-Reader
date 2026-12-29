import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:night_reader/core/comic/comic_chapter_files.dart';

/// 漫畫閱讀器的圖從哪裡來：第幾話依序有哪些圖、讀出一張圖（ADR 0052）。
/// 網路書（下載好的 CBZ、下載中的資料夾、還沒下載的照書源抓）與本地漫畫
/// 各一種實作，閱讀器只認這個介面。
abstract interface class ComicPageSource {
  /// 第 [chapterIndex] 話依序的每一張圖。抓不到時丟出例外：換章分隔顯示
  /// 原因與「重試」。[cancelToken] 取消時（跳到別處、離開閱讀器）不再向
  /// 書源抓；讀手機上的檔很快，不理會它。
  Future<List<ComicPage>> pagesOf(int chapterIndex, {CancelToken? cancelToken});

  /// 讀出第 [chapterIndex] 話的 [page]。讀不到時丟出例外：那一張顯示載入
  /// 失敗，其他張照常。[refresh] 是使用者按了那一張的「重試」：照書源抓的
  /// 圖不用之前抓下來暫存的那份（可能是壞的），重新抓（同 Mihon 的
  /// `retryPage`）；下載好的與本地的圖照舊讀。[cancelToken] 同 [pagesOf]。
  Future<Uint8List> bytesOf(
    int chapterIndex,
    ComicPage page, {
    bool refresh = false,
    CancelToken? cancelToken,
  });

  /// 載入失敗時「用網頁開啟」打開的網址；本地的圖沒有網址，是 null。
  String? webUrlOf(int chapterIndex, ComicPage page);
}

/// 每一話都是手機上的圖片資料夾或 CBZ 的來源：本地漫畫，以及網路書已經
/// 下載好的章節。
class ComicChapterFilesSource implements ComicPageSource {
  ComicChapterFilesSource(this.pathOf);

  /// 第幾話的資料夾或 CBZ 路徑。
  final Future<String> Function(int chapterIndex) pathOf;

  /// 打開過的那幾話；讀圖用打開時記下的位置。
  final Map<int, Future<ComicChapterContents>> _opened = {};

  Future<ComicChapterContents> _open(int chapterIndex) {
    final opened = _opened[chapterIndex];
    if (opened != null) return opened;
    final opening = pathOf(chapterIndex).then(ComicChapterFiles.open);
    _opened[chapterIndex] = opening;
    // 打不開的不留著：下次（「重試」）重新打開。
    unawaited(
      opening.then<void>(
        (_) {},
        onError: (Object _) {
          if (identical(_opened[chapterIndex], opening)) {
            _opened.remove(chapterIndex);
          }
        },
      ),
    );
    return opening;
  }

  @override
  Future<List<ComicPage>> pagesOf(
    int chapterIndex, {
    CancelToken? cancelToken,
  }) async {
    // 列清單是開書、換話、「重試」時，照目前的檔重新打開。
    _opened.remove(chapterIndex)?.ignore();
    return (await _open(chapterIndex)).pages;
  }

  @override
  Future<Uint8List> bytesOf(
    int chapterIndex,
    ComicPage page, {
    bool refresh = false,
    CancelToken? cancelToken,
  }) async {
    final bytes = await (await _open(chapterIndex)).read(page.name);
    if (bytes == null) throw StateError('這張圖不見了：${page.name}');
    return bytes;
  }

  @override
  String? webUrlOf(int chapterIndex, ComicPage page) => null;
}
