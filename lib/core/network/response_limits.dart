import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/app_exception.dart';

/// 書源網路回應一次最多幾位元組（#693）：邊收邊數，超過就取消這個回應，
/// 只讓那一頁、那張圖或那本書失敗。
///
/// 數字取實測最大值的約十倍，量不到的照 issue 的量級：
/// - 文字：目錄 3000 章 182.5 KiB、搜尋 50 筆 56.4 KiB、正文 17K 字
///   52.6 KiB（#717 記錄的合成頁大小）。
///   一般網頁的十倍只有 1.8 MiB，但書源匯入檔也是一個文字回應：#708 量到
///   3000 個書源 16.7 MiB，issue 說網站回應的文字是「數十 MB」，取 24 MiB
///   （量到的匯入檔再留約 1.4 倍）。
/// - 位元組（單張圖、規則的 `getByteArray`）：App 圖示 1.0 MiB、合成的
///   5 MiB 長條圖。issue 說單張圖約 100 MB，但這裡的位元組會整份留在記憶體
///   （可能再交給規則 JS 解碼），4 GB 手機取不下，取 32 MiB（長條圖的 6.4
///   倍；ADR 0087 記的 JS 記憶體上限下，超過約 10 MiB 的圖本來就解不了密）。
/// - 寫磁碟（有聲書下載）：ADR 0055 一集常見 5–20 MB，十倍是 200 MB，取
///   256 MiB。邊收邊寫，不整份留在記憶體。
/// - `java.ajaxAll` 一批：同時 16 個請求，目錄一頁 182.5 KiB 共 2.9 MiB，
///   十倍約 29 MiB，取 32 MiB。
abstract final class ResponseLimits {
  static const int defaultMaxTextBytes = 24 * 1024 * 1024;
  static const int defaultMaxByteBytes = 32 * 1024 * 1024;
  static const int defaultMaxFileBytes = 256 * 1024 * 1024;
  static const int defaultMaxBatchBytes = 32 * 1024 * 1024;

  /// 一頁網頁、API 回應、書源匯入檔這類文字。
  @visibleForTesting
  static int maxTextBytes = defaultMaxTextBytes;

  /// 一張圖、`java.getByteArray` 這類要整份留在記憶體或交給規則的位元組。
  @visibleForTesting
  static int maxByteBytes = defaultMaxByteBytes;

  /// 寫進手機的下載檔（有聲書一集）。
  @visibleForTesting
  static int maxFileBytes = defaultMaxFileBytes;

  /// `java.ajaxAll` 一批回應、一份目錄或一章正文的所有分頁合計。
  @visibleForTesting
  static int maxBatchBytes = defaultMaxBatchBytes;

  static ResponseLimit get text => ResponseLimit(
    maxBytes: maxTextBytes,
    message:
        '這一頁的內容太大，超過夜讀的大小上限'
        '（${sizeLabel(maxTextBytes)}），沒有載入',
  );

  static ResponseLimit get bytes => ResponseLimit(
    maxBytes: maxByteBytes,
    message:
        '這張圖或檔案太大，超過夜讀的大小上限'
        '（${sizeLabel(maxByteBytes)}），沒有載入',
  );

  static ResponseLimit get file => ResponseLimit(
    maxBytes: maxFileBytes,
    message:
        '這個下載檔太大，超過夜讀的大小上限'
        '（${sizeLabel(maxFileBytes)}），沒有下載',
  );

  /// 超過一批上限時的原因。
  static String batchTooLargeMessage(int maxBytes) =>
      '書源一次抓的內容太大，超過夜讀的大小上限'
      '（${sizeLabel(maxBytes)}），這條規則沒有跑完';

  /// 串流回應的「放掉」函式放在 [ResponseBody.extra] 的鍵（[ResponseType.stream]）：
  /// dio 把回應串流包了一層，取消那個包裝不會停掉底下的連線；轉址時用這個
  /// 函式直接取消，連線才不會佔到逾時。
  static const String streamCancelKey = 'sourceResponseStreamCancel';

  /// 位元組數寫成「24 MiB」；不是整數 MiB 時寫位元組。
  static String sizeLabel(int bytes) => bytes % (1024 * 1024) == 0
      ? '${bytes ~/ (1024 * 1024)} MiB'
      : '$bytes 位元組';
}

/// 一種回應的上限與超過時給讀者看的原因。
final class ResponseLimit {
  const ResponseLimit({required this.maxBytes, required this.message});

  /// 請求選項 `extra` 裡放 [ResponseLimit] 的鍵（`SourceProxyAdapter` 與
  /// [LimitedHttpClientAdapter] 都看它）。轉址與 Cloudflare 重試照樣帶著。
  static const String extraKey = 'sourceResponseLimit';

