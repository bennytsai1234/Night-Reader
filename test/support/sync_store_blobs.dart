import 'package:night_reader/core/sync/sync_base_storage.dart';
import 'package:night_reader/core/sync/sync_kind.dart';
import 'package:night_reader/core/sync/sync_records.dart';

import 'dart:io';
import 'dart:typed_data';

import 'package:night_reader/core/sync/sync_limits.dart';
import 'package:night_reader/core/sync/sync_store.dart';

/// 測試用假同步空間的二進位檔（同步本地書的原檔），記在記憶體裡。假空間
/// `with SyncStoreBlobs implements SyncStore` 就有 `upload`、`download`、
/// `delete`。讀寫檔案用同步的 API：widget 測試的假時鐘裡，非同步的檔案讀寫
/// 要多推好幾輪才跑得完。
mixin SyncStoreBlobs {
  int maxDataFileBytes = SyncLimits.maxDataFileBytes;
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

/// 記在記憶體裡的假同步空間，沒有版本檢查。
class MemorySyncStore with SyncStoreBlobs implements SyncStore {
  final Map<String, String> files = {};

  @override
  Future<void> check() async {}

  @override
  Future<SyncFile?> read(String name) async =>
      files[name] == null ? null : SyncFile(files[name]!);

  @override
  Future<String?> version(String name) async => null;

  @override
  Future<void> write(
    String name,
    String content, {
    String? ifVersion,
    bool ifAbsent = false,
  }) async => files[name] = content;
}

/// 沒有任何資料的「書源」同步項目。
class EmptySourceKind extends SyncKind {
  @override
  String get name => 'sources';

  @override
  Future<Map<String, SyncRecord>> local() async => {};

  @override
  Future<Map<String, SyncRecord>> apply(Map<String, SyncRecord> remote) async =>
      {};
}

/// 上次同步的紀錄放在記憶體，不碰檔案。
class MemorySyncBases extends SyncBaseStorage {
  final Map<String, Map<String, Object?>> files = {};

  @override
  Future<Map<String, Object?>> readJson(String name) async =>
      Map.of(files[name] ?? const {});

  @override
  Future<void> writeJson(String name, Map<String, Object?> json) async =>
      files[name] = Map.of(json);

  @override
  Future<void> clear() async => files.clear();
}
