import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/ai_repair/source_repair_batch.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/background_jobs.dart';
import '../../support/source_daos.dart';
import '../../support/source_manager_fixture.dart';

/// 讀出書源之後、寫回之前，別處（同步、書源編輯）剛好也來寫。
class _RacingDao extends BookSourceDao {
  _RacingDao(super.db);
  Future<void> Function()? onRead;
  Future<void>? other;

  @override
  Future<List<BookSource>> getByUrls(Iterable<String> urls) async {
    final sources = await super.getByUrls(urls);
    final race = onRead;
    onRead = null;
    // 別處的寫入不在這裡的交易裡。
    if (race != null) other = Zone.root.run(race);
    return sources;
  }
}

void main() {
  final checkedAt = DateTime(2026, 11, 11).millisecondsSinceEpoch;
  late AppDatabase db;
  late _RacingDao dao;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = _RacingDao(db);
    GetIt.instance.registerSingleton<BookSourceDao>(dao);
    GetIt.instance.registerLazySingleton<CheckSourceService>(
      CheckSourceService.new,
    );

    await dao.upsertAll([
      BookSource(
        bookSourceUrl: 'https://quarantined.example',
        bookSourceName: '隔離書源',
        bookSourceGroup:
            '精選,$abnormalSourceGroupTag,$quarantineSourceGroupTag,$timeoutSourceGroupTag',
        bookSourceComment: '// Error: 校驗超時或來源響應過慢\n\n作者的說明',
      ),
      BookSource(
        bookSourceUrl: 'https://login.example',
        bookSourceName: '登入書源',
        bookSourceGroup: '$abnormalSourceGroupTag,$loginRequiredSourceGroupTag',
        bookSourceComment: '// Error: 正文需要登入後閱讀',
        lastCheckTime: checkedAt,
      ),
      BookSource(
        bookSourceUrl: 'https://clean.example',
        bookSourceName: '正常書源',
        bookSourceGroup: '精選',
        lastCheckTime: checkedAt,
      ),
    ]);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  test('counts as loading while the page is still sliding in', () async {
    final entrance = Completer<void>();
    final provider = SourceManagerProvider(entrance: entrance.future);
    addTearDown(provider.dispose);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    // 還沒讀書源：不能當成「尚未加入書源」。
    expect(provider.isLoading, isTrue);

    entrance.complete();
    while (provider.isLoading) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(provider.totalSourceCount, 3);
  });

  test(
    'clearing every mark restores marked sources and keeps user data',
    () async {
      final provider = await loadedSourceManager();

      expect(await provider.clearCheckMarks(), 2);

      final quarantined = (await dao.getByUrl('https://quarantined.example'))!;
      expect(quarantined.groupTags, {'精選'});
      expect(quarantined.bookSourceComment, '作者的說明');
      expect(quarantined.isSearchEnabledByRuntime, isTrue);
      expect(quarantined.isReadingEnabledByRuntime, isTrue);

      final login = (await dao.getByUrl('https://login.example'))!;
      expect(login.bookSourceGroup, isNull);
      expect(login.runtimeHealth.cleanupCandidate, isFalse);

      expect(provider.groups, ['精選']);
    },
  );

  test(
    'an AI-confirmed unstable website is removable until marks are cleared',
    () async {
      final source = BookSource(
        bookSourceUrl: 'https://unstable.example',
        bookSourceName: '不穩定網站',
        bookSourceGroup: '精選,$searchBrokenSourceGroupTag',
        bookSourceComment: '// Error: 舊的搜尋失效\n\n作者的說明',
      );
      await dao.upsert(source);
      await markAiUnfixable(source, 'site_unstable');

      final marked = (await dao.getByUrl(source.bookSourceUrl))!;
      expect(marked.hasGroupTag(aiUnfixableSourceGroupTag), isTrue);
      expect(marked.hasGroupTag(unstableSourceGroupTag), isTrue);
      expect(marked.runtimeHealth.cleanupCandidate, isTrue);
      expect(marked.runtimeHealth.quarantined, isTrue);
      expect(marked.errorComment, contains('網站不穩定'));
      expect(marked.bookSourceComment, contains('作者的說明'));
      expect(marked.hasGroupTag(searchBrokenSourceGroupTag), isFalse);

      final provider = await loadedSourceManager();
      expect(await provider.clearCheckMarks({source.bookSourceUrl}), 1);
      final cleared = (await dao.getByUrl(source.bookSourceUrl))!;
      expect(cleared.runtimeHealth.cleanupCandidate, isFalse);
      expect(cleared.hasGroupTag(aiUnfixableSourceGroupTag), isFalse);
      expect(cleared.bookSourceGroup, '精選');
      expect(cleared.bookSourceComment, '作者的說明');
    },
  );

  test('only an unstable discovery page is recorded as such: the source goes '
      'back to search and reading', () async {
    final source =
        BookSource(
            bookSourceUrl: 'https://discovery.example',
            bookSourceName: '發現頁不穩定',
            bookSourceGroup: '精選',
            bookSourceComment: '作者的說明',
          )
          // 以前的校驗與 AI 誤標的。
          ..addHealthGroups(upstreamHealth(unstableSourceGroupTag))
          ..addGroup(aiUnfixableSourceGroupTag)
          ..addErrorComment('AI：網站不穩定，無法修復');
    await dao.upsert(source);

    await markAiUnfixable(source, 'discovery_unstable');

    final marked = (await dao.getByUrl(source.bookSourceUrl))!;
    expect(marked.groupTags, {
      '精選',
      abnormalSourceGroupTag,
      discoveryBrokenSourceGroupTag,
    });
    expect(marked.isSearchEnabledByRuntime, isTrue);
    expect(marked.isReadingEnabledByRuntime, isTrue);
    expect(marked.runtimeHealth.cleanupCandidate, isFalse);
    expect(marked.errorComment, contains('只有發現頁不穩定'));
    expect(marked.bookSourceComment, contains('作者的說明'));
  });

  test('clearing marks neither writes over rules changed elsewhere meanwhile '
      'nor brings back a source deleted meanwhile', () async {
    final provider = await loadedSourceManager();
    dao.onRead = () async {
      await db.customStatement(
        "UPDATE book_sources SET searchUrl = '/new?q={{key}}' "
        "WHERE bookSourceUrl = 'https://quarantined.example'",
      );
      await db.customStatement(
        "DELETE FROM book_sources WHERE bookSourceUrl = 'https://login.example'",
      );
    };

    await provider.clearCheckMarks();
    await dao.other;

    final quarantined = (await dao.getByUrl('https://quarantined.example'))!;
    expect(quarantined.searchUrl, '/new?q={{key}}');
    expect(quarantined.runtimeHealth.quarantined, isFalse);
    expect(await dao.getByUrl('https://login.example'), isNull);
  });

  test('clearing the selected sources leaves the others marked', () async {
    final provider = await loadedSourceManager();

    expect(await provider.clearCheckMarks({'https://login.example'}), 1);

    final login = (await dao.getByUrl('https://login.example'))!;
    expect(login.bookSourceGroup, isNull);
    final quarantined = (await dao.getByUrl('https://quarantined.example'))!;
    expect(quarantined.runtimeHealth.quarantined, isTrue);
  });

  test('clearing marks also forgets when the source was checked, so a batch '
      'repair checks it again', () async {
    final provider = await loadedSourceManager();

    await provider.clearCheckMarks();

    expect((await dao.getByUrl('https://login.example'))!.lastCheckTime, 0);
    // 沒有標記可清的書源，那次校驗的結論照樣算數。
    expect(
      (await dao.getByUrl('https://clean.example'))!.lastCheckTime,
      checkedAt,
    );
  });

  test('a check after logging in waits out a repair running in the '
      'background', () async {
    final provider = await loadedSourceManager();
    final job = IdleBackgroundJob();
    BackgroundWork.instance.begin(
      job,
      const BackgroundWorkStatus(title: '修書源', text: '', progress: 0),
    );
    addTearDown(() => BackgroundWork.instance.end(job));
    var changes = 0;
    provider.addListener(() => changes++);

    await provider.checkSource('https://login.example');

    expect(changes, 0);
    expect(provider.checkService.isChecking, isFalse);
  });

  test(
    'closing the source manager leaves the shared check service alive',
    () async {
      final first = SourceManagerProvider(entrance: Future<void>.value());
      final service = first.checkService;
      first.dispose();

      final second = SourceManagerProvider(entrance: Future<void>.value());
      addTearDown(second.dispose);

      expect(second.checkService, same(service));
      expect(service.isChecking, isFalse);
    },
  );

  test(
    'error lines go even when the comment uses single line breaks',
    () async {
      await dao.upsertAll([
        BookSource(
          bookSourceUrl: 'https://error-first.example',
          bookSourceName: '錯誤在前',
          bookSourceComment: '// Error: 舊錯誤\n作者說明',
        ),
        BookSource(
          bookSourceUrl: 'https://error-last.example',
          bookSourceName: '錯誤在後',
          bookSourceComment: '作者說明\n// Error: 舊錯誤',
        ),
      ]);
      final provider = await loadedSourceManager();

      await provider.clearCheckMarks({
        'https://error-first.example',
        'https://error-last.example',
      });

      expect(
        (await dao.getByUrl('https://error-first.example'))!.bookSourceComment,
        '作者說明',
      );
      expect(
        (await dao.getByUrl('https://error-last.example'))!.bookSourceComment,
        '作者說明',
      );
    },
  );

  test(
    'a background reload that overtakes the first load finishes it',
    () async {
      final gated = GatedSourceDao(db)..gate = Completer<void>();
      GetIt.instance.unregister<BookSourceDao>();
      GetIt.instance.registerSingleton<BookSourceDao>(gated);

      final provider = SourceManagerProvider(entrance: Future<void>.value());
      addTearDown(provider.dispose);
      final countsSeen = <int>[];
      provider.addListener(() => countsSeen.add(provider.totalSourceCount));
      // 進場（這裡已經完成）之後才開始初次載入。
      await Future<void>.delayed(Duration.zero);
      expect(provider.isLoading, isTrue);

      // 校驗結束時在背景重新讀取，蓋過還沒讀完的初次載入。
      final reload = provider.loadSources(showLoading: false);
      gated.gate!.complete();
      await reload;

      expect(provider.isLoading, isFalse);
      expect(provider.isMutationBusy, isFalse);
      expect(countsSeen.last, 3);
    },
  );
}