  final int maxBytes;

  /// 給讀者看的一句原因，呼叫端照現有的失敗畫面顯示。
  final String message;
}

/// 同一批請求的所有回應共用一份總量（[ResponseLimits.maxBatchBytes]）：
/// 每個回應邊收邊記在這裡，任一個讓總量超過就整批失敗。
///
/// 在建立 `java.ajaxAll` 這件工作的地方（書源 isolate）建立，經請求選項的
/// `extra` 交給網路 isolate 的 [SourceProxyAdapter]。
final class ResponseBudget {
  /// 上限在建立時定下來（[ResponseLimits.maxBatchBytes]），跟著工作送到別的
  /// isolate；那裡讀不到這裡的設定。
  ResponseBudget({int? maxBytes})
    : maxBytes = maxBytes ?? ResponseLimits.maxBatchBytes,
      message = ResponseLimits.batchTooLargeMessage(
        maxBytes ?? ResponseLimits.maxBatchBytes,
      );

  /// 同一份目錄、同一章正文合計，沿用整批回應的 32 MiB 上限。
  ResponseBudget.pages(String section)
    : maxBytes = ResponseLimits.maxBatchBytes,
      message =
          '$section的內容合計超過夜讀的大小上限'
          '（${ResponseLimits.sizeLabel(ResponseLimits.maxBatchBytes)}），沒有載入';

  static const String extraKey = 'sourceResponseBudget';

  final int maxBytes;

  /// 超過時給讀者看的原因。
  final String message;

  int _received = 0;

  /// 這一批已經收了幾位元組。
  int get received => _received;

  void charge(int bytes) {
    _received += bytes;
    if (_received > maxBytes) {
      throw ResourceLimitException(message);
    }
  }

  /// 已有的頁面和規則產生的文字沒有回應串流。照 UTF-8 的位元組數計，
  /// 不為了檢查大小再把整段文字編成另一份。
  /// 網頁接手已經計量的回應，只補計展開後增加的部分。
  void chargeText(String text, {int countedBytes = 0}) {
    var bytes = 0;
    for (final rune in text.runes) {
      bytes += switch (rune) {
        <= 0x7f => 1,
        <= 0x7ff => 2,
        <= 0xffff => 3,
        _ => 4,
      };
    }
    if (bytes > countedBytes) charge(bytes - countedBytes);
  }
}

/// 回應超過上限時的原因，順便記進 App 日誌（呼叫端還沒記過）。
ResourceLimitException responseTooLarge(ResponseLimit limit, {String? url}) {
  AppLog.w(
    '網路回應超過大小上限（${ResponseLimits.sizeLabel(limit.maxBytes)}）：'
    '${url ?? '不知道網址'}',
  );
  return ResourceLimitException(limit.message);
}

/// 照 [options] 的 `extra` 限制這個回應的串流（[ResponseLimit.extraKey]、
/// [ResponseBudget.extraKey]）：沒有限制時原樣傳回。超過時丟出
/// [ResourceLimitException]，呼叫端照現有的失敗畫面顯示。
Future<void> applyResponseLimit(
  ResponseBody body,
  RequestOptions options,
) async {
  final limit = options.extra[ResponseLimit.extraKey];
  if (limit is! ResponseLimit) return;
  // HEAD 沒有本文，表頭的長度是同一個網址 GET 回來的大小，不算這次收到的。
  if (options.method.toUpperCase() == 'HEAD') return;
  final budget = options.extra[ResponseBudget.extraKey];
  await limitResponseBody(
    body,
    limit,
    budget: budget is ResponseBudget ? budget : null,
    url: options.uri.toString(),
  );
  if (options.responseType == ResponseType.stream) {
    _makeStreamCancellable(body);
  }
}

