import 'dart:async';
import 'dart:io' show HttpStatus;

import 'package:dio/dio.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/network/cloudflare.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/response_limits.dart';
import 'package:night_reader/core/network/str_response.dart';
import 'package:night_reader/core/source/source_interaction.dart';

/// 一份目錄或一章正文從第一頁到最後一頁共用。分批只限制同時在手上的頁數，
/// 不能讓每一批重新取得整份額度。
final class WebBookPages {
  WebBookPages(this._section, {int? pageConcurrency, this.cancelToken})
    : concurrency = (pageConcurrency ?? _concurrency).clamp(1, _concurrency);

  // 正常正文有 110～121 頁（ADR 0072），目錄也可能超過 100 頁。兩者都沿用
  // 正文的 1000 頁上限，遇到不停產生新網址的規則，整份失敗、不回傳半份。
  static const int maxPages = 1000;
  static const int _concurrency = 4;

  final String _section;
  final int concurrency;
  final CancelToken? cancelToken;
  final _seen = <String>{};
  int _pageCount = 0;

  // 原始回應、展開成絕對網址的連結與解析結果各自計量。正常內容不會因為
  // 同一段文字既在網頁裡又在正文裡，就被算兩次而提早超限。
  late final responses = textBudget();
  late final _links = textBudget();

  ResponseBudget textBudget() => ResponseBudget.pages(_section);

  void checkCancelled() {
    if (cancelToken?.cancelError case final cancelled?) throw cancelled;
  }

  /// 排入前就檢查，包括一次列出所有下一頁的情形。
  bool reserve(String url) {
    if (!_seen.add(url)) return false;
    if (++_pageCount > maxPages) {
      throw ResourceLimitException('$_section分頁超過 $maxPages 頁，已停止載入');
    }
    _links.chargeText(url);
    return true;
  }

  /// 轉址後的網址也是同一頁，連回來時略過，不多算一頁。
  void redirectedTo(String url) {
    if (_seen.add(url)) _links.chargeText(url);
  }

  /// 直接重用的詳情頁和瀏覽器傳回的文字，扣掉已經從網路串流計量的部分。
  void includePage(StrResponse page) {
    if (page.raw.data is String) {
      responses.chargeText(page.body, countedBytes: page.countedBytes);
    }
  }

  /// 同一批可能有一頁先逾時，另一頁後來才超限。只留最先出錯的原因會讓
  /// 下載把整章重抓。取消優先，再看超限、其他重試無法解決的錯誤。
  Future<List<T>> waitForBatch<T>(Iterable<Future<T>> requests) async {
    try {
      final results = await requests.wait;
      checkCancelled();
      return results;
    } on ParallelWaitError<List<T?>, List<AsyncError?>> catch (batch) {
      checkCancelled();
      final errors = batch.errors.nonNulls;
      final failure =
          errors.where((e) => _isCancelled(e.error)).firstOrNull ??
          errors.where((e) => isOverLimit(e.error)).firstOrNull ??
          errors.where((e) => !canRetry(e.error)).firstOrNull ??
          errors.first;
      Error.throwWithStackTrace(failure.error, failure.stackTrace);
    }
  }

  static bool _isCancelled(Object error) =>
      error is DioException && CancelToken.isCancel(error);

  static bool isOverLimit(Object cause) => responseErrorChain(cause).any(
    (e) => e is ResourceLimitException || e is RuleJsResourceLimitException,
  );

  /// 同一輪重抓整章不能解除上限、登入或驗證要求。網站一時沒回應、
  /// 限流、回空白或 5xx 仍照原本的次數和間隔重試。
  static bool canRetry(Object cause) {
    for (final error in responseErrorChain(cause)) {
      switch (error) {
        case ResourceLimitException() ||
            RuleJsResourceLimitException() ||
            LockedChapterException() ||
            LoginCheckException() ||
            SourceVerificationException() ||
            HumanVerificationRequiredException() ||
            SiteBlockedException() ||
            LocalNetworkBlockedException() ||
            CredentialLeakBlockedException() ||
            SourceGoneException() ||
            DioException(type: DioExceptionType.badCertificate):
          return false;
        case DioException(:final response):
          if (_permanentStatus(response?.statusCode)) return false;
        case NetworkException(:final statusCode):
          if (_permanentStatus(statusCode)) return false;
      }
    }
    return true;
  }

  // ADR 0072 的實測有短暫的 403。需要驗證、被封鎖時由上面的明確錯誤判斷。
  static bool _permanentStatus(int? code) => switch (code) {
    HttpStatus.badRequest ||
    HttpStatus.unauthorized ||
    HttpStatus.notFound ||
    HttpStatus.gone ||
    HttpStatus.requestEntityTooLarge => true,
    _ => false,
  };
}
