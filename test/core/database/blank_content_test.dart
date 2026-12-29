import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';

/// 只有空白的正文打開來是空的，不能算已下載：算進去就不會再補抓。
void main() {
  late AppDatabase db;
  late ReaderChapterContentDao dao;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = db.readerChapterContentDao;
  });
  tearDown(() => db.close());

  const blanks = ['', ' ', '\t\n', '\u3000\u3000', '\u00A0', '\uFEFF'];

  Future<void> save(int i, String content) => dao.saveContent(
    contentKey: '$i',
    origin: 's',
    bookUrl: 'b',
    chapterUrl: 'c$i',
    chapterIndex: i,
    content: content,
    updatedAt: 1,
  );

  test('各種空白都不算已下載，有字的（前後帶空白也算）才算', () async {
    for (final (i, text) in [...blanks, ' 字 ', '字' * 5000].indexed) {
      await save(i, text);
    }
    expect(await dao.getStoredChapterUrls(origin: 's', bookUrl: 'b'), {
      'c${blanks.length}',
      'c${blanks.length + 1}',
    });
    for (var i = 0; i < blanks.length; i++) {
      expect(await dao.hasReadyContent(contentKey: '$i'), isFalse);
    }
    expect(await dao.hasReadyContent(contentKey: '${blanks.length}'), isTrue);
  });

  test('清單與大小用同一個條件：超過 3000 位元組直接算已下載，單章看全文', () async {
    const short = 0, long = 1, padded = 2, blankLines = 3;
    await save(short, ' ' * 3000);
    // 比三千位元組還長的空白只可能是舊版留下的：清單不讀它，打開那章照樣重抓。
    await save(long, ' ' * 3001);
    await save(padded, '${' ' * 4000}字');
    await save(blankLines, '\n' * 40);
    const listed = {'c$long', 'c$padded'};
    expect(await dao.getStoredChapterUrls(origin: 's', bookUrl: 'b'), listed);
    expect(await dao.getStoredContentBytes(origin: 's', bookUrl: 'b'), {
      'c$long': 3001,
      'c$padded': 4003,
    });
    for (final i in [short, long, blankLines]) {
      expect(await dao.hasReadyContent(contentKey: '$i'), isFalse);
      expect((await dao.getEntry(contentKey: '$i'))?.isReadable, isFalse);
    }
    expect(await dao.hasReadyContent(contentKey: '$padded'), isTrue);
  });

  test('前後夾著全形空白或零寬字但有字、只有圖片、只有標記的都算有內容', () async {
    const texts = [
      '\u3000字\uFEFF',
      '\uFEFF\u3000字',
      '<img src="x"/>',
      '<br/>',
      '\u200B',
      '\u200D',
    ];
    for (final (i, text) in texts.indexed) {
      await save(i, text);
      expect(await dao.hasReadyContent(contentKey: '$i'), isTrue);
      expect((await dao.getEntry(contentKey: '$i'))?.isReadable, isTrue);
    }
    expect(await dao.getStoredChapterUrls(origin: 's', bookUrl: 'b'), {
      for (var i = 0; i < texts.length; i++) 'c$i',
    });
  });

  test('章節改網址：讀得到的跟著搬，讀不到的不搬也不蓋掉新網址那份', () async {
    String key(String url) => ReaderChapterContentDao.contentKey(
      origin: 's',
      bookUrl: 'b',
      chapterUrl: url,
    );
    Future<void> put(String url, String content) => dao.saveContent(
      contentKey: key(url),
      origin: 's',
      bookUrl: 'b',
      chapterUrl: url,
      chapterIndex: 0,
      content: content,
      updatedAt: 1,
    );
    // 開頭是控制字元、後面有字的，清單算已下載，改網址時也要跟著搬。
    await put('nul', '\u0000字');
    await put('text', ' 字 ');
    await put('blank', ' \u3000\n');
    await put('blank-new', '新網址的正文');
    await dao.moveChapters(
      origin: 's',
      bookUrl: 'b',
      moved: {
        for (final url in ['nul', 'text', 'blank'])
          url: (url: '$url-new', index: 1),
      },
    );
    expect(await dao.getContent(contentKey: key('nul-new')), '\u0000字');
    expect(await dao.getContent(contentKey: key('text-new')), ' 字 ');
    expect(await dao.getContent(contentKey: key('blank-new')), '新網址的正文');
    expect(await dao.getStoredChapterUrls(origin: 's', bookUrl: 'b'), {
      'nul-new',
      'text-new',
      'blank-new',
    });
  });

  test('補抓到的正文換掉存著的空白，不換掉有字的', () async {
    Future<bool> fill(int i) => dao.fillContent(
      contentKey: '$i',
      origin: 's',
      bookUrl: 'b',
      chapterUrl: 'c$i',
      chapterIndex: i,
      content: '補抓到的',
      updatedAt: 2,
    );
    await save(0, '\u3000\n');
    await save(1, '原有的');
    expect(await fill(0), isTrue);
    expect(await fill(1), isFalse);
    expect(await dao.getContent(contentKey: '0'), '補抓到的');
    expect(await dao.getContent(contentKey: '1'), '原有的');
  });
}
