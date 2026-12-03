import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:night_reader/core/engine/analyze_rule.dart';
import 'package:night_reader/core/engine/analyze_url.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/source/source_site.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/network/response_limits.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/utils/illustration_markers.dart';

/// 網路書一章正文裡的插圖抓進這本書的插圖資料夾（ADR 0050），在書源
/// isolate 裡跑：網址照書源的標頭、Cookie 與限流抓（同 Legado
/// `BookHelp.saveImage`），書源有 `imageDecode` 時抓到的位元組先交給它解。
abstract final class IllustrationFetcher {
  /// [content] 裡還沒存的插圖抓進 [dir]，回傳還沒抓到、也還不能確定抓不到
  /// 的張數（連不上、逾時這類，下次再試）。網站回了錯誤碼、回的不是圖或
  /// 解不出圖的記成確定抓不到（[BookIllustrationStorage.missingPathFor]），
  /// [retryMissing] 為 false 時不再抓它們。抓不到的圖閱讀器不畫（ADR
  /// 0050），不讓整章失敗。取消時丟出取消，不留確定抓不到的記號。
  ///
  /// 同一張圖可能有好幾處同時在抓（閱讀器與下載在不同的書源 isolate）：
  /// 每次寫進自己的暫存檔再換名，誰先寫好都是完整的圖。
  ///
  /// [externalContent]：正文是別台分享的書架檔帶回來的，插圖網址可能是別人
  /// 寫的。網址的主機和書源網址的主機不同時照樣抓，但不帶書源的 Cookie 與
  /// 登入標頭（[AnalyzeUrl] 的 `sourceCookie`、`loginHeaders`），同一個網站
  /// 照舊帶（ADR 0086）。
  static Future<int> fetch(
    BookSource source,
    Book book,
    String content,
    String dir, {
    bool retryMissing = true,
    bool externalContent = false,
    CancelToken? cancelToken,
  }) async {
    final sources = IllustrationMarkers.sourcesOf(content).toSet();
    if (sources.isEmpty) return 0;
    await Directory(dir).create(recursive: true);
    final sourceHost = siteHost(source.bookSourceUrl);
    void throwIfCancelled() {
      if (cancelToken?.cancelError case final cancelled?) throw cancelled;
    }

    var pending = 0;
    for (final src in sources) {
      throwIfCancelled();
      final target = File(BookIllustrationStorage.pathFor(dir, src));
      if (await target.exists()) continue;
      final missing = File(BookIllustrationStorage.missingPathFor(dir, src));
      if (!retryMissing && await missing.exists()) continue;
      Future<void> markMissing() async {
        throwIfCancelled();
        await missing.create();
      }

      final withLoginData =
          !externalContent ||
          (sourceHost != null && siteHost(src) == sourceHost);
      final Uint8List fetched;
      try {
        fetched = await AnalyzeUrl(
          src,
          source: source,
          ruleData: book,
          loginHeaders: withLoginData,
          sourceCookie: withLoginData,
        ).getByteArray(cancelToken: cancelToken);
      } on DioException catch (error) {
        if (error.type == DioExceptionType.cancel) rethrow;
        if (responseLimitOf(error) case final limit?) {
          // 圖太大：再抓一次也一樣，記成確定抓不到，不排進下次重試。
          AppLog.w('插圖太大，不抓：$src（${limit.message}）');
          await markMissing();
          continue;
        }
        if (error.type == DioExceptionType.badResponse) {
          await markMissing();
        } else {
          pending += 1;
        }
        continue;
      } on Exception catch (error) {
        throwIfCancelled();
        if (responseLimitOf(error) case final limit?) {
          AppLog.w('插圖太大，不抓：$src（${limit.message}）');
          await markMissing();
          continue;
        }
        AppLog.w('插圖抓不到：$src（$error）');
        pending += 1;
        continue;
      }
      throwIfCancelled();
      Uint8List? bytes;
      try {
        bytes = decode(source, book, src, fetched);
      } on Exception catch (error) {
        AppLog.w('插圖解不出來：$src（$error）');
      }
      // 網站回錯誤頁、解不出圖時不存。
      if (bytes == null || ImageSize.ofBytes(bytes) == null) {
        await markMissing();
        continue;
      }
      final temp = File('${target.path}.${_nextTempId()}.part');
      try {
        await temp.writeAsBytes(bytes, flush: true);
        await temp.rename(target.path);
        if (await missing.exists()) await missing.delete();
      } on FileSystemException catch (error) {
        // 另一處同時寫好了同一張圖：照樣算抓到。
        if (!await target.exists()) {
          AppLog.w('插圖存不進去：$src（$error）');
          pending += 1;
        }
      } finally {
        if (await temp.exists()) await temp.delete();
      }
    }
    return pending;
  }

  static int _tempCounter = 0;

  /// 這個 isolate 裡每次寫入都不同的暫存檔名（isolate 之間用雜湊分開）。
  static String _nextTempId() =>
      '${Isolate.current.hashCode}-${DateTime.now().microsecondsSinceEpoch}'
      '-${_tempCounter++}';

  /// 書源的 `imageDecode`（Legado `ImageUtils.decode`，漫畫的圖也用）：`result` 是抓到的
  /// 位元組、`src` 是圖的網址，傳回解好的位元組。沒有這條規則時原樣傳回。
  static Uint8List? decode(
    BookSource source,
    Book book,
    String src,
    Uint8List bytes,
  ) => decodeWith(source.ruleContent?.imageDecode, source, book, src, bytes);

  /// 用書源的解密程式 [js] 解圖（插圖的 `imageDecode`、封面的
  /// `coverDecodeJs`，同 Legado `ImageUtils.decode`）；沒有程式時原樣傳回，
  /// 解不出圖時是 null。
  static Uint8List? decodeWith(
    String? js,
    BookSource source,
    Book? book,
    String src,
    Uint8List bytes,
  ) {
    if (js == null || js.trim().isEmpty) return bytes;
    final rule = AnalyzeRule(source: source, ruleData: book).setContent(src);
    try {
      return switch (rule.evalJS(js, bytes)) {
        final Uint8List decoded => decoded,
        final List<Object?> decoded when decoded.every((v) => v is num) =>
          Uint8List.fromList([
            for (final value in decoded.cast<num>()) value.toInt() & 0xFF,
          ]),
        _ => null,
      };
    } finally {
      rule.dispose();
    }
  }
}
