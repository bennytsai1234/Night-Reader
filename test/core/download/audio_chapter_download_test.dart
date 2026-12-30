import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/download/audio_chapter_download.dart';
import 'package:night_reader/core/engine/web_book/audio_url_resolver.dart';
import 'package:night_reader/core/network/interceptors/app_interceptor.dart';
import 'package:night_reader/core/storage/book_chapter_files.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:path/path.dart' as p;

import '../../features/audiobook/audiobook_test_doubles.dart';
import '../../support/late_cleanup_dio.dart';
import '../../support/settle_io.dart';

/// 每個網址回固定的內容與類型。
class _Adapter implements HttpClientAdapter {
  _Adapter(this.body, this.type);

  final List<int> body;
  final String type;

  /// 送出的標頭。
  Map<String, dynamic>? sent;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    sent = options.headers;
    return ResponseBody.fromBytes(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: [type],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// 音訊請求帶著 [userAgent]。
class _WithUserAgent extends FakeAudioSourceService {
  _WithUserAgent(this.userAgent);

  final String userAgent;

  @override
  Future<AudioRequest> getAudioRequest(
    BookSource source,
    Book book,
    BookChapter chapter, {
    CancelToken? cancelToken,
  }) async => AudioRequest(
    url: 'https://audio.test/ep1.mp3',
    headers: {'User-Agent': userAgent, 'Referer': 'https://audio.test/'},
  );
}

/// 每個請求先送一段就停住，等測試接著送。
class _HeldAdapter implements HttpClientAdapter {
  final streams = <StreamController<Uint8List>>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final stream = StreamController<Uint8List>()
      ..add(Uint8List.fromList([0x49, 0x44, 0x33]));
    streams.add(stream);
    return ResponseBody(
      stream.stream,
      200,
      headers: {
        Headers.contentTypeHeader: ['audio/mpeg'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('a downloaded episode keeps the audio extension of its URL, or of '
      'the response type when the URL has none', () {
    String ext(String url, [String? type]) =>
        AudioChapterDownload.extensionFor(url, type);

    expect(ext('https://cdn.test/ep1.M4A?token=x'), '.m4a');
    expect(ext('https://cdn.test/play?id=1', 'audio/mp4; charset=x'), '.m4a');
    expect(ext('https://cdn.test/play?id=1', 'audio/ogg'), '.ogg');
    expect(ext('https://cdn.test/play.php?id=1', 'text/html'), '.mp3');
  });

  group('download', () {
    late Directory root;
    final source = BookSource(
      bookSourceUrl: 'https://audio.test',
      bookSourceName: '聽書',
      bookSourceType: SourceType.audio,
    );
    final book = Book(
      bookUrl: 'https://audio.test/book/1',
      origin: 'https://audio.test',
      name: '長夜將盡',
      type: SourceType.audio,
    );
    final chapter = BookChapter(
      url: 'https://audio.test/ep1',
      title: '第 1 集',
      bookUrl: book.bookUrl,
    );

    setUp(() {
      root = Directory.systemTemp.createTempSync('audio_download_');
      AppStoragePaths.useRoots((
        documents: p.join(root.path, 'docs'),
        support: p.join(root.path, 'support'),
        temporary: p.join(root.path, 'tmp'),
      ));
    });
    tearDown(() => root.deleteSync(recursive: true));

    Future<File> download(List<int> body, String type) =>
        AudioChapterDownload.download(
          source,
          book,
          chapter,
          service: FakeAudioSourceService(),
          dio: Dio()..httpClientAdapter = _Adapter(body, type),
        );

    test('an audio file is saved and counts as downloaded', () async {
      final file = await download([0x49, 0x44, 0x33, 1, 2, 3], 'audio/mpeg');
      expect(p.extension(file.path), '.mp3');
      expect(await BookChapterFiles.fileFor(book, chapter), isNotNull);
    });

    // 播放器要的標頭一定帶標識；書源沒寫時那是夜讀補的，下載時交給共用連線
    // 決定，才和同一個書源的其他請求一樣。
    test('夜讀補的瀏覽器標識不當成書源寫的', () async {
      for (final (userAgent, expected) in [
        (AppInterceptor.desktopUserAgent, null),
        ('Written/1', 'Written/1'),
      ]) {
        final adapter = _Adapter([0x49, 0x44, 0x33], 'audio/mpeg');
        final file = await AudioChapterDownload.download(
          source,
          book,
          chapter,
          service: _WithUserAgent(userAgent),
          dio: Dio()..httpClientAdapter = adapter,
        );
        expect(adapter.sent!['User-Agent'], expected);
        expect(adapter.sent!['Referer'], 'https://audio.test/');
        await file.delete();
      }
    });

    test('a stream playlist or a web page is refused and nothing is left '
        'behind to hide the online stream', () async {
      for (final (body, type) in [
        ('#EXTM3U\n#EXTINF:10,\nsegment.ts\n', 'application/vnd.apple.mpegurl'),
        ('#EXTM3U\nsegment.ts\n', 'application/octet-stream'),
        ('<html><body>請先登入</body></html>', 'text/html'),
      ]) {
        await expectLater(
          download(utf8.encode(body), type),
          throwsA(isA<AudioDownloadRefused>()),
        );
        expect(await BookChapterFiles.fileFor(book, chapter), isNull);
      }
    });

    test('an episode downloaded again right after a cancel keeps its own '
        'file', () async {
      final adapter = _HeldAdapter();
      final dio = LateCleanupDio(adapter);
      Future<File> start([CancelToken? cancelToken]) =>
          AudioChapterDownload.download(
            source,
            book,
            chapter,
            service: FakeAudioSourceService(),
            dio: dio,
            cancelToken: cancelToken,
          );
      final dir = Directory(await BookChapterFiles.dirFor(book));
      bool writing() =>
          dir.existsSync() &&
          dir.listSync().whereType<File>().any((f) => f.lengthSync() == 3);

      final cancelToken = CancelToken();
      final cancelled = start(cancelToken);
      await waitUntil(writing, '第一次寫到暫存檔');
      cancelToken.cancel();
      await expectLater(cancelled, throwsA(isA<DioException>()));

      final retried = start();
      await waitUntil(
        () => adapter.streams.length == 2 && writing(),
        '第二次寫到暫存檔',
      );
      dio.cleanUp();
      adapter.streams.last.add(Uint8List.fromList([4]));
      unawaited(adapter.streams.last.close());

      expect(await (await retried).readAsBytes(), [0x49, 0x44, 0x33, 4]);
    });
  });
}
