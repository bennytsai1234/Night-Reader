import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';

/// 不管問哪個網址都回 [source]；null 是沒有這個書源。
class SingleSourceDao extends Fake implements BookSourceDao {
  SingleSourceDao(this.source);

  final BookSource? source;

  @override
  Future<BookSource?> getByUrl(String url) async => source;
}

/// 可以把書源讀取卡住的 DAO，用來觀察「重新載入中」的畫面。
class GatedSourceDao extends BookSourceDao {
  GatedSourceDao(super.db);

  Completer<void>? gate;

  @override
  Future<List<BookSource>> getAllPart() async {
    await gate?.future;
    return super.getAllPart();
  }

  @override
  Future<void> updateEnabledByUrl(String url, bool enabled) async {
    await gate?.future;
    return super.updateEnabledByUrl(url, enabled);
  }
}
