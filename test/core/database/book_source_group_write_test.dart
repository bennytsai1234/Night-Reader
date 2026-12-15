import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';

void main() {
  late AppDatabase db;
  late BookSourceDao dao;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = BookSourceDao(db);
  });

  tearDown(() => db.close());

  BookSource source(
    String url, {
    String? group,
    int type = 0,
    bool discoverable = true,
  }) => BookSource(
    bookSourceUrl: url,
    bookSourceName: url,
    bookSourceType: type,
    bookSourceGroup: group,
    enabledExplore: discoverable,
    exploreUrl: discoverable ? '/explore' : null,
    jsLib: 'function preserve() {}',
    ruleSearch: SearchRule(bookList: '.books', name: '.name'),
  );

  test(
    'membership changes update only the group field from current data',
    () async {
      final original = source('https://novel.example', group: '原有,異常');
      await dao.upsert(original);

      await dao.updateGroupMembershipByUrls(
        addUrls: {original.bookSourceUrl},
        group: '常用 書源',
      );

      final saved = (await dao.getByUrl(original.bookSourceUrl))!;
      expect(saved.groupTags, {'原有', '異常', '常用 書源'});
      expect(saved.jsLib, original.jsLib);
      expect(saved.ruleSearch?.bookList, '.books');
      expect(saved.ruleSearch?.name, '.name');
    },
  );

  test(
    'discovery editing changes only current discoverable members in its kind',
    () async {
      final novel = source('https://novel.example', group: '常用,別組');
      final comic = source('https://comic.example', group: '常用', type: 2);
      final hidden = source(
        'https://hidden.example',
        group: '常用',
        discoverable: false,
      );
      final outsideSnapshot = source('https://late.example', group: '常用');
      await dao.upsertAll([novel, comic, hidden, outsideSnapshot]);

      await dao.updateGroupMembershipByUrls(
        discoveryKind: BookSourceKind.novel,
        group: '常用',
        removeUrls: {
          novel.bookSourceUrl,
          comic.bookSourceUrl,
          hidden.bookSourceUrl,
        },
      );

      expect((await dao.getByUrl(novel.bookSourceUrl))!.groupTags, {'別組'});
      expect((await dao.getByUrl(comic.bookSourceUrl))!.groupTags, {'常用'});
      expect((await dao.getByUrl(hidden.bookSourceUrl))!.groupTags, {'常用'});
      expect((await dao.getByUrl(outsideSnapshot.bookSourceUrl))!.groupTags, {
        '常用',
      });

      await dao.updateGroupMembershipByUrls(
        discoveryKind: BookSourceKind.novel,
        group: '常用',
        addUrls: {novel.bookSourceUrl},
      );
      expect((await dao.getByUrl(novel.bookSourceUrl))!.groupTags, {
        '別組',
        '常用',
      });
    },
  );

  test('adding a discovery group rechecks kind and discoverability', () async {
    final novel = source('https://novel.example', group: '原有');
    final comic = source('https://comic.example', type: 2);
    final hidden = source('https://hidden.example', discoverable: false);
    await dao.upsertAll([novel, comic, hidden]);

    await dao.updateGroupMembershipByUrls(
      discoveryKind: BookSourceKind.novel,
      group: '新組',
      addUrls: {novel.bookSourceUrl, comic.bookSourceUrl, hidden.bookSourceUrl},
    );

    expect((await dao.getByUrl(novel.bookSourceUrl))!.groupTags, {'原有', '新組'});
    expect((await dao.getByUrl(comic.bookSourceUrl))!.groupTags, isEmpty);
    expect((await dao.getByUrl(hidden.bookSourceUrl))!.groupTags, isEmpty);
  });

  test('a lost replacement does not remove the last original member', () async {
    final original = source('https://a.example', group: '常用');
    final hidden = source('https://b.example', discoverable: false);
    await dao.upsertAll([original, hidden]);
    await expectLater(
      dao.updateGroupMembershipByUrls(
        group: '常用',
        discoveryKind: BookSourceKind.novel,
        removeUrls: {original.bookSourceUrl},
        addUrls: {hidden.bookSourceUrl},
        selectedUrls: {hidden.bookSourceUrl},
      ),
      throwsStateError,
    );
    expect((await dao.getByUrl(original.bookSourceUrl))!.groupTags, {'常用'});
    expect((await dao.getByUrl(hidden.bookSourceUrl))!.groupTags, isEmpty);
  });

  test('special check marks cannot be created as user groups', () async {
    final original = source('https://novel.example');
    await dao.upsert(original);

    await expectLater(
      dao.updateGroupMembershipByUrls(
        addUrls: {original.bookSourceUrl},
        group: '異常',
      ),
      throwsArgumentError,
    );
    expect((await dao.getByUrl(original.bookSourceUrl))!.groupTags, isEmpty);
  });

  test('automatic labels cannot be used for user groups', () {
    for (final name in ['AI 修不好', '搜尋失效', '校验超时', '異常', '需要登入']) {
      expect(sourceGroupNameError(name), isNotNull);
    }
    expect(sourceGroupNameError('科幻 小說'), isNull);
  });

  test('renaming a group keeps other labels and their order', () async {
    final original = source('https://novel.example', group: '第一組,舊名稱,最後一組');
    await dao.upsert(original);

    await dao.renameGroup('舊名稱', '新名稱');

    expect(
      (await dao.getByUrl(original.bookSourceUrl))!.bookSourceGroup,
      '第一組,新名稱,最後一組',
    );
  });
}
