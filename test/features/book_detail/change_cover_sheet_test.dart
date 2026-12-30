import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:drift/native.dart';
import 'package:file/file.dart' as fs;
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/storage/source_cover_loader.dart';
import 'package:night_reader/core/platform/app_permission_service.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';
import 'package:night_reader/features/book_detail/change_cover_sheet.dart';
import 'package:night_reader/features/book_detail/widgets/cover/cover_grid_item.dart';
import 'package:night_reader/features/book_detail/widgets/cover/cover_manual_input.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/skeleton/painted_when.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/chinese_dictionary.dart';
import '../../support/cover_site.dart';
import '../../support/opener.dart';
import '../../support/picture_bytes.dart';
import '../../support/settle_io.dart';
import '../comic_reader/comic_test_pages.dart' show tinyGif;

const _source = 'https://cover.example';

/// 保留上次取回的檔案，重開面板只在沒有快取時再向 [CoverSite] 索取。
class _PreviewSite extends CoverSite {
  _PreviewSite(super.dir);

  final files = <String, FileInfo>{};
  final removed = <String>[];
  void Function(FileInfo)? beforeCheck;
  Future<void>? waitToRemove;

  @override
  Future<fs.File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) async {
    if (files[url] case final cached?) return cached.file;
    final file = await super.getSingleFile(url);
    files[url] = FileInfo(file, FileSource.Cache, DateTime(2100), url);
    return file;
  }

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async {
    if (files[key] case final cached?) {
      beforeCheck?.call(cached);
      return files[key];
    }
    final file = await super.getFileFromCache(key);
    if (file != null) files[key] = file;
    return file;
  }

  @override
  Future<void> removeFile(String key) async {
    removed.add(key);
    await waitToRemove;
    files.remove(key)?.file.deleteSync();
  }
}

/// 使用者拒絕過相簿權限的 iPhone。
class _DeniedGateway implements AppPermissionGateway {
  var settingsOpened = 0;

  @override
  Future<AppPermissionState> status(AppPermissionTarget target) async =>
      AppPermissionState.permanentlyDenied;

  @override
  Future<AppPermissionState> request(AppPermissionTarget target) async =>
      AppPermissionState.permanentlyDenied;

  @override
  Future<bool> openSystemSettings() async {
    settingsOpened++;
    return true;
  }
}

/// 記下換成哪張封面、是哪個書源給的。
class _Detail extends ChangeNotifier implements BookDetailProvider {
  final picked = <(String, String?)>[];
  Uint8List? pickedImage;