/// 把 [body] 的串流換成可以直接放掉的：取消 [ResponseLimits.streamCancelKey]
/// 的函式會停掉底下的訂閱，連線跟著關。
///
/// dio 的 `handleResponseStream` 把串流包進一個沒有 `onCancel` 的
/// `StreamController`，取消外面那層不會停掉底下的 `HttpClientResponse`。
/// 這裡接住實際的訂閱，轉址時才放得掉舊回應。有人開始讀才訂閱底下的串流，
/// 讀之前的資料不會先堆在記憶體裡；沒人讀就放掉時，訂閱一下立刻取消。
void _makeStreamCancellable(ResponseBody body) {
  final source = body.stream;
  StreamSubscription<Uint8List>? subscription;
  var released = false;
  late final StreamController<Uint8List> controller;
  controller = StreamController<Uint8List>(
    onListen: () {
      if (released) return;
      subscription = source.listen(
        (chunk) {
          if (!controller.isClosed) controller.add(chunk);
        },
        onError: (Object error, StackTrace stackTrace) {
          if (controller.isClosed) return;
          controller.addError(error, stackTrace);
          unawaited(controller.close());
        },
        onDone: () => unawaited(controller.close()),
        cancelOnError: true,
      );
    },
    onPause: () => subscription?.pause(),
    onResume: () => subscription?.resume(),
    onCancel: () => subscription?.cancel(),
  );
  body.stream = controller.stream;
  body.extra[ResponseLimits.streamCancelKey] = () {
    if (released) return;
    released = true;
    final active = subscription ?? source.listen(null);
    unawaited(active.cancel().catchError((_) {}));
    if (!controller.isClosed) {
      unawaited(controller.close().catchError((_) {}));
    }
  };
}

/// [applyResponseLimit] 的本體：先看表頭宣告的長度，再邊收邊數。
///
/// 表頭可能謊報：宣告得比上限大就當場失敗（伺服器保證至少這麼多），宣告得
/// 小照實際收到的量擋，不能靠表頭繞過。
Future<void> limitResponseBody(
  ResponseBody body,
  ResponseLimit limit, {
  ResponseBudget? budget,
  String? url,
}) async {
  final declared = int.tryParse(
    body.headers[Headers.contentLengthHeader]?.firstOrNull ?? '',
  );
  if (declared != null && declared > limit.maxBytes) {
    await _discardBody(body);
    throw responseTooLarge(limit, url: url);
  }
  var received = 0;
  body.stream = body.stream.map((chunk) {
    received += chunk.length;
    if (received > limit.maxBytes) {
      throw responseTooLarge(limit, url: url);
    }
    if (budget != null) {
      try {
        budget.charge(chunk.length);
      } on ResourceLimitException {
        AppLog.w('網路回應超過一次抓取的總量上限：${url ?? '不知道網址'}');
        rethrow;
      }
    }
    return chunk;
  });
}

/// 不讀這個回應了：取消訂閱讓底下的連線關掉。
Future<void> _discardBody(ResponseBody body) async {
  try {
    await body.stream.listen(null).cancel();
  } catch (_) {
    // 本來就斷了。
  }
}

/// 包住其他 [HttpClientAdapter]，照請求選項的 `extra` 限制回應大小
/// （[ResponseLimit]）。自己另建連線的請求（例如匯入書源不送瀏覽器標識的
/// 那條）用它才套得到上限。
final class LimitedHttpClientAdapter implements HttpClientAdapter {
  LimitedHttpClientAdapter(this._inner);

  final HttpClientAdapter _inner;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = await _inner.fetch(options, requestStream, cancelFuture);
    await applyResponseLimit(body, options);
    return body;
  }

  @override
  void close({bool force = false}) => _inner.close(force: force);
}

/// 不是 dio 的連線（`flutter_cache_manager` 抓封面用的 `http.Client`）：
/// 邊收邊數，超過 [limit] 時這個回應失敗。
final class LimitedHttpClient extends http.BaseClient {
  LimitedHttpClient(this._inner, this._limit);

  final http.Client _inner;
  final ResponseLimit _limit;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _inner.send(request);
    if (response.contentLength case final length?
        when length > _limit.maxBytes) {
      await response.stream.listen(null).cancel();
      throw responseTooLarge(_limit, url: request.url.toString());
    }
    var received = 0;
    final stream = response.stream.map((chunk) {
      received += chunk.length;
      if (received > _limit.maxBytes) {
        throw responseTooLarge(_limit, url: request.url.toString());
      }
      return chunk;
    });
    return http.StreamedResponse(
      stream,
      response.statusCode,
      contentLength: response.contentLength,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() => _inner.close();
}

/// 錯誤鏈裡的網路大小上限（[DioException] 會把串流的錯誤包在 `error`，
/// 解析錯誤再包一層）：是的話傳回它，不是是 null。
ResourceLimitException? responseLimitOf(Object? error) =>
    responseErrorChain(error).whereType<ResourceLimitException>().firstOrNull;

/// 解析與網路錯誤包住的原始原因。只看錯誤型別，避免把規則引用的字誤當成錯誤。
Iterable<Object> responseErrorChain(Object? error) sync* {
  Object? current = error;
  for (var depth = 0; depth < 6 && current != null; depth++) {
    yield current;
    current = switch (current) {
      DioException(:final error) => error,
      ParsingException(:final originalError) => originalError,
      _ => null,
    };
  }
}
