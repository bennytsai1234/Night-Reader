import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/book_detail/widgets/book_cover_ambience.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';

import '../comic_reader/comic_test_pages.dart';
import '../../support/real_work.dart';

void main() {
  late Directory dir;
  late File from, copy;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('night_reader_ambience_');
    from = File('${dir.path}/source.png')
      ..writeAsBytesSync(stripedPng(100, 140, 0x112233, 0x445566));
    copy = from.copySync('${dir.path}/copy.png');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Widget page(File? file, {String book = 'b'}) => MaterialApp(
    home: BookCoverAmbience(
      bookName: '書',
      bookUrl: book,
      coverUrl: file == null ? null : 'local://${file.path}',
    ),
  );

  Future<void> load(WidgetTester tester) async {
    await waitForRealWork(
      tester,
      noPendingImages,
      limit: const Duration(seconds: 2),
    );
    await tester.pump();
    await tester.pump(AppMotion.fade);
  }

  RawImage image(WidgetTester tester) =>
      tester.widget<RawImage>(find.byType(RawImage));
  double opacity(WidgetTester tester) => tester
      .widget<FadeTransition>(
        find
            .ancestor(
              of: find.byType(RawImage),
              matching: find.byType(FadeTransition),
            )
            .first,
      )
      .opacity
      .value;

  for (final cached in [false, true]) {
    testWidgets('同書換成本機副本，背景保持可見（首圖在快取：$cached）', (tester) async {
      if (cached) {
        await tester.pumpWidget(page(from));
        await load(tester);
        await tester.pumpWidget(const SizedBox());
      }
      await tester.pumpWidget(page(from));
      if (cached) {
        expect(image(tester).image, isNotNull);
        expect(opacity(tester), 1);
      } else {
        expect(opacity(tester), 0);
        await load(tester);
      }
      final old = image(tester).image!;
      await tester.pumpWidget(page(copy));
      await tester.pump(const Duration(milliseconds: 100));
      expect(image(tester).image, same(old));
      expect(opacity(tester), 1);
      await load(tester);
      expect(image(tester).image, isNotNull);
      expect(image(tester).image, isNot(same(old)));
      expect(opacity(tester), 1);
    });
  }

  testWidgets('換書、改用預設封面或載入失敗後不把舊圖當成新背景', (tester) async {
    await tester.pumpWidget(page(from));
    await load(tester);
    await tester.pumpWidget(page(copy, book: 'b2'));
    expect(image(tester).image, isNull);
    expect(opacity(tester), 0);
    await load(tester);
    expect(image(tester).image, isNotNull);
    await tester.pumpWidget(page(null, book: 'b2'));
    expect(find.byType(DefaultBookCover), findsOneWidget);
    await tester.pumpWidget(page(File('${dir.path}/missing.png'), book: 'b2'));
    expect(opacity(tester), 0);
    await load(tester);
    expect(find.byType(DefaultBookCover), findsOneWidget);
  });
}
