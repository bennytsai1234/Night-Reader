import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';

import 'shelf_fakes.dart';

/// 畫面上（或 [within] 裡）每一張預設封面實際畫出來的天空顏色（右上角內側
/// 一點），鍵是書的網址。全透明、還沒畫過的不算。
Future<Map<String, int>> coverColors(
  WidgetTester tester, {
  Finder? within,
}) async {
  final colors = <String, int>{};
  final covers = find.byType(DefaultBookCover);
  for (final element
      in (within == null
              ? covers
              : find.descendant(of: within, matching: covers))
          .evaluate()) {
    final cover = element.renderObject! as RenderBox;
    RenderObject boundary = cover;
    while (!boundary.isRepaintBoundary) {
      boundary = boundary.parent!;
    }
    final point = MatrixUtils.transformPoint(
      cover.getTransformTo(boundary),
      Offset(cover.size.width * 0.9, cover.size.height * 0.1),
    );
    // ignore: invalid_use_of_protected_member
    final layer = boundary.layer as OffsetLayer?;
    if (layer == null) continue;
    final bounds = boundary.paintBounds;
    await tester.runAsync(() async {
      final image = await layer.toImage(bounds);
      final Uint32List pixels = (await image.toByteData())!.buffer
          .asUint32List();
      final x = (point.dx - bounds.left).floor();
      final y = (point.dy - bounds.top).floor();
      colors[(element.widget as DefaultBookCover).bookUrl!] =
          pixels[y * image.width + x];
      image.dispose();
    });
  }
  return colors;
}

/// 書架上的預設封面，和關掉書架重新打開時畫的顏色一樣。
Future<void> expectFreshCoverColors(
  WidgetTester tester,
  BookshelfProvider provider, {
  String? reason,
}) async {
  final shown = await coverColors(tester);
  expect(shown.values.toSet(), hasLength(shown.length), reason: '每本顏色不同');
  await tester.pumpWidget(const SizedBox.shrink());
  await pumpBookshelf(tester, provider);
  expect(shown, await coverColors(tester), reason: reason);
}
