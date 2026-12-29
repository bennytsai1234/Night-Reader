import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/models/book/book_help.dart';
import 'package:night_reader/core/utils/string_utils.dart';

/// 比對用的書名、作者與關鍵字：全形轉半形、去空白、轉小寫，繁體轉成簡體，
/// 繁體站與簡體站回傳的同一本書才會併成一張、照同樣的相關度排。
String normalizeSearchText(String? value) {
  if (value == null || value.isEmpty) return '';
  String normalize() => ChineseUtils.t2s(
    StringUtils.fullToHalf(value).replaceAll(_whitespace, '').toLowerCase(),
  );
  // 繁簡字典還沒載入時 t2s 原樣返回，這時的結果不記下來，載入後重算。
  if (!ChineseUtils.isInitialized) return normalize();
  return _normalizedText.putIfAbsent(value, normalize);
}

final RegExp _whitespace = RegExp(r'\s+');

/// 繁簡轉換一個書名要十幾微秒，合併每次重算都會對整份結果再做一次，所以把
/// 結果記下來。搜尋頁每次新搜尋開始時清空（[clearNormalizedSearchText]），
/// 大小不超過一次搜尋碰到的文字數。
final Map<String, String> _normalizedText = {};

/// 清掉 [normalizeSearchText] 記下的結果。
void clearNormalizedSearchText() => _normalizedText.clear();

/// 書源多半是簡體站，也有繁體站：關鍵字照原文搜，轉成另一種寫法後不同時
/// 也一起搜，輸入哪一種都找得到兩邊的書。
List<String> searchKeyVariants(String key) =>
    {key, ChineseUtils.t2s(key), ChineseUtils.s2t(key)}.toList();

/// 書名 [name]、作者 [author] 的結果是不是《[bookName]》這本書：書名正規化後
/// 相同；[checkAuthor] 時作者正規化後也要相同。正規化和搜尋合併卡同一套；
/// 自動換源（同 Legado 的精準搜尋，ADR 0069）與換封面照這一條認同一本書，
/// 手動換源與單章借源照 [isChangeSourceMatch]。
bool isSameBook(
  String name,
  String? author,
  String bookName,
  String? bookAuthor, {
  required bool checkAuthor,
}) {
  if (normalizeSearchText(name) != normalizeSearchText(bookName)) {
    return false;
  }
  return !checkAuthor ||
      normalizeSearchText(author) == normalizeSearchText(bookAuthor);
}

/// 換源搜尋的過濾條件（[isSameBook]），跟著搜尋送進書源 isolate，所以在只
/// 捕捉書名與作者的頂層函式裡建立。
bool Function(String name, String author) sameBookFilter(
  String bookName,
  String bookAuthor, {
  required bool checkAuthor,
}) =>
    (name, author) => isSameBook(
      name,
      author,
      bookName,
      bookAuthor,
      checkAuthor: checkAuthor,
    );

/// 搜尋時認過是《[bookName]》的候選（[isSameBook]），抓完詳情後書名、作者
/// 變成 [name]、[author]，還是不是同一本。書源寫了 `canReName` 時詳情頁的
/// 會蓋掉搜尋結果的，常多出網站字樣（「《夜雨》最新章節」「張三（著）」），
/// 這些不算換了一本：書名去掉書名號與結尾的網站字樣後要相同，作者照
/// [isChangeSourceMatch] 含這本書的作者就算，合寫的只剩其中一位也算。這本書
/// 沒寫作者時搜尋已經只認也沒寫的，詳情頁補上作者不算不同。
bool isSameBookAfterDetails(
  String name,
  String? author,
  String bookName,
  String? bookAuthor,
) {
  if (_bareTitle(name) != _bareTitle(bookName)) return false;
  String bare(String? value) =>
      normalizeSearchText(BookHelp.formatBookAuthor(value ?? ''));
  final theirs = bare(author);
  final mine = bare(bookAuthor);
  return theirs.contains(mine) ||
      mine.split(_authorSeparators).contains(theirs);
}

String _bareTitle(String name) {
  final title = normalizeSearchText(BookHelp.formatBookName(name))
      .replaceAll(_titleMarks, '');
  return _siteWords.firstMatch(title)?.group(1) ?? title;
}

final RegExp _authorSeparators = RegExp('[/、,&;|]');
final RegExp _titleMarks = RegExp('[《》]');

/// 書名後面只剩網站字樣時，第 1 組是書名。繁簡字典還沒載入時書名沒轉成
/// 簡體，兩種寫法都列。
final RegExp _siteWords = RegExp(
  r'^(.+?)(?:[()\[\]【】\-_—|,:·]*(?:最新|章[节節]|目[录錄]|列表|全文|全本|全集|'
  r'完整版|精校版|已?完[结結本]|[连連][载載]中?|在[线線]|免[费費]|[阅閱][读讀]|'
  r'[无無][弹彈]窗|小[说說]|txt|下[载載]))+[()\[\]【】\-_—|,:·]*$',
);

/// 手動換源與單章借源的清單列不列 [name]、[author] 這個結果（同 Legado
/// `ChangeBookSourceViewModel`）：書名正規化後相同；[checkAuthor] 時搜到的
/// 作者「含」這本書的作者 [bookAuthor]（「張三（著）」「張三／李四」也算）。
bool isChangeSourceMatch(
  String name,
  String? author,
  String bookName,
  String? bookAuthor, {
  required bool checkAuthor,
}) {
  if (normalizeSearchText(name) != normalizeSearchText(bookName)) {
    return false;
  }
  return !checkAuthor ||
      normalizeSearchText(author).contains(normalizeSearchText(bookAuthor));
}

/// 手動換源搜尋的過濾條件（[isChangeSourceMatch]），跟著搜尋送進書源
/// isolate。
bool Function(String name, String author) changeSourceFilter(
  String bookName,
  String bookAuthor, {
  required bool checkAuthor,
}) =>
    (name, author) => isChangeSourceMatch(
      name,
      author,
      bookName,
      bookAuthor,
      checkAuthor: checkAuthor,
    );
