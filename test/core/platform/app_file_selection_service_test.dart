import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/platform/app_file_selection_service.dart';

void main() {
  test('匯入字型可選集合與大小寫副檔名，拒絕非字型，取消不提示錯誤', () async {
    String? path;
    final service = AppFileSelectionService(
      picker:
          ({
            required FileType type,
            required List<String> allowedExtensions,
            required bool allowMultiple,
          }) async {
            expect(allowMultiple, isFalse);
            expect(type, FileType.any);
            expect(allowedExtensions, isEmpty);
            if (path == null) return null;
            return FilePickerResult([
              PlatformFile(path: path, name: path, size: 1),
            ]);
          },
    );
    expect(await service.pickFontPath(), isNull);
    for (final extension in ['ttf', 'OtF', 'TTC', 'otc']) {
      path = '/字型/試讀.$extension';
      expect(await service.pickFontPath(), path);
    }
    path = '/字型/試讀.ttf.zip';
    await expectLater(service.pickFontPath(), throwsFormatException);
  });

  test('本地書一次可以選好幾個檔，只留認得的副檔名，被篩掉的檔名也交回', () async {
    var multiple = false;
    final service = AppFileSelectionService(
      picker:
          ({
            required FileType type,
            required List<String> allowedExtensions,
            required bool allowMultiple,
          }) async {
            multiple = allowMultiple;
            return FilePickerResult([
              PlatformFile(path: r'C:\書\甲.txt', name: '甲.txt', size: 1),
              PlatformFile(path: r'C:\書\乙.epub', name: '乙.epub', size: 1),
              PlatformFile(path: r'C:\書\圖.jpg', name: '圖.jpg', size: 1),
              PlatformFile(name: '雲端.txt', size: 1),
            ]);
          },
    );

    final picked = await service.pickLocalBookPaths();
    expect(picked.paths, [r'C:\書\甲.txt', r'C:\書\乙.epub']);
    expect(picked.rejected, ['圖', '雲端']);
    expect(multiple, isTrue, reason: '選檔器要打開多選');
  });

  test('取消選檔時是空的清單', () async {
    final service = AppFileSelectionService(
      picker: ({
        required FileType type,
        required List<String> allowedExtensions,
        required bool allowMultiple,
      }) async => null,
    );

    final picked = await service.pickLocalBookPaths();
    expect(picked.paths, isEmpty);
    expect(picked.rejected, isEmpty);
  });
}
