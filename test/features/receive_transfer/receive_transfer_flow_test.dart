import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/transfer/local_network_permission.dart';
import 'package:night_reader/core/transfer/receive_transfer_downloader.dart';
import 'package:night_reader/core/transfer/receive_transfer_protocol.dart';
import 'package:night_reader/features/receive_transfer/receive_transfer_flow.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

const _token = 'AbCdEfGhIjKlMnOpQrStUv';
const _sha = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

typedef _DownloadHandler = Future<ReceiveTransferDownload> Function(
  ReceiveTransferRequest request,
  ReceiveTransferProgress? onProgress,
  CancelToken? cancelToken,
);

class _FakeDownloader extends ReceiveTransferDownloader {
  _FakeDownloader(this.handler)
    : super(temporaryDir: () async => Directory.systemTemp);

  final _DownloadHandler handler;

  @override
  Future<ReceiveTransferDownload> download(
    ReceiveTransferRequest request, {
    ReceiveTransferProgress? onProgress,
    CancelToken? cancelToken,
  }) => handler(request, onProgress, cancelToken);
}

class _FakeDownload extends ReceiveTransferDownload {
  const _FakeDownload({
    required super.file,
    required super.workDir,
    required super.fileName,
    required super.extension,
    required super.size,
    required super.sha256,
  });

  @override
  Future<void> cleanup() async {
    try {
      if (workDir.existsSync()) workDir.deleteSync(recursive: true);
    } on FileSystemException {
      // 測試用的暫存區清不掉不影響結果。
    }
  }
}

Future<ReceiveTransferDownload> _fileDownload(
  ReceiveTransferRequest request,
  ReceiveTransferProgress? onProgress,
  CancelToken? cancelToken,
) {
  final workDir = Directory.systemTemp.createTempSync('nr_flow_test_');
  final file = File('${workDir.path}/book.epub')
    ..writeAsBytesSync(const [1, 2, 3]);
  onProgress?.call(3, request.size);
  return Future.value(
    _FakeDownload(
      file: file,
      workDir: workDir,
      fileName: 'book.epub',
      extension: 'epub',
      size: 3,
      sha256: _sha,
    ),
  );
}

Uri _link({String urlHost = '192.168.1.2'}) => Uri.parse(
  'nightreader://receive'
  '?url=${Uri.encodeComponent('http://$urlHost:8765/api/transfer/$_token')}'
  '&name=${Uri.encodeComponent('夜讀測試')}'
  '&author=${Uri.encodeComponent('作者甲')}'
  '&size=1024&sha256=$_sha'
  '&intro=${Uri.encodeComponent('簡介')}&wordCount=12345'
  '&status=serializing&category=${Uri.encodeComponent('玄幻/东方玄幻')}'
  '&tags=${Uri.encodeComponent('系统')}',
);

Book _book() => Book(
  bookUrl: 'local:///tmp/book.epub',
  origin: 'loc_book',
  name: '夜讀測試',
  author: '作者甲',
  type: 0,
  isInBookshelf: true,
);

class _FakeLocalNetworkPlatform implements LocalNetworkPermissionPlatform {
  _FakeLocalNetworkPlatform({
    required this.currentStatus,
    required this.requestResult,
  });

  final LocalNetworkPermissionStatus currentStatus;
  final LocalNetworkPermissionStatus requestResult;

  @override
  Future<int?> androidSdkInt() async => 37;

  @override
  Future<LocalNetworkPermissionStatus> request() async => requestResult;

  @override
  Future<LocalNetworkPermissionStatus> status() async => currentStatus;
}

Widget _app({required void Function(BuildContext) capture}) {
  return MaterialApp(
    theme: buildAppTheme(AppStyle.paper, Brightness.light),
    home: Scaffold(
      body: Builder(
        builder: (context) {
          capture(context);
          return const SizedBox.shrink();
        },
      ),
    ),
  );
}

