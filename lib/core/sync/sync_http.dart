import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'sync_store.dart';

/// 讀一份同步資料檔的串流：先看 Content-Length，沒有或還不夠時邊收邊
/// 計數，超過 [limit] 就停止下載。超限丟 [SyncStoreException.file]，只算
/// 這一份失敗；連線斷掉的錯誤由 [failure] 換成給使用者看的原因。
Future<Uint8List> readLimited(
  Response<ResponseBody> response,
  int limit,
  String tooLarge, {
  required Exception Function(DioException error) failure,
}) async {
  if (declaredLength(response) > limit) {
    stopTransfer(response, SyncTransferStop.tooLarge);
    throw SyncStoreException.file(tooLarge);
  }
  final builder = BytesBuilder(copy: false);
  var received = 0;
  try {
    await for (final chunk
        in response.data?.stream ?? const Stream<Uint8List>.empty()) {
      received += chunk.length;
      if (received > limit) {
        stopTransfer(response, SyncTransferStop.tooLarge);
        throw SyncStoreException.file(tooLarge);
      }
      builder.add(chunk);
    }
  } on DioException catch (error) {
    throw failure(error);
  }
  return builder.takeBytes();
}

/// 伺服器說的內容長度；沒說是 -1。
int declaredLength(Response<ResponseBody> response) =>
    int.tryParse(response.headers.value(Headers.contentLengthHeader) ?? '') ??
    -1;

/// 停止還在收的這一份；超限或確定不讀（404、錯誤狀態）時呼叫。
void stopTransfer(Response<ResponseBody> response, SyncTransferStop why) =>
    response.requestOptions.cancelToken?.cancel(why);

/// 一份請求自己的斷線開關：[cancel] 完成（使用者按了取消）時斷線。
CancelToken transferToken(Future<void>? cancel) {
  final token = CancelToken();
  cancel?.then((_) => token.cancel(SyncTransferStop.cancelled));
  return token;
}
