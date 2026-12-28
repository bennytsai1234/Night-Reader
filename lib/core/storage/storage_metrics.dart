import 'dart:io';

import 'package:night_reader/core/diagnostics/app_log_service.dart';

class StorageMetrics {
  static Future<int> directorySize(
    Directory dir, {
    void Function(File file, int bytes)? onFile,
  }) async {
    var totalSize = 0;
    try {
      if (await FileSystemEntity.type(dir.path, followLinks: false) ==
          FileSystemEntityType.directory) {
        await for (final entity in dir.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is File) {
            final bytes = await entity.length();
            totalSize += bytes;
            onFile?.call(entity, bytes);
          }
        }
      }
    } catch (error) {
      AppLog.e(
        'Error calculating dir size for ${dir.path}: $error',
        error: error,
      );
    }
    return totalSize;
  }
}
