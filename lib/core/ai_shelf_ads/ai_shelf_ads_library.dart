import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

/// 一次最多抽查幾本書，與每本最多讀幾章。讀進來的章節都留在手機裡試套，
/// 送給 AI 的只有其中一小部分（`aiShelfAdsMessages`）。
const int aiShelfAdsMaxBooks = 12;
const int aiShelfAdsChaptersPerBook = 10;

/// 抽查的一本書，與抽到的章節。存進暫停的進度，接著做時讀同樣的章節。
final class AiShelfAdsBook {
  const AiShelfAdsBook({
    required this.bookUrl,
    required this.origin,
    required this.name,
    required this.sourceName,
    required this.isLocal,
    required this.chapters,
  });

  final String bookUrl;
  final String origin;
  final String name;
  final String sourceName;
  final bool isLocal;

  /// 章節網址、在目錄裡第幾章與章名。
  final List<({String url, int index, String title})> chapters;

  // 開始讀章之前還不知道書源的登入值。進度只需要能在這台裝置上
  // 認出同一本、同一章，連第一次存都不寫入書目原文或網址。
  static const _prefix = 'nr-ads-key:';
  static String keyOf(String value) =>
      '$_prefix${sha256.convert(utf8.encode(value))}';

  static final _key = RegExp('^$_prefix[0-9a-f]{64}\$');
  static bool isKey(String value) => _key.hasMatch(value);

  static String savedKey(String value) => isKey(value) ? value : keyOf(value);

  bool get isReference => isKey(bookUrl);

  /// [fromJson] 也能讀以前直接存網址的版本。接續之前若又暫停，不重複轉換。
  Map<String, Object?> checkpoint() => {
    'bookUrl': savedKey(bookUrl),
    'origin': savedKey(origin),
    'name': savedKey(name),
    'sourceName': '',
    'isLocal': isLocal,
    'chapters': [
      for (final chapter in chapters)
        [savedKey(chapter.url), chapter.index, savedKey(chapter.title)],
    ],
  };

  static AiShelfAdsBook fromJson(Object? json) {
    if (json case {
      'bookUrl': final String bookUrl,
      'origin': final String origin,
      'name': final String name,
      'sourceName': final String sourceName,
      'isLocal': final bool isLocal,
      'chapters': final List<Object?> chapters,
    }) {
      return AiShelfAdsBook(
        bookUrl: bookUrl,
        origin: origin,
        name: name,
        sourceName: sourceName,
        isLocal: isLocal,
        chapters: [
          for (final chapter in chapters)
            if (chapter case [
              final String url,
              final int index,
              final String title,
            ])
              (url: url, index: index, title: title),
        ],
      );
    }
    throw const FormatException('抽查的書格式不對');
  }
}

/// 讀進來的一章：[number] 是這次抽查裡的編號（從 1 起，照計畫的順序固定），
/// [book] 是第幾本，[text] 是既有替換規則套用之後的正文。
typedef AiShelfAdsChapter = ({
  int number,
  int book,
  int index,
  String title,
  String text,
});

/// 抽查的書與正文。
final class AiShelfAdsSample {
  const AiShelfAdsSample({
    required this.books,
    required this.chapters,
    this.secrets = const {},
    this.skippedJsRules = false,
    this.chineseConvertType = 0,
  });

  final List<AiShelfAdsBook> books;
  final List<AiShelfAdsChapter> chapters;

  /// 這些書源的登入資料這類，送給 AI 前遮掉。
  final Set<String> secrets;
  final bool skippedJsRules;
  final int chineseConvertType;

  /// 預覽與警告裡的叫法：「《書名》第 12 章」。
  String labelOf(int number) {
    for (final chapter in chapters) {
      if (chapter.number == number) {
        return '《${books[chapter.book].name}》第 ${chapter.index + 1} 章';
      }
    }
    return '第 $number 章';
  }
}

/// 抽查用的書架：只讀手機裡已經存好的正文，不連書源網站。
abstract interface class AiShelfAdsLibrary {
  /// 挑書與章節。[bookUrls] 空的是自動挑，不然只在這幾本裡挑。
  Future<List<AiShelfAdsBook>> pick(
    List<String> bookUrls,
    CancelToken cancelToken,
  );

  /// 讀 [books] 挑好的章節；讀不到的略過。接著做時 [chineseConvertType] 照
  /// 當初那次的繁簡轉換，不然是現在的設定。
  Future<AiShelfAdsSample> read(
    List<AiShelfAdsBook> books,
    CancelToken cancelToken, {
    int? chineseConvertType,
    void Function(int done, int total)? onProgress,
  });
}
