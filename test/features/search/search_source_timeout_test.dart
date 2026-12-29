import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/search/search_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/chinese_dictionary.dart';

/// 模擬時鐘裡不等真的資料庫。
class _NoWrites extends BookSourceDao {
  _NoWrites(super.db);

  @override
  Future<void> updateRespondTimes(Map<String, int> respondTimes) async {}
}

class _Failures implements SearchModelCallback {
  final List<String> messages = [];

  @override
  void onSearchFailure(SearchFailure failure) => messages.add(failure.message);

  @override
  void noSuchMethod(Invocation invocation) {}
}

/// 繁簡兩種寫法各送一個請求；每個請求記下它的取消與回應。
class _Request {
  _Request(this.key, this.cancelToken) {
    cancelToken.whenCancel.then((error) {
      if (!answer.isCompleted) answer.completeError(error);
    }).ignore();
  }

  final String key;
  final CancelToken cancelToken;
  final Completer<List<SearchBook>> answer = Completer();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadChineseDictionary);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    GetIt.instance.registerSingleton<BookSourceDao>(_NoWrites(db));
    addTearDown(() async {
      await db.close();
      await GetIt.instance.reset();
    });
  });

  final source = BookSource(
    bookSourceName: '甲',
    bookSourceUrl: 'https://s.test',
  );

  /// 搜「夜書」：第二種寫法晚 3 毫秒才開始計時。回傳兩個請求。
  Future<(SearchModel, List<_Request>)> searching(
    WidgetTester tester, [
    _Failures? callback,
  ]) async {
    final binding = tester.binding as AutomatedTestWidgetsFlutterBinding;
    final requests = <_Request>[];
    final model = SearchModel(
      callback: callback ?? _Failures(),
      loader: (source, key, {cancelToken, page = 1}) {
        final request = _Request(key, cancelToken!);
        requests.add(request);
        if (requests.length == 2) {
          binding.elapseBlocking(const Duration(milliseconds: 3));
        }
        return request.answer.future;
      },
    );
    addTearDown(model.dispose);
    unawaited(
      model.searchSources(key: '夜書', sources: [source], precisionSearch: false),
    );
    await tester.pump();
    expect(requests.map((r) => r.key), unorderedEquals(['夜書', '夜书']));
    return (model, requests);
  }

  testWidgets('one spelling timing out leaves the other its own twenty '
      'seconds', (tester) async {
    final (model, requests) = await searching(tester);
    final [silent, slow] = requests;
    Timer(const Duration(milliseconds: 19999), () {
      if (slow.answer.isCompleted) return;
      slow.answer.complete([
        SearchBook(
          name: '夜書',
          origin: source.bookSourceUrl,
          bookUrl: 'https://s.test/1',
        ),
      ]);
    });
    await tester.pump(const Duration(seconds: 21));
    expect(silent.cancelToken.isCancelled, isTrue, reason: '不等了就停掉請求');
    expect(slow.cancelToken.isCancelled, isFalse);
    expect(model.searchBooksForTest.single.name, '夜書');
  });

  testWidgets('stopping cancels every spelling still waiting', (tester) async {
    final (model, requests) = await searching(tester);
    requests.first.answer.complete(const []);
    await tester.pump();
    model.stopSearch();
    expect(requests.map((r) => r.cancelToken.isCancelled), [false, true]);
    await tester.pump();
  });

  testWidgets('a source that asks to log in says so even when the other '
      'spelling timed out first', (tester) async {
    final failures = _Failures();
    final (_, requests) = await searching(tester, failures);
    // 第一種剛逾時，第二種的時限還差 2 毫秒。
    await tester.pump(const Duration(milliseconds: 19998));
    Timer(const Duration(milliseconds: 1), () {
      requests.last.answer.completeError(LoginCheckException('這個書源需要登入'));
    });
    await tester.pump(const Duration(seconds: 1));
    expect(failures.messages, [contains('需要登入')]);
  });
}
