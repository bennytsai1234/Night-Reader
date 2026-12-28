import 'dart:convert';
import 'dart:typed_data';

import '../../read_books/opening_print.dart';
import '../json_read.dart';

/// 一本讀過的小說留下的開頭指紋（`OpeningPrint`，ADR 0103）：書移出書架後
/// 還在，換了書名重發的同一本照它認出來。照書名加作者記，同書籤。
class ReadBookPrint {
  ReadBookPrint({
    required this.bookName,
    this.bookAuthor = '',
    Uint8List? print,
    this.readAt = 0,
    this.acknowledged = false,
  }) : print = print ?? Uint8List(0);

  final String bookName;
  final String bookAuthor;

  /// `OpeningPrint.toBytes`；還沒讀、只按過「知道了」的書是空的。
  final Uint8List print;

  /// 記下指紋時最近一次讀它的時刻（毫秒），之後不再更新；沒讀過是 0。
  /// 兩本內容一樣時，照它分得出哪一本先讀。
  final int readAt;

  /// 讀者對這本書按過「知道了」，不再提醒。
  final bool acknowledged;

  /// 同一本書的兩筆合成一筆：指紋留資訊多的，讀的時刻取早的。
  ReadBookPrint mergedWith(ReadBookPrint other) => ReadBookPrint(
    bookName: bookName,
    bookAuthor: bookAuthor,
    print: other.print.length > print.length ? other.print : print,
    readAt: switch ((readAt, other.readAt)) {
      (0, final at) || (final at, 0) => at,
      (final a, final b) => a < b ? a : b,
    },
    acknowledged: acknowledged || other.acknowledged,
  );

  ReadBookPrint renamed(String name, String author) => ReadBookPrint(
    bookName: name,
    bookAuthor: author,
    print: print,
    readAt: readAt,
    acknowledged: acknowledged,
  );

  Map<String, dynamic> toJson() => {
    'bookName': bookName,
    'bookAuthor': bookAuthor,
    'print': base64Encode(print),
    'readAt': readAt,
    'acknowledged': acknowledged,
  };

  factory ReadBookPrint.fromJson(Map<String, dynamic> json) => ReadBookPrint(
    bookName: readJsonString(json['bookName']) ?? '',
    bookAuthor: readJsonString(json['bookAuthor']) ?? '',
    print: _decode(readJsonString(json['print'])),
    readAt: readJsonInt(json['readAt'], fallback: 0),
    acknowledged: json['acknowledged'] == true,
  );

  static Uint8List? _decode(String? text) {
    if (text == null || text.length > (OpeningPrint.maxBytes + 2) ~/ 3 * 4) {
      return null;
    }
    try {
      final bytes = base64Decode(text);
      if (bytes.length > OpeningPrint.maxBytes || bytes.length % 4 != 0) {
        return null;
      }
      return bytes;
    } on FormatException {
      return null;
    }
  }
}
