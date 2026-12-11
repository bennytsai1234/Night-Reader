import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:night_reader/core/utils/network_utils.dart';
import 'package:night_reader/core/models/source/rule_data_interface.dart';

/// 付費章節的提示（[BookChapter.isLocked]，ADR 0057），三個閱讀器共用。
const String lockedChapterNotice = '付費章節';

/// BookChapter - 章節模型
/// (原 Android data/entities/BookChapter.kt)
class BookChapter implements RuleDataInterface {
  String url; // 章節地址
  String title; // 章節名稱
  bool isVolume; // 是否為卷標題
  String baseUrl; // 基礎 URL (用於拼接相對路徑)
  String bookUrl; // 所屬書籍地址
  int index; // 章節索引
  bool isVip; // 是否為 VIP 章節
  bool isPay; // 是否已購買
  String? resourceUrl; // 音訊或資源真實 URL
  String? tag; // 標籤 (如更新時間)
  String? wordCount; // 本章字數
  int? start; // 文本起始偏移 (針對本地大文件)
  int? end; // 文本終止偏移
  String? startFragmentId;
  String? endFragmentId;
  String? variable; // 自定義變量 (JSON)
  String? content; // 章節內容

  BookChapter({
    this.url = '',
    this.title = '',
    this.isVolume = false,
    this.baseUrl = '',
    this.bookUrl = '',
    this.index = 0,
    this.isVip = false,
    this.isPay = false,
    this.resourceUrl,
    this.tag,
    this.wordCount,
    this.start,
    this.end,
    this.startFragmentId,
    this.endFragmentId,
    this.variable,
    this.content,
  });

  /// 書源標了付費、還沒買：網站只會回付費提示，不是正文。夜讀不抓、不買，
  /// 目錄留著鎖頭，閱讀、下載時跳過（ADR 0057）。
  bool get isLocked => isVip && !isPay;

  /// 漫畫閱讀器與有聲書播放器換章時跳過的：分卷標題（沒有圖、沒有音訊）
  /// 與付費章節。
  bool get isSkippedWhenReading => isVolume || isLocked;

  // 變量地圖 (原 Android variableMap)
  @override
  Map<String, String> get variableMap {
    if (variable == null || variable!.isEmpty) return {};
    try {
      return Map<String, String>.from(jsonDecode(variable!));
    } catch (_) {
      return {};
    }
  }

  @override
  void putVariable(String key, String? value) {
    final map = variableMap;
    if (value == null) {
      map.remove(key);
    } else {
      map[key] = value;
    }
    variable = map.isEmpty ? null : jsonEncode(map);
  }

  @override
  String getVariable(String key) => variableMap[key] ?? '';

  /// 獲取絕對 URL (對標 Android BookChapter.getAbsoluteURL)：相對網址照
  /// [baseUrl] 補成絕對，章節網址的 Legado 選項（`,{...}`）留在後面；
  /// [baseUrl] 自己帶的選項不算進網址（[NetworkUtils.getAbsoluteURL]）。
  String getAbsoluteURL() {
    if (url.isEmpty) return baseUrl;
    if (url.startsWith(title) && isVolume) return baseUrl;
    return NetworkUtils.getAbsoluteURL(baseUrl, url);
  }

  /// 這一章給人看的網頁：絕對網址去掉 Legado 的網址選項（`,{...}`）；
  /// 不是 http(s)（本地書、`data:`）時為 null。
  String? get webPageUrl {
    final absolute = getAbsoluteURL()
        .split(RegExp(r'\s*,\s*(?=\{)'))
        .first
        .trim();
    final uri = Uri.tryParse(absolute);
    if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) {
      return null;
    }
    return absolute;
  }

  /// 獲取緩存文件名 (原 Android getFileName)
  String getFileName({String suffix = 'nb'}) =>
      fileNameFor(index, title, suffix: suffix);

  static String fileNameFor(int index, String title, {String suffix = 'nb'}) {
    final titleMD5 = md5
        .convert(utf8.encode(title))
        .toString()
        .substring(0, 16);
    final idxStr = index.toString().padLeft(5, '0');
    return '$idxStr-$titleMD5.$suffix';
  }

  factory BookChapter.fromJson(Map<String, dynamic> json) {
    return BookChapter(
      url: json['url'] ?? '',
      title: json['title'] ?? '',
      isVolume: json['isVolume'] == 1 || json['isVolume'] == true,
      baseUrl: json['baseUrl'] ?? '',
      bookUrl: json['bookUrl'] ?? '',
      index: json['index'] ?? 0,
      isVip: json['isVip'] == 1 || json['isVip'] == true,
      isPay: json['isPay'] == 1 || json['isPay'] == true,
      resourceUrl: json['resourceUrl'],
      tag: json['tag'],
      wordCount: json['wordCount'],
      start: json['start'],
      end: json['end'],
      startFragmentId: json['startFragmentId']?.toString(),
      endFragmentId: json['endFragmentId']?.toString(),
      variable: json['variable'],
      content: json['content'],
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'url': url,
      'title': title,
      'isVolume': isVolume ? 1 : 0,
      'baseUrl': baseUrl,
      'bookUrl': bookUrl,
      'index': index,
      'isVip': isVip ? 1 : 0,
      'isPay': isPay ? 1 : 0,
      'resourceUrl': resourceUrl,
      'tag': tag,
      'wordCount': wordCount,
      'start': start,
      'end': end,
      'startFragmentId': startFragmentId,
      'endFragmentId': endFragmentId,
      'variable': variable,
      'content': content,
    };
  }

  BookChapter copyWith({
    String? url,
    String? title,
    bool? isVolume,
    String? baseUrl,
    String? bookUrl,
    int? index,
    bool? isVip,
    bool? isPay,
    String? resourceUrl,
    String? tag,
    String? wordCount,
    int? start,
    int? end,
    String? startFragmentId,
    String? endFragmentId,
    String? variable,
    String? content,
  }) {
    return BookChapter(
      url: url ?? this.url,
      title: title ?? this.title,
      isVolume: isVolume ?? this.isVolume,
      baseUrl: baseUrl ?? this.baseUrl,
      bookUrl: bookUrl ?? this.bookUrl,
      index: index ?? this.index,
      isVip: isVip ?? this.isVip,
      isPay: isPay ?? this.isPay,
      resourceUrl: resourceUrl ?? this.resourceUrl,
      tag: tag ?? this.tag,
      wordCount: wordCount ?? this.wordCount,
      start: start ?? this.start,
      end: end ?? this.end,
      startFragmentId: startFragmentId ?? this.startFragmentId,
      endFragmentId: endFragmentId ?? this.endFragmentId,
      variable: variable ?? this.variable,
      content: content ?? this.content,
    );
  }
}