void main() {
  testWidgets('確認面板顯示書名、作者、大小；接收後下載、匯入、寫元資料並更新書架', (tester) async {
    final downloadCompleter = Completer<ReceiveTransferDownload>();
    final receivedPaths = <String>[];
    final applied = <ReceiveTransferRequest>[];
    var refreshed = 0;
    BuildContext? hostContext;
    late Future<void> flow;

    await tester.pumpWidget(_app(capture: (context) => hostContext = context));
    flow = handleReceiveTransferUri(
      hostContext!,
      _link(),
      downloader: _FakeDownloader((request, onProgress, cancelToken) {
        onProgress?.call(1, request.size);
        return downloadCompleter.future;
      }),
      importReceivedBook: (context, path, request) async {
        receivedPaths.add(path);
        return _book();
      },
      applyMetadata: (book, request) async {
        applied.add(request);
      },
      refreshBookshelf: (context) async {
        refreshed++;
      },
    );
    await tester.pumpAndSettle();

    expect(find.text('接收書籍'), findsOneWidget);
    expect(find.text('夜讀測試'), findsOneWidget);
    expect(find.text('作者甲'), findsOneWidget);
    expect(find.text('1.0 KB'), findsOneWidget);

    await tester.tap(find.text('接收'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('下載中 0%'), findsOneWidget);

    downloadCompleter.complete(
      await _fileDownload(ReceiveTransferRequest.parse(_link()), null, null),
    );
    await tester.pumpAndSettle();
    await flow;

    expect(receivedPaths, hasLength(1));
    expect(receivedPaths.single, endsWith('book.epub'));
    expect(applied, hasLength(1));
    expect(applied.single.name, '夜讀測試');
    expect(refreshed, 1);
    expect(find.text('已加入書架：《夜讀測試》'), findsOneWidget);
  });

  testWidgets('格式錯誤的深鏈直接提示，不開確認面板', (tester) async {
    BuildContext? hostContext;
    late Future<void> flow;
    await tester.pumpWidget(_app(capture: (context) => hostContext = context));
    flow = handleReceiveTransferUri(
      hostContext!,
      _link(urlHost: 'example.com'),
    );
    await tester.pumpAndSettle();

    expect(find.text('無法接收書籍'), findsOneWidget);
    expect(find.textContaining('同一個 WiFi'), findsOneWidget);
    expect(find.text('接收書籍'), findsNothing);

    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    await flow;
  });

  testWidgets('網路失敗可以重試', (tester) async {
    var attempts = 0;
    BuildContext? hostContext;
    late Future<void> flow;
    await tester.pumpWidget(_app(capture: (context) => hostContext = context));
    flow = handleReceiveTransferUri(
      hostContext!,
      _link(),
      downloader: _FakeDownloader((request, onProgress, cancelToken) {
        attempts++;
        if (attempts == 1) {
          return Future.error(
            const ReceiveTransferException(ReceiveTransferErrorKind.network),
          );
        }
        return _fileDownload(request, onProgress, cancelToken);
      }),
      importReceivedBook: (context, path, request) async => _book(),
      applyMetadata: (book, request) async {},
      refreshBookshelf: (context) async {},
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('接收'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('接收失敗'), findsOneWidget);
    expect(find.text('重試'), findsOneWidget);
    await tester.tap(find.text('重試'));
    await tester.pump();
    await tester.pumpAndSettle();
    await flow;

    expect(attempts, 2);
    expect(find.text('已加入書架：《夜讀測試》'), findsOneWidget);
  });

  testWidgets('匯入失敗提示無法加入書架', (tester) async {
    BuildContext? hostContext;
    late Future<void> flow;
    await tester.pumpWidget(_app(capture: (context) => hostContext = context));
    flow = handleReceiveTransferUri(
      hostContext!,
      _link(),
      downloader: _FakeDownloader(_fileDownload),
      importReceivedBook: (context, path, request) async => null,
      applyMetadata: (book, request) async {},
      refreshBookshelf: (context) async {},
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('接收'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('無法加入書架'), findsOneWidget);
    expect(find.textContaining('下載完成'), findsOneWidget);
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    await flow;
  });

  testWidgets('下載中按取消會收掉流程，不匯入也不提示錯誤', (tester) async {
    var imported = false;
    late BuildContext? hostContext;
    late Future<void> flow;
    await tester.pumpWidget(_app(capture: (context) => hostContext = context));
    flow = handleReceiveTransferUri(
      hostContext!,
      _link(),
      downloader: _FakeDownloader((request, onProgress, cancelToken) async {
        final completer = Completer<ReceiveTransferDownload>();
        unawaited(
          cancelToken?.whenCancel.then((_) {
            if (!completer.isCompleted) {
              completer.completeError(
                const ReceiveTransferException(
                  ReceiveTransferErrorKind.cancelled,
                ),
              );
            }
          }),
        );
        return completer.future;
      }),
      importReceivedBook: (context, path, request) async {
        imported = true;
        return _book();
      },
      applyMetadata: (book, request) async {},
      refreshBookshelf: (context) async {},
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('接收'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('取消'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await flow;

    expect(imported, isFalse);
    expect(find.text('接收失敗'), findsNothing);
  });

  testWidgets('Android 17 區域網路權限被拒絕時提示並不下載', (tester) async {
    var downloads = 0;
    BuildContext? hostContext;
    late Future<void> flow;
    await tester.pumpWidget(_app(capture: (context) => hostContext = context));
    flow = handleReceiveTransferUri(
      hostContext!,
      _link(),
      downloader: _FakeDownloader((request, onProgress, cancelToken) {
        downloads++;
        return _fileDownload(request, onProgress, cancelToken);
      }),
      localNetworkPermission: LocalNetworkPermissionGate(
        platform: _FakeLocalNetworkPlatform(
          currentStatus: LocalNetworkPermissionStatus.denied,
          requestResult: LocalNetworkPermissionStatus.denied,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('接收'));
    await tester.pumpAndSettle();

    expect(downloads, 0);
    expect(find.text('無法接收書籍'), findsOneWidget);
    expect(find.textContaining('附近裝置'), findsOneWidget);
    expect(find.textContaining('系統設定'), findsOneWidget);

    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    await flow;
  });

  testWidgets('Android 17 區域網路權限被取消時提示並不下載', (tester) async {
    var downloads = 0;
    BuildContext? hostContext;
    late Future<void> flow;
    await tester.pumpWidget(_app(capture: (context) => hostContext = context));
    flow = handleReceiveTransferUri(
      hostContext!,
      _link(),
      downloader: _FakeDownloader((request, onProgress, cancelToken) {
        downloads++;
        return _fileDownload(request, onProgress, cancelToken);
      }),
      localNetworkPermission: LocalNetworkPermissionGate(
        platform: _FakeLocalNetworkPlatform(
          currentStatus: LocalNetworkPermissionStatus.denied,
          requestResult: LocalNetworkPermissionStatus.cancelled,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('接收'));
    await tester.pumpAndSettle();

    expect(downloads, 0);
    expect(find.textContaining('附近裝置'), findsOneWidget);

    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    await flow;
  });

  testWidgets('Android 17 區域網路權限已允許時照常下載', (tester) async {
    var downloads = 0;
    BuildContext? hostContext;
    late Future<void> flow;
    await tester.pumpWidget(_app(capture: (context) => hostContext = context));
    flow = handleReceiveTransferUri(
      hostContext!,
      _link(),
      downloader: _FakeDownloader((request, onProgress, cancelToken) {
        downloads++;
        return _fileDownload(request, onProgress, cancelToken);
      }),
      importReceivedBook: (context, path, request) async => _book(),
      applyMetadata: (book, request) async {},
      refreshBookshelf: (context) async {},
      localNetworkPermission: LocalNetworkPermissionGate(
        platform: _FakeLocalNetworkPlatform(
          currentStatus: LocalNetworkPermissionStatus.granted,
          requestResult: LocalNetworkPermissionStatus.granted,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('接收'));
    await tester.pump();
    await tester.pumpAndSettle();
    await flow;

    expect(downloads, 1);
    expect(find.text('已加入書架：《夜讀測試》'), findsOneWidget);
  });
}
