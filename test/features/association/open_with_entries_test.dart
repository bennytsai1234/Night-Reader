import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_link_service.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/features/association/association_handler_service.dart';
import 'package:night_reader/features/association/shared_text.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:provider/provider.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import '../../support/app_harness.dart';

const _comicSource =
    '[{"bookSourceGroup":"漫画书源","bookSourceName":"🌟示范漫画站",'
    '"bookSourceType":2,"bookSourceUrl":"https:\\/\\/www.demo-comic.test",'
    '"enabled":true}]';

/// 詳情抓得到，書名固定叫「夜航」。
class _Details extends BookSourceService {
  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async => book.copyWith(name: '夜航', author: '某人');
}

/// 本地書匯入只記下路徑，不真的解析檔案。
class _FakeShelf extends Fake implements BookshelfProvider {
  final imported = <String>[];

  /// 匯入時丟出的錯。
  Object? failure;

  @override
  Future<bool> importLocalBookPath(
    String path, {
    Future<bool> Function(Book existing)? askUpdate,
  }) async {
    imported.add(path);
    if (failure case final error?) throw error;
    return true;
  }

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}

  @override
  void dispose() {}
}

void main() {
  group('分享的文字要搜尋什麼', () {
    test('去頭尾空白、只取第一行', () {
      expect(sharedSearchQuery('  \n 夜航 某人 \n第二行'), '夜航 某人');
    });

    test('空白與只有換行的不搜尋', () {
      expect(sharedSearchQuery('   \n\t\n  '), isNull);
      expect(sharedSearchQuery(''), isNull);
    });

    test('超過 100 個字截斷，emoji 不切開', () {
      expect(sharedSearchQuery('字' * 120), '字' * 100);
      final emoji = sharedSearchQuery('😀' * 120)!;
      expect(emoji.characters.length, 100);
      expect(emoji, '😀' * 100);
    });
  });

  group('外面把文字交給夜讀', () {
    final service = AssociationHandlerService();
    final searched = <String>[];

    setUp(() {
      searched.clear();
      service.showSearch = (_, query) async => searched.add(query);
    });

    tearDown(() {
      service.dispose();
      service.showSearch = (_, _) async {};
    });

    Future<BuildContext> pumpHost(WidgetTester tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (c) {
                context = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      return context;
    }

    /// app_links 的連結串流在測試裡沒有原生端；只讓 listen 成功、不送連結。
    void mockAppLinksEvents() {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMessageHandler(
        'com.llfbandit.app_links/events',
        (message) async =>
            const StandardMethodCodec().encodeSuccessEnvelope(null),
      );
      addTearDown(
        () => messenger.setMockMessageHandler(
          'com.llfbandit.app_links/events',
          null,
        ),
      );
    }

    Future<void> waitForSearch(WidgetTester tester) async {
      await tester.runAsync(() async {
        for (var i = 0; i < 100 && searched.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pump();
    }

    testWidgets('分享的書名帶進搜尋：熱啟動（串流）', (tester) async {
      mockAppLinksEvents();
      final media = StreamController<List<SharedMediaFile>>.broadcast();
      addTearDown(media.close);
      ReceiveSharingIntent.setMockValues(
        initialMedia: const [],
        mediaStream: media.stream,
      );
      final context = await pumpHost(tester);
      service.init(context);

      media.add([
        SharedMediaFile(
          path: '  夜航 某人\n第二行',
          type: SharedMediaType.text,
          mimeType: 'text/plain',
        ),
      ]);
      await waitForSearch(tester);

      expect(searched, ['夜航 某人']);
    });

    testWidgets('分享的書名帶進搜尋：冷啟動（開 App 時就收到）', (tester) async {
      mockAppLinksEvents();
      ReceiveSharingIntent.setMockValues(
        initialMedia: [
          SharedMediaFile(
            path: '${'字' * 120}\n第二行',
            type: SharedMediaType.text,
            mimeType: 'text/plain',
          ),
        ],
        mediaStream: const Stream<List<SharedMediaFile>>.empty(),
      );

      final context = await pumpHost(tester);
      service.init(context);
      await waitForSearch(tester);

      expect(searched, ['字' * 100]);
    });

    testWidgets('冷啟動的分享等進場結束才推頁，重複 init 不重複', (tester) async {
      mockAppLinksEvents();
      final launch = Completer<void>();
      ReceiveSharingIntent.setMockValues(
        initialMedia: [
          SharedMediaFile(
            path: '夜航',
            type: SharedMediaType.text,
            mimeType: 'text/plain',
          ),
        ],
        mediaStream: const Stream<List<SharedMediaFile>>.empty(),
      );

      final context = await pumpHost(tester);
      service.init(context, launchSettled: launch.future);
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(searched, isEmpty, reason: '進場還沒結束');

      launch.complete();
      await waitForSearch(tester);
      expect(searched, ['夜航']);

      // 同一頁再 init 一次（外層重建、回到前景）：不重訂閱、不重處理。
      service.init(context, launchSettled: launch.future);
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(searched, ['夜航']);
    });

    testWidgets('選字選單（PROCESS_TEXT）一定帶進搜尋，選到網址也一樣', (tester) async {
      final context = await pumpHost(tester);
      await service.handleSharedMedia(context, [
        SharedMediaFile(
          path: 'https://example.com/book/1',
          type: SharedMediaType.text,
          mimeType: processTextMimeType,
        ),
      ]);
      await tester.pump();

      expect(searched, ['https://example.com/book/1']);
    });

    testWidgets('分享的文字是書源時照舊開匯入，不進搜尋', (tester) async {
      final context = await pumpHost(tester);
      await tester.runAsync(
        () => service.handleSharedMedia(context, [
          SharedMediaFile(
            path: _comicSource,
            type: SharedMediaType.text,
            mimeType: 'text/plain',
          ),
        ]),
      );
      await tester.pumpAndSettle();

      expect(searched, isEmpty);
      expect(find.text('匯入書源？'), findsOneWidget);
    });

    testWidgets('空白的分享文字不開搜尋頁', (tester) async {
      final context = await pumpHost(tester);
      await tester.runAsync(
        () => service.handleSharedMedia(context, [
          SharedMediaFile(
            path: '   \n\t',
            type: SharedMediaType.text,
            mimeType: 'text/plain',
          ),
        ]),
      );
      await tester.pump();

      expect(searched, isEmpty);
    });
  });

  group('從外面打開的檔案', () {
    final service = AssociationHandlerService();

    Future<(BuildContext, _FakeShelf)> pumpHost(WidgetTester tester) async {
      final shelf = _FakeShelf();
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: ChangeNotifierProvider<BookshelfProvider>.value(
            value: shelf,
            child: Scaffold(
              body: Builder(
                builder: (c) {
                  context = c;
                  return const SizedBox();
                },
              ),
            ),
          ),
        ),
      );
      return (context, shelf);
    }

    testWidgets('TXT 走本地書匯入', (tester) async {
      final dir = Directory.systemTemp.createTempSync('nr_open_with');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/夜航.txt')..writeAsStringSync('正文');
      final (context, shelf) = await pumpHost(tester);

      await service.handleSharedMedia(context, [
        SharedMediaFile(
          path: file.path,
          type: SharedMediaType.file,
          mimeType: 'text/plain',
        ),
      ]);
      await tester.pump();

      expect(shelf.imported, [file.path]);
      expect(find.textContaining('已將書籍加入書架'), findsOneWidget);
    });

    testWidgets('EPUB 走本地書匯入', (tester) async {
      final dir = Directory.systemTemp.createTempSync('nr_open_with');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/夜航.epub')..writeAsBytesSync([1, 2, 3]);
      final (context, shelf) = await pumpHost(tester);

      await service.handleSharedMedia(context, [
        SharedMediaFile(
          path: file.path,
          type: SharedMediaType.file,
          mimeType: 'application/epub+zip',
        ),
      ]);
      await tester.pump();

      expect(shelf.imported, [file.path]);
    });

    testWidgets('沒有副檔名時照 MIME 當 TXT 匯入', (tester) async {
      final dir = Directory.systemTemp.createTempSync('nr_open_with');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/夜航')..writeAsStringSync('正文');
      final (context, shelf) = await pumpHost(tester);

      await tester.runAsync(
        () => service.handleSharedMedia(context, [
          SharedMediaFile(
            path: file.path,
            type: SharedMediaType.file,
            mimeType: 'text/plain',
          ),
        ]),
      );
      await tester.pump();

      expect(shelf.imported.single, endsWith('夜航.txt'));
    });

    testWidgets('沒有副檔名時照 MIME 當 EPUB 匯入', (tester) async {
      final dir = Directory.systemTemp.createTempSync('nr_open_with');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/夜航')..writeAsBytesSync([1, 2, 3]);
      final (context, shelf) = await pumpHost(tester);

      await tester.runAsync(
        () => service.handleSharedMedia(context, [
          SharedMediaFile(
            path: file.path,
            type: SharedMediaType.file,
            mimeType: 'application/epub+zip',
          ),
        ]),
      );
      await tester.pump();

      expect(shelf.imported.single, endsWith('夜航.epub'));
    });

    testWidgets('沒有副檔名的書源 JSON 照 MIME 開匯入', (tester) async {
      final dir = Directory.systemTemp.createTempSync('nr_open_with');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/書源')..writeAsStringSync(_comicSource);
      final (context, shelf) = await pumpHost(tester);

      await tester.runAsync(
        () => service.handleSharedMedia(context, [
          SharedMediaFile(
            path: file.path,
            type: SharedMediaType.file,
            mimeType: 'application/json',
          ),
        ]),
      );
      await tester.pumpAndSettle();

      expect(shelf.imported, isEmpty);
      expect(find.text('匯入書源？'), findsOneWidget);
    });

    testWidgets('不支援的分享檔案說不能開啟', (tester) async {
      final dir = Directory.systemTemp.createTempSync('nr_open_with');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/簡章.pdf')..writeAsBytesSync([1, 2, 3]);
      final (context, shelf) = await pumpHost(tester);

      await tester.runAsync(
        () => service.handleSharedMedia(context, [
          SharedMediaFile(
            path: file.path,
            type: SharedMediaType.file,
            mimeType: 'application/pdf',
          ),
        ]),
      );
      await tester.pump();

      expect(shelf.imported, isEmpty);
      expect(find.textContaining('夜讀不能開啟這個檔案'), findsOneWidget);
    });

    testWidgets('書源 JSON 照現有的匯入流程開匯入預覽', (tester) async {
      final dir = Directory.systemTemp.createTempSync('nr_open_with');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/7720.json')
        ..writeAsStringSync(_comicSource);
      final (context, shelf) = await pumpHost(tester);

      await tester.runAsync(
        () => service.handleSharedMedia(context, [
          SharedMediaFile(
            path: file.path,
            type: SharedMediaType.file,
            mimeType: 'application/json',
          ),
        ]),
      );
      await tester.pumpAndSettle();

      expect(shelf.imported, isEmpty);
      expect(find.text('匯入書源？'), findsOneWidget);
      expect(find.textContaining('下一步再挑要匯入哪些'), findsOneWidget);
    });

    testWidgets('iPhone 的 file:// 也走同一條：TXT 匯入', (tester) async {
      final dir = Directory.systemTemp.createTempSync('nr_open_with');
      addTearDown(() => dir.deleteSync(recursive: true));
      final txt = File('${dir.path}/夜航.txt')..writeAsStringSync('正文');
      final (context, shelf) = await pumpHost(tester);

      await service.handleOpenedFile(context, txt.path);
      await tester.pump();
      expect(shelf.imported, [txt.path]);
    });

    testWidgets('加入途中書被移出書架：說書已移出，不說失敗', (tester) async {
      final dir = Directory.systemTemp.createTempSync('nr_open_with');
      addTearDown(() => dir.deleteSync(recursive: true));
      final txt = File('${dir.path}/夜航.txt')..writeAsStringSync('正文');
      final (context, shelf) = await pumpHost(tester);
      shelf.failure = LocalBookRemovedException();

      await service.handleOpenedFile(context, txt.path);
      await tester.pump();

      expect(find.text('書已移出書架'), findsOneWidget);
    });

    testWidgets('不認得的副檔名說不能開啟', (tester) async {
      final dir = Directory.systemTemp.createTempSync('nr_open_with');
      addTearDown(() => dir.deleteSync(recursive: true));
      final pdf = File('${dir.path}/簡章.pdf')..writeAsBytesSync([1, 2, 3]);
      final (context, shelf) = await pumpHost(tester);

      await service.handleOpenedFile(context, pdf.path);
      await tester.pump();

      expect(shelf.imported, isEmpty);
      expect(find.textContaining('夜讀不能開啟這個檔案'), findsOneWidget);
    });
  });

  group('書架貼上書的網址', () {
    final service = AssociationHandlerService();
    late AppDatabase db;
    final opened = <Book>[];
    final searched = <String>[];

    setUp(() async {
      opened.clear();
      searched.clear();
      service.showSearch = (_, query) async => searched.add(query);
      service.openBookDetail = (_, book) async => opened.add(book);
      db = AppDatabase.forTesting(NativeDatabase.memory());
      await BookSourceDao(db).upsert(
        BookSource(bookSourceUrl: 'https://a.example', bookSourceName: '甲站'),
      );
      service.bookLinks = () => BookLinkService(
        sourceDao: BookSourceDao(db),
        bookDao: BookDao(db),
        service: _Details(),
      );
    });

    tearDown(() async {
      service.bookLinks = BookLinkService.new;
      service.openBookDetail = openBookDetailPage;
      service.showSearch = (_, _) async {};
      await db.close();
    });

    Future<BuildContext> pumpHost(WidgetTester tester) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (c) {
                context = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      return context;
    }

    testWidgets('對得上書源時抓到詳情，打開書籍詳情讓讀者決定加入', (tester) async {
      final context = await pumpHost(tester);
      final pending = service.addBookFromPaste(
        context,
        'https://a.example/book/1',
      );
      await tester.pumpAndSettle();
      await pending;

      expect(opened.map((book) => (book.name, book.bookUrl)), [
        ('夜航', 'https://a.example/book/1'),
      ]);
    });

    testWidgets('對不上書源時說原因，不開詳情', (tester) async {
      final context = await pumpHost(tester);
      final pending = service.addBookFromPaste(
        context,
        'https://b.example/book/1',
      );
      await tester.pumpAndSettle();
      await pending;

      expect(opened, isEmpty);
      expect(find.text('加入書架失敗：找不到符合這個網址的書源'), findsOneWidget);
    });

    testWidgets('不是 http、https 的網址不找書', (tester) async {
      var asked = false;
      service.bookLinks = () {
        asked = true;
        return BookLinkService(
          sourceDao: BookSourceDao(db),
          bookDao: BookDao(db),
        );
      };
      final context = await pumpHost(tester);
      await service.addBookFromPaste(context, 'ftp://a.example/book/1');
      await tester.pumpAndSettle();

      expect(asked, isFalse);
      expect(find.text('加入書架失敗：書的網址格式不對'), findsOneWidget);
    });

    testWidgets('區域網路的網址不找書', (tester) async {
      for (final url in [
        'http://192.168.1.5/book/1',
        'https://localhost/book/1',
        'https://my-nas/book/1',
      ]) {
        var asked = false;
        service.bookLinks = () {
          asked = true;
          return BookLinkService(
            sourceDao: BookSourceDao(db),
            bookDao: BookDao(db),
          );
        };
        final context = await pumpHost(tester);
        await service.addBookFromPaste(context, url);
        await tester.pumpAndSettle();

        expect(asked, isFalse, reason: url);
        expect(find.text('加入書架失敗：書的網址在區域網路'), findsOneWidget, reason: url);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  group('書架「加入」選單', () {
    testWidgets('「加入」多一項「貼上書的網址」，點開是輸入框', (tester) async {
      setUpPhone(tester);
      await tester.runAsync(() async {
        await setUpApp();
        await seedLibrary();
      });
      await pumpApp(tester);

      await tester.tap(find.byTooltip('加入書籍'));
      await settle(tester, const Duration(milliseconds: 600));
      expect(find.text('貼上書的網址'), findsOneWidget);

      await tester.tap(find.text('貼上書的網址'));
      await settle(tester, const Duration(milliseconds: 600));
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('加入'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(minutes: 1));
    });

    // 兩個貼網址的框：框裡沒有字時送出鈕灰著、鍵盤完成鍵不送出、框留著。
    for (final (menuLabel, submitLabel) in const [
      ('貼上書的網址', '加入'),
      ('從網址匯入書架', '匯入'),
    ]) {
      testWidgets('「$menuLabel」框沒有字時「$submitLabel」灰著、完成鍵不送出', (tester) async {
        setUpPhone(tester);
        await tester.runAsync(() async {
          await setUpApp();
          await seedLibrary();
        });
        await pumpApp(tester);

        await tester.tap(find.byTooltip('加入書籍'));
        await settle(tester, const Duration(milliseconds: 600));
        await tester.tap(find.text(menuLabel));
        await settle(tester, const Duration(milliseconds: 600));

        VoidCallback? submitTap() => tester
            .widget<InkWell>(
              find.ancestor(
                of: find.text(submitLabel),
                matching: find.byType(InkWell),
              ),
            )
            .onTap;
        expect(submitTap(), isNull);

        await tester.testTextInput.receiveAction(TextInputAction.done);
        await settle(tester, const Duration(milliseconds: 600));
        expect(find.byType(TextField), findsOneWidget);

        // 只有空白也算沒填。
        await tester.enterText(find.byType(TextField), '   ');
        await tester.pump();
        expect(submitTap(), isNull);

        await tester.enterText(find.byType(TextField), 'https://a.example/1');
        await tester.pump();
        expect(submitTap(), isNotNull);
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await settle(tester, const Duration(milliseconds: 600));
        expect(find.byType(TextField), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(minutes: 1));
      });
    }
  });
}
