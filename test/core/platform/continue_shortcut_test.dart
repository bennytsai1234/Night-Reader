import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/app_lock/app_lock.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/platform/continue_shortcut.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePlatform implements ContinueShortcutPlatform {
  final List<String> calls = [];

  /// 系統收不收（在背景改太多次會拒絕）。
  bool accepts = true;

  @override
  Future<bool> show({required String label, required String bookUrl}) async {
    calls.add('$label｜$bookUrl');
    return accepts;
  }

  @override
  Future<bool> hide({required String label}) async {
    calls.add('沒有捷徑（釘著的寫$label）');
    return accepts;
  }

  @override
  Future<String?> takeOpened() async => null;

  @override
  set onOpened(VoidCallback? handler) {}
}

class _FakeLockPlatform extends Fake implements AppLockPlatform {
  @override
  Future<AppLockAuthResult> authenticate() async => AppLockAuthResult.passed;

  @override
  Future<bool> supported() async => true;

  @override
  Future<void> configure({required bool cover, required bool locked}) async {}

  @override
  Future<int?> coverId() async => null;

  @override
  void onRetryUncover(VoidCallback? retry) {}
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late BookDao books;
  late AppLock lock;
  late _FakePlatform platform;
  late ValueNotifier<String?> reading;
  late ContinueShortcut shortcut;

  Book book(String id, String name, int readAt, {bool onShelf = true}) => Book(
    bookUrl: 'https://s.example/$id',
    origin: 'https://s.example',
    name: name,
    durChapterTime: readAt,
    isInBookshelf: onShelf,
  );

  /// 等到交給系統第 [count] 次；機器忙時久一點。
  Future<void> sent(int count) async {
    final waited = Stopwatch()..start();
    while (platform.calls.length < count &&
        waited.elapsed < const Duration(seconds: 10)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await pumpEventQueue();
    expect(platform.calls, hasLength(count));
  }

  Future<void> start([Map<String, Object> prefs = const {}]) async {
    SharedPreferences.setMockInitialValues(prefs);
    final stored = await SharedPreferences.getInstance();
    lock = AppLock(platform: _FakeLockPlatform())..start(stored);
    shortcut = ContinueShortcut(
      platform: platform,
      books: books,
      prefs: stored,
      reading: reading,
      readingUrl: () => reading.value,
      lock: lock,
    )..start();
    await sent(1);
  }

  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    books = BookDao(db);
    platform = _FakePlatform();
    reading = ValueNotifier(null);
  });

  tearDown(() async {
    shortcut.dispose();
    lock.dispose();
    await db.close();
  });

  test('指著書架上最近看的那本，不算沒打開過與不在書架的', () async {
    await books.upsertAll([
      book('a', '夜航', 100),
      book('b', '雨聲', 200),
      book('c', '剛加入', 0),
      book('d', '沒加入書架', 300, onShelf: false),
    ]);
    await start();
    expect(platform.calls, ['繼續：雨聲｜https://s.example/b']);
  });

  test('移出書架改指下一本，都沒有就拿掉捷徑', () async {
    await books.upsertAll([book('a', '夜航', 100), book('b', '雨聲', 200)]);
    await start();
    await books.updateInBookshelf('https://s.example/b', false);
    await sent(2);
    await books.updateInBookshelf('https://s.example/a', false);
    await sent(3);
    expect(platform.calls.skip(1), [
      '繼續：夜航｜https://s.example/a',
      '沒有捷徑（釘著的寫繼續閱讀）',
    ]);
  });

  test('改了書名、從備份或另一台換了最近看的，捷徑跟著換', () async {
    await books.upsertAll([book('a', '夜航', 100), book('b', '雨聲', 200)]);
    await start();
    await books.writeFields(
      book('b', '雨聲', 200),
      const BooksCompanion(name: Value('雨聲（修訂）')),
    );
    await sent(2);
    await books.upsert(book('a', '夜航', 400));
    await sent(3);
    expect(platform.calls.skip(1), [
      '繼續：雨聲（修訂）｜https://s.example/b',
      '繼續：夜航｜https://s.example/a',
    ]);
  });

  test('「離開時」一選蓋住就不寫書名，選回不蓋才寫', () async {
    await books.upsert(book('a', '夜航', 100));
    await start();
    await lock.setLeaveChoice(AppLeaveChoice.coverOnly);
    // 不等下一次書有變動。
    await pumpEventQueue();
    expect(platform.calls.last, '繼續閱讀｜https://s.example/a');
    await lock.setLeaveChoice(AppLeaveChoice.none);
    await pumpEventQueue();
    expect(platform.calls, [
      '繼續：夜航｜https://s.example/a',
      '繼續閱讀｜https://s.example/a',
      '繼續：夜航｜https://s.example/a',
    ]);
  });

  test('開 App 時已經選了蓋住：從沒把書名交出去', () async {
    await books.upsert(book('a', '夜航', 100));
    await start({PreferKey.appCoverOnLeave: true});
    expect(platform.calls, ['繼續閱讀｜https://s.example/a']);
  });

  test('翻頁不更新；看別本才換，離開夜讀時補上看書時的變動', () async {
    await books.upsertAll([book('a', '夜航', 100), book('b', '雨聲', 200)]);
    await start();
    reading.value = 'https://s.example/b';
    for (var page = 1; page <= 5; page++) {
      await books.updateProgress('https://s.example/b', 0, '一', page * 100);
    }
    await books.writeFields(
      book('b', '雨聲', 200),
      const BooksCompanion(name: Value('雨聲二')),
    );
    // 平常停下 0.3 秒就會查；看著同一本時一直不查。
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(platform.calls, ['繼續：雨聲｜https://s.example/b']);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await pumpEventQueue();
    expect(platform.calls.last, '繼續：雨聲二｜https://s.example/b');
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    reading.value = 'https://s.example/a';
    await books.updateProgress('https://s.example/a', 0, '一', 100);
    await sent(3);
    expect(platform.calls.last, '繼續：夜航｜https://s.example/a');
  });

  test('系統暫時不收，下次回來或離開時再送', () async {
    await books.upsert(book('a', '夜航', 100));
    platform.accepts = false;
    await start();
    platform.accepts = true;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await pumpEventQueue();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpEventQueue();
    expect(platform.calls, hasLength(2));
  });
}
