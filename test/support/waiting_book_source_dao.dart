import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';

/// 第一次讀書源時停下，由測試決定何時回覆。
class WaitingBookSourceDao extends BookSourceDao {
  WaitingBookSourceDao(super.db);
  final began = Completer<void>();
  final finish = Completer<void>();

  static WaitingBookSourceDao install(AppDatabase db) {
    final di = GetIt.instance;
    final original = di<BookSourceDao>();
    final sources = WaitingBookSourceDao(db);
    di
      ..unregister<BookSourceDao>()
      ..registerSingleton<BookSourceDao>(sources);
    addTearDown(() {
      if (!sources.finish.isCompleted) sources.finish.complete();
      di
        ..unregister<BookSourceDao>()
        ..registerSingleton<BookSourceDao>(original);
    });
    return sources;
  }

  @override
  Future<BookSource?> getByUrl(String url) async {
    if (!began.isCompleted) {
      began.complete();
      await finish.future;
    }
    return super.getByUrl(url);
  }
}
