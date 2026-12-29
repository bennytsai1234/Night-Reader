import 'dart:io';
import 'dart:typed_data';

import 'package:file/file.dart' as fs;
import 'package:file/local.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';

/// 書源的封面，連磁碟快取一起假裝：[images] 裡的讀得到，其他的讀不到。
/// [asked] 照順序記下每一次抓的是哪張、照哪個書源抓。
class CoverSite extends Fake implements BaseCacheManager {
  CoverSite(this._dir);

  final Directory _dir;
  final Map<CoverRef, Uint8List> images = {};
  final List<CoverRef> asked = [];

  /// 每個書源都帶標頭：封面一定照書源抓，看得出是照誰的。
  static BookSource source(String origin) => BookSource(
    bookSourceUrl: origin,
    bookSourceName: origin,
    header: '{"X-Source":"$origin"}',
    ruleSearch: SearchRule(coverUrl: 'img@src'),
  );

  /// 自行貼上的網址沒有書源。與同址、需要書源標頭的圖分開記。
  @override
  Future<fs.File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) async {
    final cover = (url: url, origin: '');
    asked.add(cover);
    final bytes = images[cover];
    if (bytes == null) throw const SocketException('一般圖片讀不到');
    final file = const LocalFileSystem().file(
      '${_dir.path}/plain-${images.keys.toList().indexOf(cover)}',
    );
    return file..writeAsBytesSync(bytes, flush: true);
  }

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async {
    final parts = key.split('\u0000');
    if (parts.length != 3) return null;
    final cover = (url: parts[2], origin: parts[1]);
    asked.add(cover);
    final bytes = images[cover];
    if (bytes == null) throw const SocketException('這個書源沒有這張圖');
    final file = File('${_dir.path}/${images.keys.toList().indexOf(cover)}')
      ..writeAsBytesSync(bytes, flush: true);
    return FileInfo(
      const LocalFileSystem().file(file.path),
      FileSource.Cache,
      DateTime(2100),
      key,
    );
  }
}

/// 每個網址都有書源（[CoverSite.source]）。
class CoverSourceDao extends Fake implements BookSourceDao {
  @override
  Future<BookSource?> getByUrl(String url) async => CoverSite.source(url);
}
