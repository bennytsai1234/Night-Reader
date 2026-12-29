import 'dart:async';
import 'dart:io';

/// 同步空間裡讀到的一份檔案，與它目前的版本（WebDAV 的 ETag）。
class SyncFile {
  const SyncFile(this.content, {this.version});

  final String content;

  /// 寫回時帶上，檔案在這之間被別台改過就不寫（[SyncConflict]）；同步空間
  /// 不提供版本時是 null，直接寫。
  final String? version;
}

/// 日常同步反覆讀寫的那一份：閱讀進度（`ProgressSync`，ADR 0046）。同步空間
/// 把上次讀到或寫上去的內容留在記憶體，雲端沒變就不再整份下載。其他種類只在
/// 全面同步時讀，可能有幾十 MB，不留。
const String dailySyncFileName = 'progress.json';

/// 同步空間：放同步資料的地方（Google 雲端硬碟或 WebDAV，ADR 0039）。只負責
/// 讀寫檔案，怎麼合併和放在哪裡無關。
abstract interface class SyncStore {
  /// 同一個空間的讀、寫都用這個上限。傳原檔前也先確認下一份清單放得下。
  int get maxDataFileBytes;

  /// 試連一次，連得上、帳號密碼對、資料夾建得起來才正常結束。
  Future<void> check();

  /// 讀一份檔案；還沒有這份時傳回 null。
  Future<SyncFile?> read(String name);

  /// 一份檔案目前的版本（和 [read] 給的 [SyncFile.version] 同一種），不下載
  /// 內容；還沒有這份、或同步空間不提供版本時傳回 null。用來在兩邊都沒變
  /// 時跳過一整種資料。
  Future<String?> version(String name);

  /// 寫一份檔案。[ifVersion] 給了的話，檔案已經不是那個版本就丟
  /// [SyncConflict]；[ifAbsent] 為 true 時檔案已經存在就丟 [SyncConflict]。
  Future<void> write(
    String name,
    String content, {
    String? ifVersion,
    bool ifAbsent = false,
  });

  /// 把 [path] 這個檔上傳成 [name]（同步本地書的原檔），已經有就整個換掉。
  /// 原檔用指紋命名、內容不會變，不比版本。邊讀邊送，不整個讀進記憶體；
  /// [cancel] 完成時斷線、丟 [SyncCancelled]。
  Future<void> upload(String name, String path, {Future<void>? cancel});

  /// 把 [name] 下載到 [path]，邊收邊寫；還沒有這個檔時傳回 false、不建檔。
  /// 收到超過 [maxBytes] 就斷線、丟 [SyncStoreException.file]（原因是
  /// [tooLarge]）；[cancel] 完成時斷線、丟 [SyncCancelled]。沒有完整收完時
  /// 不留下 [path]。
  Future<bool> download(
    String name,
    String path, {
    required int maxBytes,
    required String tooLarge,
    Future<void>? cancel,
  });

  /// 刪掉一個檔；本來就沒有也正常結束。
  Future<void> delete(String name);
}

/// 寫入時檔案已經被別台改過；重讀、再合併一次。
class SyncConflict implements Exception {
  const SyncConflict();
}

/// 同步失敗，[message] 是給使用者看的原因。
class SyncStoreException implements Exception {
  /// 整個同步空間用不了（連不上、授權失效、網址不對）：後面的檔案也一樣會
  /// 失敗，這一輪不必再試。
  const SyncStoreException(this.message) : wholeSpace = true;

  /// 只有這一份檔案失敗（例如雲端對它回 403）：其他檔案照常同步，這一輪
  /// 最後仍算失敗。
  const SyncStoreException.file(this.message) : wholeSpace = false;

  final String message;

  /// 見 [SyncStoreException.new]、[SyncStoreException.file]。
  final bool wholeSpace;

  @override
  String toString() => message;
}

/// 使用者按了取消，正在傳的原檔已經斷線；不算失敗。
class SyncCancelled implements Exception {
  const SyncCancelled();
}

/// 傳原檔時中途斷線的原因，放進斷線的請求，收到斷線的錯誤時照它換成給使用者
/// 看的結果。
enum SyncTransferStop {
  /// 使用者按了取消（[SyncCancelled]）。
  cancelled,

  /// 超過 [syncTransferIdle] 沒有送出或收到任何內容。
  idle,

  /// 收到的超過上限。
  tooLarge,

  /// 確定不讀（404、錯誤狀態）。
  skipped,
}

/// 傳原檔時多久沒有動靜就算逾時。一本可能幾百 MB，行動數據要傳很久，所以
/// 只看兩段內容之間隔多久，不限整段傳完的時間。
const Duration syncTransferIdle = Duration(minutes: 2);

/// 傳原檔時等伺服器回傳標頭的上限（含大檔送完後伺服器合併、寫入的時間）。
const Duration syncTransferResponseTimeout = Duration(minutes: 10);

/// 上傳的原檔：每送一次（含重試）都從頭讀一次（[open]）。
class SyncUploadFile {
  const SyncUploadFile(this.path, {this.idle = syncTransferIdle});

  final String path;

  /// 多久沒有送出下一段就算逾時；測試換成短的。
  final Duration idle;

  /// 開始讀出要送的內容；超過 [idle] 沒有送出下一段（網路停住、送不出去）
  /// 時呼叫 [onIdle]。送完、失敗或斷線後都要 [SyncUploadStream.close]：斷線
  /// 時 HTTP 那頭不一定停止讀，不關的話原檔一直開著。
  SyncUploadStream open(void Function() onIdle) {
    StreamSubscription<List<int>>? source;
    Timer? timer;
    void arm() {
      timer?.cancel();
      timer = Timer(idle, onIdle);
    }

    Future<void> stop() async {
      timer?.cancel();
      final reading = source;
      source = null;
      await reading?.cancel();
    }

    late final StreamController<List<int>> controller;
    controller = StreamController<List<int>>(
      onListen: () {
        arm();
        source = File(path).openRead().listen(
          (chunk) {
            arm();
            controller.add(chunk);
          },
          onError: controller.addError,
          onDone: () {
            timer?.cancel();
            source = null;
            controller.close();
          },
        );
      },
      onPause: () => source?.pause(),
      onResume: () => source?.resume(),
      onCancel: stop,
    );
    return SyncUploadStream._(controller.stream, stop);
  }
}

/// [SyncUploadFile.open] 開出來的一次上傳。
class SyncUploadStream {
  SyncUploadStream._(this.stream, this._close);

  final Stream<List<int>> stream;
  final Future<void> Function() _close;

  /// 停止讀原檔、關檔；送完了也可以呼叫。
  Future<void> close() => _close();
}

/// 把收到的內容寫進 [path]：邊收邊數，超過 [maxBytes] 就呼叫 [tooLarge]（它
/// 斷線並丟出錯誤）。等每一段寫進檔案才收下一段，記憶體裡只留一段。沒收完
/// （超限、斷線、取消）時先關檔再刪掉，不留半個檔。
Future<void> saveSyncDownload(
  Stream<List<int>> stream,
  String path, {
  required int maxBytes,
  required Never Function() tooLarge,
}) async {
  final file = await File(path).open(mode: FileMode.write);
  var complete = false;
  try {
    var received = 0;
    await for (final chunk in stream) {
      received += chunk.length;
      if (received > maxBytes) tooLarge();
      await file.writeFrom(chunk);
    }
    await file.flush();
    complete = true;
  } finally {
    await file.close();
    if (!complete) {
      try {
        await File(path).delete();
      } on FileSystemException {
        // 已經不在了。
      }
    }
  }
}