  @override
  Future<BookDetailOperationResult> updateCover(
    String url, {
    String? origin,
    Uint8List? displayed,
  }) async {
    pickedImage = displayed;
    picked.add((url, origin));
    return BookDetailOperationResult.success('封面已更新');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 等面板滑入播完、存過的封面讀完，「正在載入封面…」消失。
Future<void> coversLoaded(WidgetTester tester) async {
  await tester.runAsync(() async {
    while (find.text('正在載入封面…').evaluate().isNotEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump(const Duration(milliseconds: 16));
    }
  });
}

void main() {
  late AppDatabase db;

  const cover = (url: '$_source/cover.jpg', origin: _source);
  late Directory dir;
  late _PreviewSite site;
  late Uint8List png;

  setUpAll(() async {
    loadChineseDictionary();
    png = await solidPng(3, 4);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final sourceDao = BookSourceDao(db);
    GetIt.instance
      ..registerSingleton<BookSourceDao>(sourceDao)
      ..registerSingleton<SearchBookDao>(SearchBookDao(db));
    await sourceDao.upsert(CoverSite.source(_source)..bookSourceName = '封面站');
    BookCoverWidget.forgetFailedCovers();
    SourceCoverLoader.clearSourcesForTest();
    imageCache
      ..clear()
      ..clearLiveImages();
    dir = Directory.systemTemp.createTempSync('nr_cover_preview_');
    CachedNetworkImageProvider.defaultCacheManager = site = _PreviewSite(dir)
      ..images[cover] = png;
    await SearchBookDao(db).upsert(
      SearchBook(
        bookUrl: '$_source/book',
        name: '甲書',
        author: '乙作者',
        coverUrl: '$_source/cover.jpg',
        origin: _source,
        originName: '封面站',
      ),
    );
  });

  tearDown(() async {
    dir.deleteSync(recursive: true);
    await db.close();
    await GetIt.instance.reset();
  });

  testWidgets('手動填封面網址後按關閉先問，取消保留網址，改回空白可直接離開', (tester) async {
    await pumpOpener(
      tester,
      (context) => AppBottomSheet.showCustom<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => const ChangeCoverSheet(bookName: '甲書', author: '乙作者'),
      ),
      label: '選封面',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('選封面'));
    await tester.pump();
    await coversLoaded(tester);
    await tester.pumpAndSettle();
    const url = 'https://cover.example/typing';
    await tester.enterText(find.byType(TextField), url);
    await tester.pump();
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.text('放棄這次的修改？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text(url), findsOneWidget);
    await tester.enterText(find.byType(TextField), '');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(ChangeCoverSheet), findsNothing);
    expect(find.text('放棄這次的修改？'), findsNothing);
  });

  testWidgets('相簿權限被拒時提示附「去設定」，按了打開系統設定', (tester) async {
    final gateway = _DeniedGateway();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: ChangeCoverSheet(
            bookName: '甲書',
            author: '乙作者',
            permissionService: AppPermissionService(
              gateway: gateway,
              isAndroid: () => false,
              isIOS: () => true,
            ),
          ),
        ),
      ),
    );
    await coversLoaded(tester);
    await tester.tap(find.byTooltip('從相簿選取'));
    await tester.pumpAndSettle();
    expect(find.text('沒有相簿權限，不能選圖片'), findsOneWidget);
    await tester.tap(find.text('去設定'));
    await tester.pumpAndSettle();
    expect(gateway.settingsOpened, 1);
  });

  testWidgets('存過的封面排進來、套用封面時，已經在的那幾格不重建', (tester) async {
    final detail = _Detail();
    addTearDown(detail.dispose);
    var rebuilt = 0;
    var built = <Element>{};
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    void watch() {
      rebuilt = 0;
      built = tester.allElements.toSet();
      debugOnRebuildDirtyWidget = (element, _) {
        if (!built.add(element) && element.widget is CoverGridItem) rebuilt++;
      };
    }

    await tester.pumpWidget(
      ChangeNotifierProvider<BookDetailProvider>.value(
        value: detail,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const Scaffold(
            body: ChangeCoverSheet(bookName: '甲書', author: '乙作者'),
          ),
        ),
      ),
    );
    expect(find.byType(CoverGridItem), findsOneWidget);
    watch();
    await coversLoaded(tester);
    expect(find.byType(CoverGridItem), findsNWidgets(2));
    expect(rebuilt, 0);

    await settleIo(tester);
    await tester.pumpAndSettle();
    watch();
    await tester.tap(find.byType(CoverGridItem).first);
    await pumpUntil(tester, () => detail.picked.isNotEmpty, what: '套用封面');
    debugOnRebuildDirtyWidget = null;
    expect(detail.picked, [('', null)]);
    expect(rebuilt, 0);
    await settleIo(tester);
    await tester.pumpAndSettle();
  });

  testWidgets('面板還在畫面外的那一格只建頁首，露出來時整塊都在', (tester) async {
    await pumpOpener(
      tester,
      (context) => AppBottomSheet.showCustom<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => const ChangeCoverSheet(bookName: '甲書', author: '乙作者'),
      ),
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    final sheet = find.byType(ChangeCoverSheet);
    final bottom = tester.getBottomLeft(find.byType(Navigator).first).dy;
    expect(tester.getTopLeft(sheet).dy, greaterThanOrEqualTo(bottom));
    expect(find.text('更換封面'), findsOneWidget);
    expect(find.byType(CoverManualInput), findsNothing);
    final size = tester.getSize(sheet);

    await tester.pump();
    expect(find.byType(CoverManualInput), findsOneWidget);
    expect(find.byType(CoverGridItem), findsOneWidget);
    expect(tester.getSize(sheet), size);
    await coversLoaded(tester);
    await tester.pumpAndSettle();
  });

  testWidgets('一次讀到很多張存過的封面：分幾幀建，建完才一起露出來', (tester) async {
    tester.view
      ..physicalSize = const Size(400, 850)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (var i = 0; i < 11; i++) {
      final origin = 'https://cover$i.example';
      await BookSourceDao(db).upsert(CoverSite.source(origin));
      await SearchBookDao(db).upsert(
        SearchBook(
          bookUrl: '$origin/book',
          name: '甲書',
          author: '乙作者',
          coverUrl: '$origin/cover.jpg',
          origin: origin,
          originName: '封面站$i',
        ),
      );
    }
    final detail = _Detail();
    addTearDown(detail.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<BookDetailProvider>.value(
        value: detail,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const Scaffold(
            body: ChangeCoverSheet(bookName: '甲書', author: '乙作者'),
          ),
        ),
      ),
    );
    int built() => find.byType(CoverGridItem).evaluate().length;
    int painted() => find
        .ancestor(
          of: find.byType(CoverGridItem),
          matching: find.byType(PaintedWhen),
        )
        .evaluate()
        .where((tile) => (tile.widget as PaintedWhen).shown)
        .length;
    expect((built(), painted()), (1, 1));

    final counts = [(built(), painted())];
    await tester.runAsync(() async {
      while (find.text('正在載入封面…').evaluate().isNotEmpty ||
          counts.last.$1 > counts.last.$2) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump(const Duration(milliseconds: 16));
        counts.add((built(), painted()));
      }
    });
    final (whole, shown) = counts.last;
    expect(whole, greaterThan(6), reason: '畫面放得下的一次建完要建好幾張');
    expect(shown, whole);
    expect(counts.map((count) => count.$2).toSet(), {1, whole});
    for (var i = 1; i < counts.length; i++) {
      expect(counts[i].$1 - counts[i - 1].$1, lessThanOrEqualTo(3));
    }
    await settleIo(tester);
    await tester.pumpAndSettle();
  });

  Future<void> showSheet(WidgetTester tester, _Detail detail) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      ChangeNotifierProvider<BookDetailProvider>.value(
        value: detail,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const Scaffold(
            body: ChangeCoverSheet(bookName: '甲書', author: '乙作者'),
          ),
        ),
      ),
    );
    await coversLoaded(tester);
  }

  Future<Finder> open(
    WidgetTester tester,
    _Detail detail,
    String label, {
    bool failed = false,
  }) async {
    await showSheet(tester, detail);
    if (label != '恢復預設') {
      // 要等到圖或失敗後的預設圖真的出現，不能在還是載入骨架時點。
      final picture = failed
          ? find.byType(DefaultBookCover)
          : find.byWidgetPredicate((w) => w is RawImage && w.image != null);
      await pumpUntil(
        tester,
        () => picture.evaluate().isNotEmpty,
        what: failed ? '失敗後的預設圖' : '候選封面畫出來',
      );
      expect(picture, findsOneWidget);
    }
    await settleIo(tester);
    await tester.pumpAndSettle();
    return find.ancestor(
      of: find.text(label),
      matching: find.byType(CoverGridItem),
    );
  }

  Future<void> choose(
    WidgetTester tester,
    _Detail detail,
    String label, {
    bool failed = false,
  }) async {
    final tile = await open(tester, detail, label, failed: failed);
    // 顯示後來源離線、磁碟快取被清掉，仍要能存下剛才選的那一張。
    site.images.clear();
    for (final file in dir.listSync().whereType<File>()) {
      file.deleteSync();
    }
    final before = detail.picked.length;
    await tester.tap(tile);
    await pumpUntil(
      tester,
      () => failed
          ? find.text('這張封面無法顯示，請換一張').evaluate().isNotEmpty
          : detail.picked.length > before,
      what: failed ? '封面無法顯示的說明' : '選好的封面存下',
    );
    await tester.pumpAndSettle();
  }

  testWidgets('一般圖片回傳登入頁，留在同一格不重抓，重開面板才抓回可選的原圖', (tester) async {
    await tester.runAsync(
      () => db.bookSourceDao.upsert(CoverSite.source(_source)..header = null),
    );
    final detail = _Detail();
    addTearDown(detail.dispose);
    final plain = (url: cover.url, origin: '');
    site.images[plain] = Uint8List.fromList('<html>login</html>'.codeUnits);
    final tile = await open(tester, detail, '封面站', failed: true);
    site.images[plain] = png;
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text(BookDetailProvider.coverUnavailable), findsOneWidget);
    expect(detail.picked, isEmpty);
    await tester.pump(const Duration(seconds: 6));
    expect(site.asked, [plain]);

    await choose(tester, detail, '封面站');
    expect(site.removed, [cover.url]);
    expect(site.asked, [plain, plain]);
    expect(detail.picked, [(cover.url, cover.origin)]);
    expect(detail.pickedImage, png);
  });

  testWidgets('只有圖片開頭的舊快取，預覽失敗只移除給圖書源的那一份', (tester) async {
    final detail = _Detail();
    addTearDown(detail.dispose);
    final other = SourceCoverLoader.sourceKey(
      'https://other.example',
      cover.url,
    );
    site.images[(url: cover.url, origin: 'https://other.example')] = png;
    final kept = (await site.getFileFromCache(other))!.file;
    site.images[cover] = Uint8List.sublistView(png, 0, 33);
    await open(tester, detail, '封面站', failed: true);
    expect(site.removed, [
      SourceCoverLoader.sourceKey(cover.origin, cover.url),
    ]);
    expect(kept.readAsBytesSync(), png);
    site.images[cover] = png;
    await choose(tester, detail, '封面站');
    expect(detail.pickedImage, png);
  });

  testWidgets('檔頭完整但第一幀已壞，清完壞檔才顯示失敗，立即重開可選', (tester) async {
    final detail = _Detail();
    addTearDown(detail.dispose);
    // 保留 GIF 檔頭與尺寸，破壞第一幀的 LZW 碼長。
    site.images[cover] = tinyGif(20, 30)..[37] = 0xff;
    final release = Completer<void>();
    site.waitToRemove = release.future;
    try {
      await showSheet(tester, detail);
      await pumpUntil(tester, () => site.removed.isNotEmpty, what: '壞掉的快取移除');
      expect(site.removed, [
        SourceCoverLoader.sourceKey(cover.origin, cover.url),
      ]);
      await tester.pumpAndSettle();
      expect(find.byType(DefaultBookCover), findsNothing);
    } finally {
      release.complete();
    }
    await tester.pumpAndSettle();
    expect(find.byType(DefaultBookCover), findsOneWidget);
    site.images[cover] = png;
    await choose(tester, detail, '封面站');
    expect(detail.pickedImage, png);
  });

  testWidgets('解圖失敗時同一位置已換成新圖，保留新檔且重開面板可選', (tester) async {
    final detail = _Detail();
    addTearDown(detail.dispose);
    site.images[cover] = Uint8List.fromList('<html>login</html>'.codeUnits);
    site.beforeCheck = (cached) => cached.file.writeAsBytesSync(png);
    await open(tester, detail, '封面站', failed: true);
    site.beforeCheck = null;
    expect(site.removed, isEmpty);
    expect(site.files.values.single.file.readAsBytesSync(), png);
    await choose(tester, detail, '封面站');
    expect(detail.pickedImage, png);
    expect(site.asked, [cover]);
  });

  testWidgets('暫時連不上不刪檔，重開面板可再取圖', (tester) async {
    final detail = _Detail();
    addTearDown(detail.dispose);
    site.images.clear();
    await open(tester, detail, '封面站', failed: true);
    expect(site.removed, isEmpty);
    site.images[cover] = png;
    await choose(tester, detail, '封面站');
    expect(site.asked, [cover, cover]);
    expect(detail.pickedImage, png);
  });

  testWidgets('原圖超出解碼上限，預覽失敗仍保留原檔', (tester) async {
    final detail = _Detail();
    addTearDown(detail.dispose);
    final oversized = tinyGif(8000, 5000);
    site.images[cover] = oversized;
    await open(tester, detail, '封面站', failed: true);
    expect(site.removed, isEmpty);
    expect(site.files.values.single.file.readAsBytesSync(), oversized);
  });

  testWidgets('選封面沿用已顯示的原圖和書源，恢復預設沒有書源', (tester) async {
    final detail = _Detail();
    addTearDown(detail.dispose);
    await choose(tester, detail, '封面站');
    expect(detail.pickedImage, png);
    expect(site.asked, [cover]);
    await choose(tester, detail, '恢復預設');
    expect(detail.picked, [('$_source/cover.jpg', _source), ('', null)]);
    expect(detail.pickedImage, isNull);
  });

  testWidgets('候選動圖放不進格子，點擊有提示且可繼續選圖', (tester) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final detail = _Detail();
    addTearDown(detail.dispose);
    site.images[cover] = tinyGif(900, 1200, frames: 2);
    await choose(tester, detail, '封面站', failed: true);
    expect(site.removed, isEmpty);
    expect(detail.picked, isEmpty);
    expect(find.text(BookDetailProvider.coverUnavailable), findsOneWidget);
    expect(find.byType(ChangeCoverSheet), findsOneWidget);
  });

  testWidgets('候選載入失敗，點預設圖只說明原因，不套用也不關面板', (tester) async {
    final detail = _Detail();
    addTearDown(detail.dispose);
    site.images[cover] = Uint8List.fromList('<html>sign in</html>'.codeUnits);
    await choose(tester, detail, '封面站', failed: true);
    expect(detail.picked, isEmpty);
    expect(find.byType(ChangeCoverSheet), findsOneWidget);
    expect(find.text('這張封面無法顯示，請換一張'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  // 整區載入用骨架、不放置中轉圈；封面載入中鋪骨架底色、到了淡入
  //
  testWidgets('換封面面板先畫格子，候選封面照共用封面元件載入，都不轉圈', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const Scaffold(
          body: ChangeCoverSheet(bookName: '甲書', author: '乙作者'),
        ),
      ),
    );

    // 還在讀存過的封面：第一格「恢復預設」已經在。
    expect(find.text('正在載入封面…'), findsOneWidget);
    expect(find.text('恢復預設'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await coversLoaded(tester);
    await tester.pump();

    expect(find.text('封面站'), findsOneWidget);
    expect(find.byType(BookCoverWidget), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });
}
