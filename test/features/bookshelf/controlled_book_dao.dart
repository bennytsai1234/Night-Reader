import 'dart:async';

import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/models/book/book.dart';

/// 數讀了幾次單本與整份；可以扣住下一次讀取，或讓下一次整份失敗。
class ControlledBookDao extends BookDao {
  ControlledBookDao(super.db);

  int single = 0;
  int full = 0;
  bool failFull = false;
  ({Completer<void> read, Completer<void> release, bool full, bool fail})?
  _held;

  void reset() => single = full = 0;

  /// 下一次指定的讀取完成後扣著，[release] 才交回。
  ({Future<void> reading, void Function() release}) hold({
    bool full = false,
    bool fail = false,
  }) {
    final held = _held = (
      read: Completer(),
      release: Completer(),
      full: full,
      fail: fail,
    );
    return (reading: held.read.future, release: held.release.complete);
  }

  @override
  Future<Book?> getByUrl(String url) async {
    single++;
    final book = await super.getByUrl(url);
    await _pause(full: false);
    return book;
  }

  Future<void> _pause({required bool full}) async {
    final held = _held;
    if (held == null || held.full != full) return;
    _held = null;
    held.read.complete();
    await held.release.future;
    if (held.fail) throw StateError('延遲的讀取失敗');
  }

  @override
  Future<List<Book>> getInBookshelf() async {
    full++;
    if (failFull) {
      failFull = false;
      throw StateError('讀不到');
    }
    final books = await super.getInBookshelf();
    await _pause(full: true);
    return books;
  }
}
