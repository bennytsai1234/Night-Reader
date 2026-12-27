import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';

Book _book({String? coverUrl, String? customCoverUrl}) => Book(
  bookUrl: 'https://book.example/1',
  origin: 'https://src.example',
  name: '書名',
  author: '作者',
  coverUrl: coverUrl,
  customCoverUrl: customCoverUrl,
);

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cover_storage_test_');
    AppStoragePaths.useRoots((
      documents: root.path,
      support: root.path,
      temporary: root.path,
    ));
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test(
    'downloads through source-aware fetcher and stores local cover',
    () async {
      final seen = <(String, String?)>[];
      final storage = BookCoverStorageService.forTesting(
        fetcher: (url, origin, {book}) async {
          seen.add((url, origin));
          return Uint8List.fromList([1, 2, 3, 4]);
        },
      );
      final book = _book(coverUrl: 'https://cdn.example/cover.jpg');
      await storage.ensureBookCoverStored(book);
      expect(seen, hasLength(1));
      expect(seen.single.$1, 'https://cdn.example/cover.jpg');
      expect(seen.single.$2, 'https://src.example');
      expect(book.coverLocalPath, isNotNull);
      final file = File(book.coverLocalPath!);
      expect(await file.exists(), isTrue);
      expect(await file.readAsBytes(), [1, 2, 3, 4]);
      expect(book.getDisplayCover(), startsWith('local://'));
    },
  );

  test('custom cover takes display priority over source cover', () async {
    final calls = <String>[];
    final storage = BookCoverStorageService.forTesting(
      fetcher: (url, origin, {book}) async {
        calls.add(url);
        return Uint8List.fromList([9]);
      },
    );
    final book = _book(
      coverUrl: 'https://cdn.example/source.jpg',
      customCoverUrl: 'https://cdn.example/custom.jpg',
    );
    await storage.ensureDisplayCoverStored(book);
    expect(calls, ['https://cdn.example/custom.jpg']);
    expect(book.customCoverLocalPath, isNotNull);
    expect(book.coverLocalPath, isNull);
    expect(
      File(book.getDisplayCover()!.replaceFirst('local://', '')).existsSync(),
      isTrue,
    );
  });

  test('failed download leaves local path empty and does not throw', () async {
    final storage = BookCoverStorageService.forTesting(
      fetcher: (url, origin, {book}) async {
        throw StateError('network down');
      },
    );
    final book = _book(coverUrl: 'https://cdn.example/cover.jpg');
    await storage.ensureBookCoverStored(book);
    expect(book.coverLocalPath, isNull);
  });
}
