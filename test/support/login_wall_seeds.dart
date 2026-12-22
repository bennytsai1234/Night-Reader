// 要登入才讀得到的書：書源有登入，網站每一頁都只回「請先登錄」。

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/network_service.dart';

const kLockedOrigin = 'https://locked.test';

BookSource lockedSource({int type = 0}) => BookSource.fromJson({
  'bookSourceUrl': kLockedOrigin,
  'bookSourceName': '會員書閣',
  'bookSourceType': type,
  'loginUrl': '$kLockedOrigin/login',
  'ruleToc': {
    'chapterList': 'class.chapter',
    'chapterName': 'text',
    'chapterUrl': 'href',
  },
  'ruleContent': {'content': 'id.content@html'},
});

Book lockedBook(String name, {int type = 0}) => Book(
  bookUrl: '$kLockedOrigin/book/${name.hashCode}',
  tocUrl: '$kLockedOrigin/book/${name.hashCode}/toc',
  origin: kLockedOrigin,
  originName: '會員書閣',
  name: name,
  author: '佚名',
  type: type,
  isInBookshelf: true,
  totalChapterNum: 12,
  durChapterTime: DateTime(2026, 12).millisecondsSinceEpoch,
);

/// App 的連線換成記憶體裡的網站；放在 `tester.runAsync` 裡。
Future<void> installLoginWall() async {
  await NetworkService().init(ephemeral: true);
  NetworkService().dio
    ..interceptors.clear()
    ..httpClientAdapter = _LoginWall();
}

class _LoginWall implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromBytes(
    utf8.encode('<html><body><p>請先登錄後閱讀</p></body></html>'),
    200,
    headers: {
      Headers.contentTypeHeader: ['text/html; charset=utf-8'],
    },
  );

  @override
  void close({bool force = false}) {}
}
