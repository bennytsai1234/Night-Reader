import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_find/ai_find_prompt.dart';
import 'package:night_reader/core/ai_find/ai_find_progress.dart';
import 'package:night_reader/core/ai_find/ai_find_session.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_log.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/js/js_extensions.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/cookie_store.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/features/search/ai_find/app_ai_find_library.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/pending_searches.dart';
import '../../../test_helper.dart';

const _left = 'LEFTq7Wk';
const _value = '$_left-RIGHTz3Pm';
const _site = 'https://a.example';
const _other = 'https://b.example';

AiReply _calls(String name, Map<String, Object?> arguments) => AiReply(
  content: '',
  toolCalls: [
    AiToolCall(id: 'call', name: name, arguments: jsonEncode(arguments)),
  ],
  usage: (prompt: 1, cached: 0, completion: 1, reasoning: 0),
);

/// 書籍詳情的簡介是 [intro] 交回的，它可以先寫入登入值。
class _Details extends BookSourceService {
  _Details(this.intro);

  final Future<String> Function(BookSource source) intro;

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async => book.copyWith(intro: await intro(source), wordCount: '五萬字');
}

/// 找書途中書源寫入的登入值與 Cookie，不管寫在哪裡、留不留著，都不送給
/// AI、不寫進紀錄（ADR 0054）。整條走正式的書庫、資料庫與 Cookie 存放處，
/// 等待查詢原書源的期間就能按暫停。
class _CheckingLibrary extends AppAiFindLibrary {
  _CheckingLibrary({required super.scope});

  final checking = Completer<void>();
  final proceed = Completer<void>();

