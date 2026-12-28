import 'dart:io';

import 'package:night_reader/core/diagnostics/app_log_service.dart';

class StorageMetrics {
  static Future<int> directorySize(Directory dir) async {
    var totalSize = 0;
    try {
      if (await FileSystemEntity.type(dir.path, followLinks: false) ==
          FileSystemEntityType.directory) {
        await for (final entity in dir.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is File) {
            totalSize += await entity.length();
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
