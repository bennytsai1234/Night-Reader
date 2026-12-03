import 'dart:io';
import 'dart:typed_data';

import 'package:night_reader/core/sync/sync_store.dart';

/// 測試用假同步空間的二進位檔（同步本地書的原檔），記在記憶體裡。假空間
/// `with SyncStoreBlobs implements SyncStore` 就有 `upload`、`download`、
/// `delete`。讀寫檔案用同步的 API：widget 測試的假時鐘裡，非同步的檔案讀寫
/// 要多推好幾輪才跑得完。
mixin SyncStoreBlobs {
  final Map<String, Uint8List> blobs = {};

  /// 檔名 → 讀寫這個檔時丟的錯（模擬某個檔傳不了、整個空間連不上）。
  final Map<String, Object> failingBlobs = {};

  Future<void> upload(String name, String path, {Future<void>? cancel}) async {
    if (failingBlobs[name] case final error?) throw error;
    blobs[name] = File(path).readAsBytesSync();
  }

  Future<bool> download(
    String name,
    String path, {
    required int maxBytes,
    required String tooLarge,
    Future<void>? cancel,
  }) async {
    if (failingBlobs[name] case final error?) throw error;
    final bytes = blobs[name];
    if (bytes == null) return false;
    if (bytes.length > maxBytes) throw SyncStoreException.file(tooLarge);
    File(path).writeAsBytesSync(bytes, flush: true);
    return true;
  }

  Future<void> delete(String name) async {
    if (failingBlobs[name] case final error?) throw error;
    blobs.remove(name);
  }
}
