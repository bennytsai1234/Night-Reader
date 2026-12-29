import 'package:night_reader/core/config/app_config.dart';
import 'package:night_reader/core/constant/book_type.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source_kind.dart';
import 'package:night_reader/core/models/book/book_help.dart';
import 'package:night_reader/core/utils/html_formatter.dart';

import 'book_base.dart';

/// 網站原文裡寫成字面的換行（反斜線加 n，或 \r\n）。
final RegExp _literalLineBreak = RegExp(r'\\r\\n|\\n');

/// Book 擴展 - 類型感知與業務屬性
/// (原 Android BookExtensions.kt)
extension BookExtensions on BookBase {
  /// 這本書是小說、漫畫還是有聲（ADR 0053）：問這一個，不自己看 `type`。
  /// 加入書架與換源時照書源的類別寫進 `type`，書源的類型改了也跟著改。
  BookSourceKind get bookKind => BookSourceKind.ofBookType(type);

  /// 閱讀統計、書籤、標註記的書名：小說就是書名，漫畫、有聲加上前綴
  /// （[BookSourceKind.recordName]）。
  String get recordName => bookKind.recordName(name);

  bool get isLocal =>
      origin == BookType.localOrigin ||
      origin == BookType.localTag ||
      origin.startsWith('loc_');

  // --- 顯示輔助 ---
  String getRealAuthor() => BookHelp.formatBookAuthor(author);
  String? getDisplayCover() => displayCover.url;

  /// 不執行書源規則，只接受可直接顯示的網路網址。
  String? get customCoverLink {
    final url = customCoverUrl?.trim();
    if (url == null || url.isEmpty) return null;
    final uri = Uri.tryParse(url);
    return uri != null &&
            (uri.scheme == 'http' || uri.scheme == 'https') &&
            uri.host.isNotEmpty
        ? url
        : null;
  }

  /// 跟著圖片一起取書源。自訂網址可能是讀者手填、同步過來、或換源前選的，
  /// 沒有提供者紀錄時只當一般圖片，不能套用這本書現在的登入資訊（ADR 0089）。
  ({String? url, String origin}) get displayCover {
    if (customCoverLocalPath case final path? when path.isNotEmpty) {
      return (url: 'local://$path', origin: origin);
    }
    // 相簿的檔案只在選圖那台可用。找不到副本就改畫書源封面，保留原值供同步。
    if (customCoverLink case final url?) return (url: url, origin: '');
    if (coverLocalPath case final path? when path.isNotEmpty) {
      return (url: 'local://$path', origin: origin);
    }
    return (url: coverUrl, origin: origin);
  }

  String? getDisplayIntro() =>
      (customIntro == null || customIntro!.isEmpty) ? intro : customIntro;

  /// 書籍詳情顯示的簡介：讀者自己寫的（[customIntro]）照原樣，沒有就是
  /// [getShownSourceIntro]。
  String getShownIntro() {
    final custom = customIntro?.trim() ?? '';
    return custom.isNotEmpty ? custom : getShownSourceIntro();
  }

  /// 書源的簡介（[intro]）整理成一行一段的文字，沒有就是空字串。詳情頁抓到
  /// 時已經照 Legado 整理過，這裡再整理一次，資料庫裡早先存下、帶 HTML 標籤
  /// 的簡介也乾淨；網站原文寫成字面 `\n`（反斜線加 n）的換成換行，這點
  /// Legado 沒有處理。每段開頭的縮排拿掉。
  String getShownSourceIntro() {
    final raw = intro;
    if (raw == null) return '';
    return HtmlFormatter.format(raw.replaceAll(_literalLineBreak, '\n'))
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
  }

  /// 轉換為 SearchBook (對標 Android Book.toSearchBook)
  SearchBook toSearchBook() {
    return SearchBook(
      bookUrl: bookUrl,
      name: name,
      author: author,
      kind: kind,
      coverUrl: coverUrl,
      intro: intro,
      latestChapterTitle: latestChapterTitle,
      tocUrl: tocUrl,
      origin: origin,
      originName: originName,
      originOrder: originOrder,
      type: type,
      variable: variable,
      wordCount: wordCount,
      infoHtml: infoHtml,
      tocHtml: tocHtml,
    );
  }

  /// 是否使用淨化替換規則
  bool getUseReplaceRule() {
    final explicitValue = readConfig?.useReplaceRule;
    if (explicitValue != null) return explicitValue;
    // 漫畫、有聲書預設關閉淨化
    if (bookKind != BookSourceKind.novel) return false;
    return AppConfig.replaceEnableDefault;
  }

  bool getReSegment() => readConfig?.reSegment ?? false;

  /// 這本書的目錄反轉了沒（「反轉目錄」，[BookTocReverser]）。
  bool getReverseToc() => readConfig?.reverseToc ?? false;
}

/// Book 位元運算擴展
extension BookBitwiseExtension on BookBase {
  bool hasGroup(int groupIdMask) {
    if (!BookGroup.isUserGroupId(groupIdMask)) return true;
    return (group & groupIdMask) != 0;
  }

  void addGroup(int groupIdMask) => group |= groupIdMask;
  void removeGroup(int groupIdMask) => group &= ~groupIdMask;
}
