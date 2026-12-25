import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_backups.dart';

/// 寫到一半就斷掉的檔（夜讀被系統收掉、空間滿了）：留下半份內容。
class _CutOffFile implements File {
  _CutOffFile(this._file);
  final File _file;

  @override
  String get path => _file.path;

  @override
  Future<bool> exists() => _file.exists();

  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _file.readAsString(encoding: encoding);

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    await _file.writeAsString(contents.substring(0, contents.length ~/ 2));
    throw const FileSystemException('寫到一半斷了');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 第一次讀檔讀得很慢，內容是開始讀的那一刻的。
class _SlowRead implements File {
  _SlowRead(this._file);
  final File _file;

  @override
  Future<bool> exists() => _file.exists();

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async {
    final content = await _file.readAsString(encoding: encoding);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return content;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _SlowFirstRead extends IOOverrides {
  bool _first = true;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    if (!_first) return file;
    _first = false;
    return _SlowRead(file);
  }
}

final class _CutOffWrites extends IOOverrides {
  @override
  File createFile(String path) => _CutOffFile(super.createFile(path));
}

void main() {
  setUp(() async {
    final file = await AiRepairBackups.file();
    if (file.existsSync()) file.deleteSync();
  });

  test('a save cut off midway keeps the versions saved before it', () async {
    await AiRepairBackups().put('https://a.example', {'bookSourceName': '甲'});

    await IOOverrides.runWithIOOverrides(
      () => expectLater(
        AiRepairBackups().put('https://b.example', {'bookSourceName': '乙'}),
        throwsA(isA<FileSystemException>()),
      ),
      _CutOffWrites(),
    );

    // 重開 App：讀檔，不靠記憶體裡那份。
    final reopened = AiRepairBackups();
    expect(await reopened.get('https://a.example'), {'bookSourceName': '甲'});
  });

  test('讀到一半時存進來的改前版本，不會被讀到的舊內容蓋掉', () async {
    await AiRepairBackups().put('https://a.example', {'bookSourceName': '甲'});

    await IOOverrides.runWithIOOverrides(() async {
      final backups = AiRepairBackups();
      final reading = backups.get('https://a.example');
      await backups.put('https://b.example', {'bookSourceName': '乙'});
      await reading;
      expect(await backups.get('https://b.example'), {'bookSourceName': '乙'});
      await backups.put('https://c.example', {'bookSourceName': '丙'});
    }, _SlowFirstRead());

    expect(await AiRepairBackups().urls(), {
      'https://a.example',
      'https://b.example',
      'https://c.example',
    });
  });
}
