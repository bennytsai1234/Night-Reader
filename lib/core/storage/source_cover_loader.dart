import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/web_book/cover_fetcher.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';

/// 網路封面的位元組，照書的書源抓（Legado 的封面帶著 `sourceOrigin`，
/// `OkHttpStreamFetcher` 照書源組請求）：書源有標頭、要登入、要解密或網址
/// 帶選項時照書源組請求（[CoverFetcher]；要跑書源程式的才交給書源
/// isolate），其他的照一般圖片抓。都存進同一個磁碟快取
/// （`CachedNetworkImageProvider` 用的那個），照書源抓的鍵連書源網址一起記。
abstract final class SourceCoverLoader {
  /// 書源網址 [origin] 的書源（找不到是 null），記一分鐘：搜尋結果上百張
  /// 封面，不必每張都讀一次資料庫；書源改了一分鐘內就照新的抓。
  static final Map<String, (DateTime, Future<BookSource?>)> _sources = {};
  static const _sourceMemo = Duration(minutes: 1);

  /// 測試用：忘掉書源的一分鐘查詢快取。
  @visibleForTesting
  static void clearSourcesForTest() => _sources.clear();

  static Future<BookSource?> _sourceOf(String origin) {
    final now = DateTime.now();
    final memo = _sources[origin];
    if (memo != null && now.difference(memo.$1) < _sourceMemo) return memo.$2;
    final lookup = getIt<BookSourceDao>().getByUrl(origin);
    _sources[origin] = (now, lookup);
    // 讀不到時不記：下一張封面再讀一次。
    lookup.catchError((Object _) {
      _sources.remove(origin);
      return null;
    });
    return lookup;
  }

  /// 照 [origin] 的書源抓的封面在快取裡的鍵：連書源網址一起記，兩個書源
  /// 共用同一個封面網址、其中一個要解密或帶標頭時各拿各的；和一般圖片
  /// （鍵就是網址）分開，照一般圖片抓下、沒解密或沒帶標頭的那份不會被當成
  /// 照書源抓的。
  static String sourceKey(String origin, String url) =>
      'source\u0000$origin\u0000$url';

  /// [url] 這張封面的位元組；[origin] 是書的書源網址，[book] 交給書源的解密
  /// 程式（`coverDecodeJs` 的 `book`；Legado 畫面上的封面不傳，存封面時才
  /// 有）。
  static Future<Uint8List> load(
    String url,
    String? origin, {
    Book? book,
  }) async => (await file(url, origin, book: book)).readAsBytes();

  /// 同 [load]，交回快取裡的檔案（系統播放資訊要檔案）。
  static Future<File> file(String url, String? origin, {Book? book}) =>
      SourceCoverRequest(url, origin, book: book).file;
}

/// 同一張圖要等哪份快取、實際讀哪個檔案，只判斷一次書源。
final class SourceCoverRequest {
  SourceCoverRequest(this.url, this.origin, {this.book});

  final String url;
  final String? origin;
  final Book? book;
  final _cache = CachedNetworkImageProvider.defaultCacheManager;
  late final _source = _resolve();
  late final _key = SourceCoverLoader.sourceKey(origin!, url);
  late final _cached = _cache.getFileFromCache(_key);

  /// null 代表用一般圖片快取。
  Future<BookSource?> _resolve() async {
    final from = origin;
    if (from == null || from.isEmpty) return null;
    final source = await SourceCoverLoader._sourceOf(from);
    // 一般圖片的連線連不到區域網路（ADR 0089）：區域網路書源的封面照書源抓。
    if (source == null ||
        (!CoverFetcher.needsSource(source, url) &&
            !SourceNetPolicy.forSourceUrl(source.bookSourceUrl)
                .allowLocalNetwork)) {
      return null;
    }
    return source;
  }

  Future<bool> isOnDevice() async {
    if (await _source != null) return await _cached != null;
    // getSingleFile 遇到過期的一般檔會先上網重抓，換場不等它。
    final cached = await _cache.getFileFromCache(url);
    return cached != null && cached.validTill.isAfter(DateTime.now());
  }

  late final Future<File> file = _read();

  Future<File> _read() async {
    final source = await _source;
    if (source == null) return _cache.getSingleFile(url);
    final cached = await _cached;
    if (cached != null) return cached.file;
    final bytes = CoverFetcher.needsScript(source, url)
        ? await BookSourceService().fetchCover(source, url, book: book)
        : await CoverFetcher.fetch(source, book, url);
    // 網站也可能以成功狀態送回登入頁。只讀取圖片格式，不展開原圖或動圖。
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      (await ui.ImageDescriptor.encoded(buffer)).dispose();
    } finally {
      buffer.dispose();
    }
    return _cache.putFile(_key, bytes, key: _key);
  }

  /// 舊快取或只有圖片開頭的檔案要到解碼才知道已損壞。只移除該次讀取的
  /// 那份，不能刪掉其他書源、剛補好的圖片，或只是超出顯示上限的原圖。
  Future<void> discardBroken(Uint8List bytes, Object failure) async {
    if (failure is ResourceLimitException) return;
    try {
      final key = await _source == null ? url : _key;
      final current = await _cache.getFileFromCache(key);
      if (current == null || current.file.path != (await file).path) return;
      if (listEquals(await current.file.readAsBytes(), bytes)) {
        await _cache.removeFile(key);
      }
    } catch (error) {
      AppLog.w('無法清除損壞的封面快取（${error.runtimeType}）');
    }
  }
}
