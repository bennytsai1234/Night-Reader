import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/book/book_base.dart';

/// 封面、插圖與章節共用的書本資料夾名稱。
String bookStorageKey(BookBase book) {
  final material = '${book.origin}\n${book.bookUrl}';
  return sha1.convert(utf8.encode(material)).toString();
}