  @override
  Future<bool> acceptsScope(String saved) async {
    checking.complete();
    await proceed.future;
    return super.acceptsScope(saved);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory logs;
  late AppDatabase db;
  late BookSource other;

  setUp(() async {
    logs = Directory.systemTemp.createTempSync('ai-find-secrets');
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    await NetworkService().init(ephemeral: true);
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    other = BookSource(bookSourceUrl: _other, bookSourceName: '乙站');
    await getIt<BookSourceDao>().upsertAll([
      BookSource(bookSourceUrl: _site, bookSourceName: '甲站'),
      other,
    ]);
  });

  tearDown(() async {
    await CookieStore().clearAll();
    await NetworkService().cookieJar.deleteAll();
    await db.close();
    await getIt.reset();
    logs.deleteSync(recursive: true);
  });

  /// 找一次：先搜尋，再看甲站那本的詳情（或搜尋 [secondSearch]）。交回 AI
  /// 收到的第二份結果，並確定它、畫面摘要與完整紀錄都沒有 [_left]。
  Future<String> find({
    required Future<String> Function(BookSource source) intro,
    String? secondSearch,
  }) async {
    final searches = PendingSearches();
    SearchBook found(String origin, String name, {String? intro}) => SearchBook(
      bookUrl: '$origin/$name',
      name: name,
      author: '作者',
      origin: origin,
      originName: origin,
      intro: intro,
    );
    final library = AppAiFindLibrary(
      scope: SearchScope(),
      onSearchSettled: searches.track,
      searchLoader: (source, key, {cancelToken, page = 1}) async {
        if (key == secondSearch) {
          // 乙站寫了 Cookie 卻沒有結果，甲站把同一個值印在簡介裡。
          if (source.bookSourceUrl == _other) {
            await CookieStore().setCookie(_other, 'sid=$_value');
            return [];
          }
          return [found(_site, '霧夜', intro: _value)];
        }
        return [
          found(
            source.bookSourceUrl,
            source.bookSourceUrl == _other ? '燈下長路' : '燈下',
          ),
        ];
      },
      service: _Details(intro),
    );
    final log = AiRepairLog.find(
      description: '測試',
      directory: () async => logs,
    );
    var round = 0;
    var received = '';
    final session = AiFindSession(
      description: '燈下',
      depth: AiFindDepth.normal,
      library: library,
      log: log,
      ask: (messages, _) async {
        switch (++round) {
          case 1:
            return _calls('search', {'keyword': '燈下'});
          case 2 when secondSearch != null:
            return _calls('search', {'keyword': secondSearch});
          case 2:
            final id = RegExp(r'(b\d+)｜燈下｜')
                .firstMatch(messages.last.content)!
                .group(1)!;
            return _calls('detail', {'book': id});
          default:
            received = messages.last.content;
            return _calls('submit', {'books': <Object>[], 'summary': '結束'});
        }
      },
    );
    await session.start();
    await searches.wait();
    final full = await (await log.file())!.readAsString();
    session.dispose();
    expect(round, 3, reason: session.failure);
    for (final text in [received, log.summary, full]) {
      expect(text, isNot(contains(_left)));
    }
    return received;
  }

  test('第一次還在確認書源就暫停，重開後能從第一輪開始，暫停前不送出詢問', () async {
    final scope = SearchScope.fromSource(other);
    final library = _CheckingLibrary(scope: scope);
    final saved = <String>[];
    var requests = 0;
    final session = AiFindSession(
      description: '燈下',
      depth: AiFindDepth.quick,
      scope: scope.toString(),
      library: library,
      log: AiRepairLog.find(description: '燈下', directory: () async => logs),
      ask: (_, _) async {
        requests++;
        return _calls('submit', {'books': <Object>[], 'summary': '完成'});
      },
    )..onCheckpoint = ((progress) => saved.add(progress.text));
    final pending = session.start();
    await library.checking.future;
    session.pause();
    library.proceed.complete();
    await pending;
    expect(session.isPaused, isTrue);
    expect(requests, 0);
    expect(saved, hasLength(1));
    expect(saved.single, isNot(contains(_other)));
    final resumed = AiFindSession.restore(
      AiFindProgress.parse(saved.single),
      library: (scope) => AppAiFindLibrary(scope: SearchScope(scope)),
      log: AiRepairLog.find(description: '燈下', directory: () async => logs),
      ask: (_, _) async {
        requests++;
        return _calls('submit', {'books': <Object>[], 'summary': '完成'});
      },
    );
    await resumed.start();
    expect(requests, 1);
    expect(resumed.canFollowUp, isTrue);
    session.dispose();
    resumed.dispose();
    await session.log.file();
    await resumed.log.file();
  });

  test('還沒搜過書就列出發現頁，名稱、暫停和接續都不帶登入值，來源消失時不遞補', () async {
    const address = '$_site/api?sid=$_value';
    final selected = BookSource(
      bookSourceName: '甲站-$_value',
      bookSourceUrl: address,
      exploreUrl: '精選::/list',
    );
    await db.bookSourceDao.upsertAll([
      selected,
      other
        ..exploreUrl = '精選::/list'
        ..customOrder = 1,
    ]);
    await CookieStore().setCookie(address, 'sid=$_value');
    final saved = <String>[], sent = <String>[];
    AiRepairLog log() =>
        AiRepairLog.find(description: '燈下', directory: () async => logs);
    final first = AiFindSession(
      description: '燈下',
      depth: AiFindDepth.quick,
      library: AppAiFindLibrary(scope: SearchScope()),
      log: log(),
      ask: (messages, _) async {
        sent.add(messages.last.content);
        if (sent.length == 1) return _calls('explore', {});
        throw const AiServiceException('測試中斷');
      },
    )..onCheckpoint = ((progress) => saved.add(progress.text));
    await first.start();
    expect(first.isPaused, isTrue);
    expect(sent.last, contains('s1｜甲站'));
    expect(sent.last, contains('s2｜乙站'));
    final full = await (await first.log.file())!.readAsString();
    expect(saved.last, isNot(contains(_other)));
    await db.bookSourceDao.deleteByUrl(address);
    final resumed = AiFindSession.restore(
      AiFindProgress.parse(saved.last),
      library: (_) => AppAiFindLibrary(scope: SearchScope()),
      log: log(),
      ask: (messages, _) async {
        sent.add(messages.last.content);
        if (sent.length == 3) return _calls('explore', {'source': 's1'});
        return _calls('submit', {'books': <Object>[], 'summary': '完成'});
      },
    )..onCheckpoint = ((progress) => saved.add(progress.text));
    await resumed.start();
    expect(sent.last, contains('s1 的網址無法沿用'));
    final followUp = resumed.followUpProgress('已完結').text;
    for (final text in [
      ...saved,
      ...sent,
      full,
      first.log.summary,
      followUp,
      await (await resumed.log.file())!.readAsString(),
    ]) {
      expect(text, isNot(contains(_left)));
    }
    first.dispose();
    resumed.dispose();
  });

  for (final single in [true, false]) {
    test('指定${single ? '單站' : '分組'}含登入值，從第一次存就不留原文，接續與補條件都只問選取站', () async {
      const url = '$_site/api?sid=$_value';
      final selected = BookSource(
        bookSourceName: '選取站',
        bookSourceUrl: url,
        bookSourceGroup: _value,
      );
      await db.bookSourceDao.upsert(selected);
      await CookieStore().setCookie(url, 'sid=$_value');
      final original = single
          ? SearchScope.fromSource(selected)
          : SearchScope.fromGroups([_value]);
      final hits = <String>[];
      final searches = PendingSearches();
      final saved = <String>[];
      AppAiFindLibrary library(SearchScope scope) => AppAiFindLibrary(
        scope: scope,
        onSearchSettled: searches.track,
        searchLoader: (source, key, {cancelToken, page = 1}) async {
          hits.add(source.bookSourceUrl);
          return [
            SearchBook(
              bookUrl: '$_site/book',
              name: '燈下',
              author: '作者',
              origin: source.bookSourceUrl,
            ),
          ];
        },
      );
      AiRepairLog log() =>
          AiRepairLog.find(description: '燈下', directory: () async => logs);
      var round = 0;
      final first = AiFindSession(
        description: '燈下',
        depth: AiFindDepth.quick,
        scope: original.toString(),
        library: library(original),
        log: log(),
        ask: (_, _) async {
          if (++round == 1) return _calls('search', {'keyword': '燈下'});
          throw const AiServiceException('測試中斷');
        },
      )..onCheckpoint = ((progress) => saved.add(progress.text));
      await first.start();
      await searches.wait();
      await first.log.file();
      expect(first.isPaused, isTrue);
      // 「燈下」繁簡各搜一次，兩次都只送給所選的站。
      expect(hits, [url, url]);
      expect(saved, isNotEmpty);
      expect(saved, everyElement(isNot(contains(_value))));
      first.dispose();

      Future<AiFindSession> resume(String progress) async {
        round = 0;
        hits.clear();
        final run = AiFindSession.restore(
          AiFindProgress.parse(progress),
          library: (scope) => library(SearchScope(scope)),
          log: log(),
          ask: (_, _) async {
            if (++round == 1) return _calls('search', {'keyword': '燈下'});
            return _calls('submit', {'books': <Object>[], 'summary': '完成'});
          },
        )..onCheckpoint = ((progress) => saved.add(progress.text));
        await run.start();
        await searches.wait();
        await run.log.file();
        addTearDown(run.dispose);
        return run;
      }

      final paused = saved.last;
      final next = await resume(paused);
      expect(next.canFollowUp, isTrue);
      expect(hits, [url, url]);
      final extra = next.followUpProgress('結局完整').text;
      expect(extra, isNot(contains(_value)));
      await resume(extra);
      expect(hits, [url, url]);
      expect(saved, everyElement(isNot(contains(_value))));

      final legacy = jsonDecode(paused) as Map<String, dynamic>
        ..['version'] = 1
        ..['scope'] = original.toString();
      await resume(jsonEncode(legacy));
      expect(hits, [url, url]);
      legacy['scope'] = original.toString().replaceAll(_value, '«已遮蔽»');
      expect((await resume(jsonEncode(legacy))).failure, contains('重新選擇'));
      expect((round, hits.length), (0, 0));

      await db.bookSourceDao.deleteByUrl(url);
      expect((await resume(paused)).failure, contains('重新選擇'));
      expect((round, hits.length), (0, 0));
      expect((await resume(extra)).failure, contains('重新選擇'));
      expect((round, hits.length), (0, 0));
    });
  }

  Future<void> save(String url, Cookie cookie) =>
      NetworkService().cookieJar.saveFromResponse(Uri.parse(url), [cookie]);

  final writes = <String, Future<void> Function()>{
    '別的書源的 Cookie': () => CookieStore().setCookie(_other, 'sid=$_value'),
    '自己的 Cookie': () => CookieStore().setCookie(_site, 'sid=$_value'),
    '寫入後馬上刪掉的 Cookie': () async {
      await CookieStore().setCookie(_other, 'sid=$_value');
      await CookieStore().removeCookie(_other);
    },
    '寫入後馬上被蓋掉的 Cookie': () async {
      await CookieStore().setCookie(_other, 'sid=$_value');
      await CookieStore().setCookie(_other, 'sid=second-value-1');
    },
    '網站寫的 Cookie': () =>
        save('$_other/jump', Cookie('sid', _value)..path = '/'),
    '只限某個路徑的 Cookie': () =>
        save('$_other/private/1', Cookie('sid', _value)..path = '/private'),
    '只限子網域的 Cookie': () =>
        save('https://m.b.example/', Cookie('sid', _value)..path = '/'),
    '登入資料、登入標頭與書源變數': () async {
      await other.putLoginInfo(jsonEncode({'session': _value}));
      await other.putLoginHeader(jsonEncode({'X-Session': _value}));
      await other.setVariable(jsonEncode({'session': _value}));
    },
    '寫入後馬上被蓋掉的登入標頭': () async {
      await other.putLoginHeader(jsonEncode({'X-Session': _value}));
      await other.putLoginHeader(jsonEncode({'X-Session': 'second-value-1'}));
    },
  };
  for (final MapEntry(key: name, value: write) in writes.entries) {
    test('詳情途中寫入$name，照樣遮住', () async {
      final received = await find(
        intro: (_) async {
          await write();
          return '工作階段 $_value 結束';
        },
      );
      expect(received, contains('工作階段 «已遮蔽» 結束'));
    });
  }

  test('規則程式寫入的 Cookie 照樣遮住', () async {
    final received = await find(
      intro: (source) async {
        final runtime = getJavascriptRuntime();
        try {
          JsExtensions(runtime, source: source).inject();
          final result = runtime.evaluate(
            'cookie.setCookie("$_other", "sid=$_value"); "$_value";',
          );
          expect(result.isError, isFalse);
          await JsExtensions.settleWrites();
          return '工作階段 ${result.stringResult} 結束';
        } finally {
          runtime.dispose();
        }
      },
    );
    expect(received, contains('工作階段 «已遮蔽» 結束'));
  }, skip: quickJsUnavailableReason());

  test('沒有搜到書的書源寫的 Cookie 照樣遮住', () async {
    final received = await find(intro: (_) async => '', secondSearch: '霧');
    expect(received, allOf(contains('霧夜'), contains('«已遮蔽»')));
  });

  test('途中才寫入的值跨過詳情的截短處時，不留下前半段', () async {
    final received = await find(
      intro: (_) async {
        await CookieStore().setCookie(_site, 'sid=$_value');
        return '字' * (aiFindDetailIntroLength - _left.length) + _value;
      },
    );
    expect(received, contains('詳情'));
  });
}
