import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/transfer/receive_transfer_protocol.dart';

const _token = 'AbCdEfGhIjKlMnOpQrStUv';
const _sha = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

Uri _link({
  String scheme = 'nightreader',
  String host = 'receive',
  String url = 'http://192.168.1.20:8765/api/transfer/AbCdEfGhIjKlMnOpQrStUv',
  String name = '夜讀測試',
  String author = '作者甲',
  String size = '1024',
  String sha = _sha,
  String intro = '簡介',
  String wordCount = '12345',
  String status = 'serializing',
  String category = '玄幻/东方玄幻',
  String tags = '系统, 修仙',
}) => Uri.parse(
  '$scheme://$host?url=${Uri.encodeQueryComponent(url)}'
  '&name=${Uri.encodeQueryComponent(name)}'
  '&author=${Uri.encodeQueryComponent(author)}'
  '&size=$size&sha256=$sha'
  '&intro=${Uri.encodeQueryComponent(intro)}'
  '&wordCount=$wordCount'
  '&status=$status'
  '&category=${Uri.encodeQueryComponent(category)}'
  '&tags=${Uri.encodeQueryComponent(tags)}',
);

void main() {
  group('ReceiveTransferRequest.parse', () {
    test('解析完整深鏈', () {
      final request = ReceiveTransferRequest.parse(_link());
      expect(request.downloadUrl.toString(), contains('/api/transfer/$_token'));
      expect(request.token, _token);
      expect(request.name, '夜讀測試');
      expect(request.author, '作者甲');
      expect(request.size, 1024);
      expect(request.sha256, _sha);
      expect(request.intro, '簡介');
      expect(request.wordCount, 12345);
      expect(request.status, ReceiveTransferStatus.serializing);
      expect(request.category, '玄幻/东方玄幻');
      expect(request.tags, ['系统', '修仙']);
    });

    test('私網、localhost 與 .local 網址都接受', () {
      for (final host in [
        '127.0.0.1',
        'localhost',
        'pc.local',
        '10.0.0.8',
        '172.16.3.4',
      ]) {
        final request = ReceiveTransferRequest.parse(
          _link(url: 'http://$host:8765/api/transfer/$_token'),
        );
        expect(request.token, _token, reason: host);
      }
    });

    test('公網、其他 scheme、奇怪路徑都拒絕', () {
      expect(
        () => ReceiveTransferRequest.parse(
          _link(url: 'http://example.com/api/transfer/$_token'),
        ),
        throwsA(
          isA<ReceiveTransferException>().having(
            (e) => e.kind,
            'kind',
            ReceiveTransferErrorKind.nonLocalNetwork,
          ),
        ),
      );
      for (final url in [
        'file:///etc/passwd',
        'ftp://192.168.1.2/api/transfer/$_token',
        'http://user@192.168.1.2/api/transfer/$_token',
        'http://192.168.1.2:8765/api/transfer/short',
        'http://192.168.1.2:8765/api/transfer/$_token/extra',
        'http://192.168.1.2:8765/api/other/$_token',
        'http://192.168.1.2:8765/api/transfer/$_token#frag',
      ]) {
        expect(
          () => ReceiveTransferRequest.parse(_link(url: url)),
          throwsA(
            isA<ReceiveTransferException>().having(
              (e) => e.kind,
              'kind',
              ReceiveTransferErrorKind.invalidLink,
            ),
          ),
          reason: url,
        );
      }
    });

    test('scheme 或 host 不對不算傳書連結', () {
      for (final uri in [
        _link(scheme: 'https'),
        _link(host: 'other'),
        Uri.parse('nightreader://receive/extra?url=x'),
      ]) {
        expect(
          () => ReceiveTransferRequest.parse(uri),
          throwsA(
            isA<ReceiveTransferException>().having(
              (e) => e.kind,
              'kind',
              ReceiveTransferErrorKind.invalidLink,
            ),
          ),
        );
      }
    });

    test('大小上限 2 GiB 與基本欄位驗證', () {
      expect(
        () => ReceiveTransferRequest.parse(
          _link(size: '${2 * 1024 * 1024 * 1024 + 1}'),
        ),
        throwsA(
          isA<ReceiveTransferException>().having(
            (e) => e.kind,
            'kind',
            ReceiveTransferErrorKind.tooLarge,
          ),
        ),
      );
      expect(
        ReceiveTransferRequest.parse(_link(size: '${2 * 1024 * 1024 * 1024}'))
            .size,
        2 * 1024 * 1024 * 1024,
      );
      for (final size in ['0', '-1', 'abc', '']) {
        expect(
          () => ReceiveTransferRequest.parse(_link(size: size)),
          throwsA(isA<ReceiveTransferException>()),
          reason: size,
        );
      }
      expect(
        () => ReceiveTransferRequest.parse(_link(sha: 'abc')),
        throwsA(isA<ReceiveTransferException>()),
      );
      expect(
        () => ReceiveTransferRequest.parse(_link(name: '')),
        throwsA(isA<ReceiveTransferException>()),
      );
      expect(
        () => ReceiveTransferRequest.parse(_link(status: 'weird')),
        throwsA(isA<ReceiveTransferException>()),
      );
      expect(
        () => ReceiveTransferRequest.parse(_link(wordCount: '-3')),
        throwsA(isA<ReceiveTransferException>()),
      );
      expect(
        ReceiveTransferRequest.parse(_link(wordCount: '0')).wordCount,
        isNull,
      );
    });

    test('sha256 轉小寫、狀態可省略、標籤去重', () {
      final request = ReceiveTransferRequest.parse(
        _link(sha: _sha.toUpperCase(), status: '', tags: '系统,系统, ,修仙'),
      );
      expect(request.sha256, _sha);
      expect(request.status, ReceiveTransferStatus.unknown);
      expect(request.tags, ['系统', '修仙']);
    });
  });

  group('Content-Disposition 與檔名', () {
    test('優先解析 filename*，再退回 filename', () {
      expect(
        parseContentDispositionFilename(
          "attachment; filename=\"fallback.epub\"; "
          "filename*=UTF-8''%E5%A4%9C%E8%AE%80.epub",
        ),
        '夜讀.epub',
      );
      expect(
        parseContentDispositionFilename('attachment; filename="a b.txt"'),
        'a b.txt',
      );
      expect(
        parseContentDispositionFilename(
          "attachment; filename*=UTF-8''bad%ZZ.epub",
        ),
        isNull,
      );
    });

    test('清掉路徑、控制字元與 Windows 不合法字元', () {
      expect(sanitizeReceivedFileName('../../evil.epub'), 'evil.epub');
      expect(sanitizeReceivedFileName(r'C:\tmp\book.txt'), 'book.txt');
      expect(sanitizeReceivedFileName('a\u0000b:c?.epub'), 'ab_c_.epub');
      expect(sanitizeReceivedFileName('.hidden.epub'), '_.hidden.epub');
      expect(sanitizeReceivedFileName('CON.txt'), '_CON.txt');
      expect(sanitizeReceivedFileName('..'), isNull);
      expect(sanitizeReceivedFileName('   '), isNull);
      expect(sanitizeReceivedFileName('name.'), 'name');
    });

    test('副檔名白名單', () {
      expect(receivedFileExtension('Book.EPUB'), 'epub');
      expect(receivedFileExtension('noext'), '');
      expect(isAllowedReceivedExtension('epub'), isTrue);
      expect(isAllowedReceivedExtension('txt'), isTrue);
      expect(isAllowedReceivedExtension('cbz'), isTrue);
      expect(isAllowedReceivedExtension('pdf'), isFalse);
    });
  });

  test('重試判斷只留網路與 5xx', () {
    expect(
      isRetryableReceiveTransferError(
        const ReceiveTransferException(ReceiveTransferErrorKind.network),
      ),
      isTrue,
    );
    expect(
      isRetryableReceiveTransferError(
        const ReceiveTransferException(
          ReceiveTransferErrorKind.server,
          statusCode: 500,
        ),
      ),
      isTrue,
    );
    expect(
      isRetryableReceiveTransferError(
        const ReceiveTransferException(
          ReceiveTransferErrorKind.server,
          statusCode: 409,
        ),
      ),
      isFalse,
    );
    expect(
      isRetryableReceiveTransferError(
        const ReceiveTransferException(ReceiveTransferErrorKind.tokenUsed),
      ),
      isFalse,
    );
  });

  test('大小顯示', () {
    expect(formatReceiveTransferSize(512), '512 B');
    expect(formatReceiveTransferSize(1536), '1.5 KB');
    expect(formatReceiveTransferSize(1024 * 1024 * 3 ~/ 2), '1.5 MB');
    expect(formatReceiveTransferSize(2 * 1024 * 1024 * 1024), '2.00 GB');
  });
}
