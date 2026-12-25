import '../json_read.dart';
import 'book_source_base.dart';
import 'book_source_rules.dart';
import 'book_source_serialization.dart';

export 'book_source_base.dart';
export 'book_source_rules.dart';
export 'book_source_logic.dart';

/// BookSource - 書源模型 (重構後)
/// 完整相容 Legado 3.0 JSON 書源格式
/// (原 Android data/entities/BookSource.kt)
class BookSource extends BookSourceBase {
  BookSource({
    String bookSourceUrl = '',
    String bookSourceName = '',
    String? bookSourceGroup,
    int bookSourceType = 0,
    String? bookUrlPattern,
    int customOrder = 0,
    bool enabled = true,
    bool enabledExplore = true,
    String? jsLib,
    bool enabledCookieJar = true,
    String? concurrentRate,
    String? header,
    String? loginUrl,
    String? loginUi,
    String? loginCheckJs,
    String? coverDecodeJs,
    String? bookSourceComment,
    String? variableComment,
    int lastUpdateTime = 0,
    int respondTime = 180000,
    int lastCheckTime = 0,
    int weight = 0,
    String? exploreUrl,
    String? exploreScreen,
    ExploreRule? ruleExplore,
    String? searchUrl,
    SearchRule? ruleSearch,
    BookInfoRule? ruleBookInfo,
    TocRule? ruleToc,
    ContentRule? ruleContent,
    ReviewRule? ruleReview,
  }) {
    this.bookSourceUrl = bookSourceUrl;
    this.bookSourceName = bookSourceName;
    this.bookSourceGroup = bookSourceGroup;
    this.bookSourceType = bookSourceType;
    this.bookUrlPattern = bookUrlPattern;
    this.customOrder = customOrder;
    this.enabled = enabled;
    this.enabledExplore = enabledExplore;
    this.jsLib = jsLib;
    this.enabledCookieJar = enabledCookieJar;
    this.concurrentRate = concurrentRate;
    this.header = header;
    this.loginUrl = loginUrl;
    this.loginUi = loginUi;
    this.loginCheckJs = loginCheckJs;
    this.coverDecodeJs = coverDecodeJs;
    this.bookSourceComment = bookSourceComment;
    this.variableComment = variableComment;
    this.lastUpdateTime = lastUpdateTime;
    this.respondTime = respondTime;
    this.lastCheckTime = lastCheckTime;
    this.weight = weight;
    this.exploreUrl = exploreUrl;
    this.exploreScreen = exploreScreen;
    this.ruleExplore = ruleExplore;
    this.searchUrl = searchUrl;
    this.ruleSearch = ruleSearch;
    this.ruleBookInfo = ruleBookInfo;
    this.ruleToc = ruleToc;
    this.ruleContent = ruleContent;
    this.ruleReview = ruleReview;
  }

  /// 書源的開關沒寫時預設打開；寫了看不懂的值（例如 `"disabled"`）當成關，
  /// 和 Legado（Gson）一樣。
  static bool _readSwitch(dynamic value) =>
      readJsonBool(value, fallback: value == null);

  factory BookSource.fromJson(Map<String, dynamic> json) {
    return BookSource(
      bookSourceUrl: readJsonString(json['bookSourceUrl']) ?? '',
      bookSourceName: readJsonString(json['bookSourceName']) ?? '',
      bookSourceGroup: readJsonString(json['bookSourceGroup']),
      bookSourceType: readJsonInt(json['bookSourceType'], fallback: 0),
      bookUrlPattern: readJsonString(json['bookUrlPattern']),
      customOrder: readJsonInt(json['customOrder'], fallback: 0),
      enabled: _readSwitch(json['enabled']),
      enabledExplore: _readSwitch(json['enabledExplore']),
      jsLib: readJsonString(json['jsLib']),
      enabledCookieJar: _readSwitch(json['enabledCookieJar']),
      concurrentRate: readJsonString(json['concurrentRate']),
      header: readJsonString(json['header']),
      loginUrl: readJsonString(json['loginUrl']),
      loginUi: readJsonString(json['loginUi']),
      loginCheckJs: readJsonString(json['loginCheckJs']),
      coverDecodeJs: readJsonString(json['coverDecodeJs']),
      bookSourceComment: readJsonString(json['bookSourceComment']),
      variableComment: readJsonString(json['variableComment']),
      lastUpdateTime: readJsonInt(json['lastUpdateTime'], fallback: 0),
      respondTime: readJsonInt(json['respondTime'], fallback: 180000),
      weight: readJsonInt(json['weight'], fallback: 0),
      exploreUrl: readJsonString(json['exploreUrl']),
      exploreScreen: readJsonString(json['exploreScreen']),
      ruleExplore: _readRule(json['ruleExplore'], ExploreRule.fromJson),
      searchUrl: readJsonString(json['searchUrl']),
      ruleSearch: _readRule(json['ruleSearch'], SearchRule.fromJson),
      ruleBookInfo: _readRule(json['ruleBookInfo'], BookInfoRule.fromJson),
      ruleToc: _readRule(json['ruleToc'], TocRule.fromJson),
      ruleContent: _readRule(json['ruleContent'], ContentRule.fromJson),
      ruleReview: _readRule(json['ruleReview'], ReviewRule.fromJson),
    );
  }

  static T? _readRule<T>(
    dynamic rule,
    T Function(Map<String, dynamic> json) fromJson,
  ) => rule == null ? null : fromJson(BookSourceSerialization.parseRule(rule));

  Map<String, dynamic> toJson() => BookSourceSerialization.sourceToJson(this);

  /// 給 Legado 讀的樣子（備份、匯出、分享）：開關寫 `true`／`false`
  /// （[BookSourceSerialization.legadoJsonOf]）。
  Map<String, dynamic> toLegadoJson() =>
      BookSourceSerialization.legadoJsonOf(toJson());

  String getCheckKeyword(String defaultValue) {
    return (ruleSearch?.checkKeyWord != null &&
            ruleSearch!.checkKeyWord!.isNotEmpty)
        ? ruleSearch!.checkKeyWord!
        : defaultValue;
  }
}
