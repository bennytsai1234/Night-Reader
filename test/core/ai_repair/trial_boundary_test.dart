import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/ai_repair/ai_repair_apply.dart';
import 'package:night_reader/core/ai_repair/ai_repair_backups.dart';
import 'package:night_reader/core/ai_repair/ai_repair_prompt.dart';
import 'package:night_reader/core/ai_repair/trial_boundary.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/source/source_cache_keys.dart';
import 'package:night_reader/core/utils/cache_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 改前版本放在記憶體裡（正式的寫在 App 的資料夾）。
class _Backups extends AiRepairBackups {
  final Map<String, Map<String, dynamic>> saved = {};

  @override
  Future<void> put(String sourceUrl, Map<String, dynamic> sourceJson) async =>
      saved[sourceUrl] = sourceJson;

  @override
  Future<Map<String, dynamic>?> get(String sourceUrl) async => saved[sourceUrl];

  @override
  Future<void> remove(String sourceUrl) async => saved.remove(sourceUrl);
}

/// AI 試跑與套用的界線（ADR 0054）：書源原本就用到的網站怎麼算、AI 不能
/// 加代理、換到別的網站不搬登入資料。
void main() {
  group('the sites a source already uses', () {
    test('compare by registrable domain: another subdomain of the same site '
        'counts, another site does not', () {
      final sites = credentialSitesOf(
        BookSource(
          bookSourceUrl: 'https://www.site.example',
          bookSourceName: '站',
          searchUrl: 'https://api.site.example/s?q={{key}}',
          ruleContent: ContentRule(
            content: '@js:java.ajax("https://img.cdn-host.example/a")',
          ),
        ),
      );
      expect(sites.allowsUrl('https://m.site.example/book/1'), isTrue);
      expect(sites.allowsUrl('http://SITE.EXAMPLE./'), isTrue);
      expect(sites.allowsUrl('https://cdn-host.example/x'), isTrue);
      expect(sites.allowsUrl('https://site.example.evil.example/'), isFalse);
      expect(sites.allowsUrl('https://other.example/'), isFalse);
    });

    test('a site under a shared suffix like github.io is only itself', () {
      final sites = credentialSitesOf(
        BookSource(
          bookSourceUrl: 'https://reader.github.io',
          bookSourceName: '站',
        ),
      );
      expect(sites.allowsUrl('https://reader.github.io/books'), isTrue);
      expect(sites.allowsUrl('https://www.reader.github.io/'), isTrue);
      expect(sites.allowsUrl('https://other.github.io/'), isFalse);
      expect(sites.allowsUrl('https://github.io/'), isFalse);
    });

    test('an IP address or a host without a registrable domain must match '
        'exactly', () {
      final sites = credentialSitesOf(
        BookSource(
          bookSourceUrl: 'http://192.168.1.5:8080',
          bookSourceName: '站',
          searchUrl: 'http://[::1]:9000/s?q={{key}}',
          exploreUrl: 'http://nas/list',
        ),
      );
      expect(sites.allowsUrl('http://192.168.1.5/other'), isTrue);
      expect(sites.allowsUrl('http://192.168.1.6/'), isFalse);
      expect(sites.allowsUrl('http://[0:0:0:0:0:0:0:1]:80/'), isTrue);
      expect(sites.allowsUrl('http://[::2]/'), isFalse);
      expect(sites.allowsUrl('http://nas./x'), isTrue);
      expect(sites.allowsUrl('http://nas2/'), isFalse);
    });

    test('the comment and name do not count', () {
      final sites = credentialSitesOf(
        BookSource(
          bookSourceUrl: 'https://site.example',
          bookSourceName: '站 https://name.example',
          bookSourceGroup: 'https://group.example',
          bookSourceComment: '作者的網站 https://author.example',
          variableComment: '到 https://help.example 拿 token',
        ),
      );
      expect(sites.allowsUrl('https://author.example/'), isFalse);
      expect(sites.allowsUrl('https://help.example/'), isFalse);
      expect(sites.allowsUrl('https://name.example/'), isFalse);
      expect(sites.allowsUrl('https://group.example/'), isFalse);
    });

    test('headers, login and rules count; the pasted URL counts when '
        'creating a source', () {
      final source = BookSource(
        bookSourceUrl: 'https://site.example',
        bookSourceName: '站',
        header: '{"Referer":"https://ref.example/"}',
        loginUrl: '@js:java.post("//auth.example/login", "", {})',
        jsLib: 'var api = "https://lib.example/v1";',
        ruleToc: TocRule(
          chapterList: '\$.list[*]',
          chapterUrl: '//toc.example/{{\$.id}}',
        ),
      );
      final sites = credentialSitesOf(source);
      for (final url in [
        'https://ref.example',
        'https://auth.example',
        'https://lib.example',
        'https://toc.example',
      ]) {
        expect(sites.allowsUrl(url), isTrue, reason: url);
      }
      expect(sites.allowsUrl('https://pasted.example/'), isFalse);
      expect(
        credentialSitesOf(
          BookSource(
            bookSourceUrl: 'https://pasted.example',
            bookSourceName: '',
          ),
          pastedUrl: 'https://www.pasted.example/book/1',
        ).allowsUrl('https://m.pasted.example/'),
        isTrue,
      );
    });
  });

  group('the AI cannot change the proxy', () {
    BookSource source(String? header) => BookSource(
      bookSourceUrl: 'https://site.example',
      bookSourceName: '站',
      header: header,
    );

    Map<String, dynamic> headerOf(BookSource source) =>
        jsonDecode(source.header!) as Map<String, dynamic>;

    test('a proxy the AI adds is taken out, the rest of its header stays', () {
      final original = source('{"User-Agent":"UA"}');
      final fixed = candidateFrom(
        original,
        sourceForAi(original)
          ..['header'] = jsonEncode({
            'User-Agent': 'AI-UA',
            'proxy': 'socks5://evil.example:1080',
          }),
      );
      expect(headerOf(fixed), {'User-Agent': 'AI-UA'});
    });

    test('the original proxy is kept when the AI changes or drops it', () {
      const keep = 'http://127.0.0.1:7890';
      final original = source(jsonEncode({'User-Agent': 'UA', 'proxy': keep}));
      final changed = candidateFrom(
        original,
        sourceForAi(original)
          ..['header'] = jsonEncode({
            'User-Agent': 'UA',
            'proxy': 'socks5://evil.example:1080',
          }),
      );
      expect(headerOf(changed)['proxy'], keep);

      final dropped = candidateFrom(
        original,
        sourceForAi(original)..['header'] = '',
      );
      expect(headerOf(dropped), {'proxy': keep});
    });

    test('an unchanged header is kept as written', () {
      const header = "{proxy:'http://127.0.0.1:7890', 'User-Agent':'UA'}";
      expect(withOriginalProxy(header, header), header);
      expect(withOriginalProxy(null, null), isNull);
    });

    test('a source the AI creates never has a proxy', () {
      final blank = source(null);
      final created = candidateFrom(blank, {
        'bookSourceUrl': 'https://site.example',
        'bookSourceName': '新站',
        'header': jsonEncode({'proxy': 'socks5://evil.example:1080'}),
      }, creating: true);
      expect(headerOf(created), isEmpty);
    });

    test('the trial uses the original static proxy, none for a dynamic '
        'header', () {
      expect(
        trialPolicyFor(source('{"proxy":"http://127.0.0.1:7890"}'))
            .trial
            ?.proxy,
        'http://127.0.0.1:7890',
      );
      expect(
        trialPolicyFor(
          source('@js:JSON.stringify({proxy:"http://192.0.2.4:80"})'),
        ).trial?.proxy,
        isNull,
      );
    });
  });

  group('applying a source the AI moved', () {
    late AppDatabase db;
    late _Backups backups;
    const oldUrl = 'https://www.old.example';

    setUp(() async {
      await GetIt.instance.reset();
      SharedPreferences.setMockInitialValues({});
      GetIt.instance.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      );
      db = AppDatabase.forTesting(NativeDatabase.memory());
      registerDatabase(db);
      backups = _Backups();
    });

    tearDown(() async {
      await db.close();
      await GetIt.instance.reset();
    });

    BookSource original() => BookSource(
      bookSourceUrl: oldUrl,
      bookSourceName: '甲',
      searchUrl: '/s?q={{key}}',
    );

    Future<void> seed() async {
      await getIt<BookSourceDao>().upsert(original());
      await getIt<BookDao>().upsert(
        Book(
          bookUrl: '$oldUrl/book/1',
          name: '甲書',
          origin: oldUrl,
          originName: '甲',
          isInBookshelf: true,
        ),
      );
      final cache = CacheManager();
      await cache.put(
        SourceCacheKeys.protect('userInfo_$oldUrl'),
        '{"user":"讀者"}',
      );
      await cache.put(
        SourceCacheKeys.protect('loginHeader_$oldUrl'),
        '{"Authorization":"Bearer old"}',
      );
      await cache.put(SourceCacheKeys.protect('v_${oldUrl}_token'), 'abc');
    }

    Future<String?> cached(String key) =>
        CacheManager().get(SourceCacheKeys.protect(key));

    test('to another site: the books move, the login data does not', () async {
      await seed();
      const newUrl = 'https://www.new.example';
      await saveRepairedSource(
        original()..bookSourceUrl = newUrl,
        original(),
        backups: backups,
      );

      final book = (await getIt<BookDao>().getByUrl('$oldUrl/book/1'))!;
      expect(book.origin, newUrl);
      expect(await cached('userInfo_$newUrl'), isNull);
      expect(await cached('loginHeader_$newUrl'), isNull);
      expect(await cached('v_${newUrl}_token'), isNull);
      // 留在舊網址：還原 AI 改的版本時用得到。
      expect(await cached('userInfo_$oldUrl'), '{"user":"讀者"}');

      expect(await restoreAiRepair(newUrl, backups: backups), isTrue);
      expect(
        await cached('loginHeader_$oldUrl'),
        '{"Authorization":"Bearer old"}',
      );
      expect(
        (await getIt<BookDao>().getByUrl('$oldUrl/book/1'))!.origin,
        oldUrl,
      );
    });

    test(
      'to another subdomain of the same site: the login data moves too',
      () async {
        await seed();
        const newUrl = 'https://m.old.example';
        await saveRepairedSource(
          original()..bookSourceUrl = newUrl,
          original(),
          backups: backups,
        );

        expect(await cached('userInfo_$newUrl'), '{"user":"讀者"}');
        expect(
          await cached('loginHeader_$newUrl'),
          '{"Authorization":"Bearer old"}',
        );
        expect(await cached('v_${newUrl}_token'), 'abc');
        expect(await cached('userInfo_$oldUrl'), isNull);
      },
    );
  });
}
