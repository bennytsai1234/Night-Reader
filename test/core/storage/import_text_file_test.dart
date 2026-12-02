import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/storage/import_text_file.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('import_text_file'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('上限內的檔照常讀出來', () async {
    final file = File('${dir.path}/a.json')..writeAsStringSync('[{"a":1}]');
    expect(await readImportTextFile(file.path, maxBytes: 16), '[{"a":1}]');
  });

  test('超過上限的檔不讀，原因寫給讀者看', () async {
    final file = File('${dir.path}/b.json')..writeAsStringSync('x' * 17);
    await expectLater(
      readImportTextFile(file.path, maxBytes: 16),
      throwsA(
        isA<ImportFileTooLargeException>().having(
          userErrorReason,
          '原因',
          '檔案太大（超過 64 MiB），沒有匯入',
        ),
      ),
    );
  });
}
