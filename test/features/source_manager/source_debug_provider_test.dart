import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/secret_text.dart';
import 'package:night_reader/features/source_manager/source_debug_provider.dart';

import '../../test_helper.dart';

void main() {
  setupTestDI();

  test('複製的除錯日誌遮掉登入值，畫面上的照原樣', () async {
    final provider = SourceDebugProvider(
      BookSource(
        bookSourceUrl: 'https://debug.test',
        bookSourceName: '除錯',
        header: '{"X-Id":"header-secret","User-Agent":"synthetic-agent"}',
      ),
      'http://127.0.0.1:1/book?a=header-secret&b=cookie-secret&c=synthetic-agent',
    );
    addTearDown(provider.dispose);

    final done = provider.startDebug();
    // 書源跑的時候讀到的 Cookie 與登入資料會這樣記下。
    noteSecrets(['cookie-secret']);
    await done;

    expect(provider.logs.join('\n'), contains('header-secret'));
    expect(provider.shareText, contains('http://127.0.0.1:1/book?a='));
    expect(provider.shareText, contains('synthetic-agent'));
    expect(provider.shareText, isNot(contains('header-secret')));
    expect(provider.shareText, isNot(contains('cookie-secret')));

    // 除錯結束後，別的工作讀到的不再收。
    noteSecrets(['synthetic-agent']);
    expect(provider.shareText, contains('synthetic-agent'));
  });

  test('這次沒讀到、網站卻印出來的登入資料，複製時也遮掉', () async {
    final source = BookSource(
      bookSourceUrl: 'https://debug-login.test',
      bookSourceName: '除錯',
    );
    await source.putLoginInfo('{"帳號":"saved-account"}');
    final provider = SourceDebugProvider(
      source,
      'http://127.0.0.1:1/book?a=saved-account',
    );
    addTearDown(provider.dispose);

    await provider.startDebug();

    expect(provider.logs.join('\n'), contains('saved-account'));
    expect(provider.shareText, isNot(contains('saved-account')));
  });
}
