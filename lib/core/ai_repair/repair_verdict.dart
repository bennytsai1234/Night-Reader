import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/engine/web_book/book_list_parser.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';

import 'ai_repair_prompt.dart';

/// 這次校驗搜尋、詳情、目錄、正文都過了：沒問題，或只有發現頁有事。
bool readsFine(SourceCheckIsolateResult result) =>
    result.isHealthy || _onlyDiscoveryFails(result);

/// 只有發現頁連不上、回錯誤或太慢（[SourceCheckIsolateResult.discoveryUnreachable]），
/// 搜尋到正文都過了。
bool onlyDiscoveryDown(SourceCheckIsolateResult? result) =>
    result != null && result.discoveryUnreachable && readsFine(result);

/// 校驗的結果可以存：沒問題；或原本搜尋、閱讀有壞（[before] 不是只壞
/// 發現頁），現在只剩發現頁失效、而 AI 沒動發現頁用的規則（[_touchedDiscovery]）
/// ——發現頁原本就壞了，搜尋與閱讀修好了還是比原本好。原本就只壞發現頁、
/// 或不知道原本壞在哪（[before] 是 null）的，要整個沒問題才算。
///
/// 發現頁是連不上、不是規則抓不到時（[onlyDiscoveryDown]），借用的搜尋規則
/// 改了也不算 AI 弄壞的。
bool usableFix(
  SourceCheckIsolateResult? result,
  BookSource original,
  BookSource candidate, {
  required SourceHealthCategory? before,
}) {
  if (result == null) return false;
  if (result.isHealthy) return true;
  if (before == null || _discoveryOnly.contains(before)) return false;
  if (!_onlyDiscoveryFails(result)) return false;
  return result.discoveryUnreachable
      ? !changedParts(original, candidate).contains('發現')
      : !_touchedDiscovery(original, candidate);
}

bool _onlyDiscoveryFails(SourceCheckIsolateResult result) =>
    _discoveryOnly.contains(
      BookSource.fromJson(result.updatedSourceJson).runtimeHealth.category,
    );

/// AI 動了發現頁用的規則：改了發現的規則，或改了搜尋規則、而發現頁用搜尋
/// 規則解析（[BookListParser.exploreUsesSearchRule]）。2026-11-12 實跑
/// 一個書源：發現沒有自己的書單規則，AI 把搜尋改成網站的 API，發現頁跟著
/// 抓不到書，卻照「AI 沒動發現」收下。
bool _touchedDiscovery(BookSource original, BookSource candidate) {
  final parts = changedParts(original, candidate);
  if (parts.contains('發現')) return true;
  return parts.contains('搜尋') &&
      (BookListParser.exploreUsesSearchRule(original) ||
          BookListParser.exploreUsesSearchRule(candidate));
}

/// 只剩發現頁沒過、AI 改了發現頁借用的搜尋規則時，回給 AI 的那一句事實。
String? discoveryNote(
  SourceCheckIsolateResult? result,
  BookSource original,
  BookSource candidate,
) {
  if (result == null ||
      result.discoveryUnreachable ||
      !_onlyDiscoveryFails(result)) {
    return null;
  }
  final parts = changedParts(original, candidate);
  if (parts.contains('發現') || !parts.contains('搜尋')) return null;
  if (!_touchedDiscovery(original, candidate)) return null;
  return aiRepairExploreBorrowsSearch;
}

const Set<SourceHealthCategory> _discoveryOnly = {
  SourceHealthCategory.discoveryBroken,
  SourceHealthCategory.discoveryDetailBroken,
  SourceHealthCategory.discoveryTocBroken,
  SourceHealthCategory.discoveryContentBroken,
};

/// AI 回的書源照原本的身分組起來（[creating] 見 [candidateFrom]）；欄位的
/// 型別或數值不對（例如超出範圍的數字）時是 null，當成讀不懂。
BookSource? candidateOrNull(
  BookSource original,
  Map<String, dynamic> json, {
  bool creating = false,
}) {
  try {
    return candidateFrom(original, json, creating: creating);
  } catch (error) {
    AppLog.d('AI 回的書源讀不出來: $error');
    return null;
  }
}
