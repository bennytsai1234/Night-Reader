import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/background_work/background_work.dart';

/// 換掉 Android 那一半，看系統實際收到什麼。只驗 Dart 這邊的協定；
/// 前景服務與通知本身（`BackgroundWorkService.kt`）在這裡跑不到。
class _FakePlatform implements BackgroundWorkPlatform {
  final List<String> calls = [];
  void Function(String action)? handler;

  @override
  Future<bool> show(BackgroundWorkStatus status) async {
    calls.add('show ${status.title}｜${status.text}｜${status.permille}');
    return true;
  }

  @override
  Future<void> hide() async => calls.add('hide');

  @override
  set onAction(void Function(String action)? value) => handler = value;
}

class _Job implements BackgroundJob {
  _Job({this.onPause});

  final VoidCallback? onPause;
  int pauses = 0;
  int stops = 0;
  int opens = 0;

  @override
  void pauseFromSystem() {
    pauses++;
    onPause?.call();
  }

  @override
  void endFromSystem() => stops++;

  @override
  void openFromNotification() => opens++;
}

const _start = BackgroundWorkStatus(
  title: '校驗書源',
  text: '第 0／4 個',
  progress: 0,
);

const _switching = BackgroundWorkStatus(title: '自動換源', text: '正在找替代的書源');

Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late _FakePlatform platform;
  late BackgroundWork work;
  late int permissionAsks;

  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    platform = _FakePlatform();
    permissionAsks = 0;
    work = BackgroundWork(
      platform: platform,
      requestPermission: () async => permissionAsks++,
    );
    addTearDown(work.dispose);
  });

  /// 假時鐘的測試裡重建一份：[setUp] 建的那份排的工作不跟著 `pump` 走。
  void useFakeClock() {
    work = BackgroundWork(platform: platform);
    addTearDown(work.dispose);
  }

  test('one job at a time: a second one is refused until the first ends', () {
    final first = _Job();
    final second = _Job();

    expect(work.begin(first, _start), isTrue);
    expect(work.isBusy, isTrue);
    expect(work.begin(second, _start), isFalse);
    expect(work.current, same(first));

    work.end(first);
    expect(work.isBusy, isFalse);
    expect(work.begin(second, _start), isTrue);
  });

  testWidgets('the notification is updated only when what it shows changes', (
    tester,
  ) async {
    useFakeClock();
    final job = _Job();
    work.begin(job, _start);
    await tester.pump(BackgroundWork.progressInterval);
    work.update(job, _start);
    // 同一個千分位：進度條畫不出差別，不重送。
    work.update(
      job,
      const BackgroundWorkStatus(
        title: '校驗書源',
        text: '第 0／4 個',
        progress: 0.0001,
      ),
    );
    await tester.pump(BackgroundWork.progressInterval);
    work.update(
      job,
      const BackgroundWorkStatus(
        title: '校驗書源',
        text: '第 1／4 個',
        progress: 0.25,
      ),
    );
    await tester.pump();
    work.end(job);
    await tester.pump();

    expect(platform.calls, [
      'show 校驗書源｜第 0／4 個｜0',
      'show 校驗書源｜第 1／4 個｜250',
      'hide',
    ]);
  });

  testWidgets('校驗六百個書源，通知一秒最多更新一次，最後的進度不漏；按暫停馬上換字', (tester) async {
    useFakeClock();
    BackgroundWorkStatus checked(int done) => BackgroundWorkStatus(
      title: '校驗書源',
      text: '第 $done／600 個',
      progress: done / 600,
      pausable: true,
    );
    final job = _Job();
    work.begin(job, checked(0));
    // 一秒做完二十個，做到一半停下來等慢的書源。
    for (var done = 1; done <= 300; done++) {
      work.update(job, checked(done));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(BackgroundWork.progressInterval);

    expect(platform.calls.length, lessThanOrEqualTo(17));
    expect(platform.calls.last, 'show 校驗書源｜第 300／600 個｜500');

    work.update(job, checked(301));
    await tester.pump();
    work.update(job, checked(302));
    work.update(
      job,
      const BackgroundWorkStatus.settling(
        '校驗書源',
        pausing: true,
        progress: 302 / 600,
      ),
    );
    await tester.pump();
    expect(platform.calls.last, 'show 校驗書源｜正在暫停…｜503');

    // 還在暫停就按了結束：一樣馬上換字。
    work.update(
      job,
      const BackgroundWorkStatus.settling(
        '校驗書源',
        pausing: false,
        progress: 302 / 600,
      ),
    );
    await tester.pump();
    expect(platform.calls.last, 'show 校驗書源｜正在結束…｜503');

    work.end(job);
    await tester.pump(BackgroundWork.progressInterval);
    expect(platform.calls.last, 'hide');
  });

  test('changes made before the last one was sent go out as one', () async {
    final job = _Job();
    work.begin(job, _start);
    for (var done = 1; done <= 3; done++) {
      work.update(
        job,
        BackgroundWorkStatus(
          title: '校驗書源',
          text: '第 $done／4 個',
          progress: done / 4,
        ),
      );
    }
    await _flush();

    expect(platform.calls, ['show 校驗書源｜第 3／4 個｜750']);
  });

  test('an update that arrives after the job ended does not bring the '
      'notification back', () async {
    final job = _Job();
    work.begin(job, _start);
    await _flush();
    work.end(job);
    work.update(
      job,
      const BackgroundWorkStatus(title: '校驗書源', text: '第 4／4 個', progress: 1),
    );
    await _flush();

    expect(platform.calls, ['show 校驗書源｜第 0／4 個｜0', 'hide']);
  });

  test('a job without a known total has no progress bar', () async {
    final job = _Job();
    work.begin(
      job,
      const BackgroundWorkStatus(title: 'AI 修復 · 範例書閣', text: '第 3 輪'),
    );
    await _flush();

    expect(platform.calls, ['show AI 修復 · 範例書閣｜第 3 輪｜null']);
  });

  test('notification permission is asked before the first job only', () async {
    final first = _Job();
    work.begin(first, _start);
    await _flush();
    work.end(first);
    work.begin(_Job(), _start);
    await _flush();

    expect(permissionAsks, 1);
  });

  test('pause, end and a tap on the notification go to the running job', () {
    final job = _Job();
    work.begin(job, _start);

    platform.handler!('pause');
    platform.handler!('end');
    platform.handler!('open');
    expect(job.pauses, 1);
    expect(job.stops, 1);
    expect(job.opens, 1);

    work.end(job);
    platform.handler!('end');
    platform.handler!('pause');
    expect(job.stops, 1, reason: '做完了，晚到的結束不送');
    expect(job.pauses, 1, reason: '做完了，晚到的暫停不送');
  });

  test('the notification gets pause only from a job that can pause, and no '
      'buttons while it is pausing or ending', () {
    expect(_start.actions, ['end']);
    expect(
      const BackgroundWorkStatus(
        title: 'AI 找書',
        text: '第 1 輪',
        pausable: true,
      ).actions,
      ['pause', 'end'],
    );
    expect(
      const BackgroundWorkStatus.settling('AI 找書', pausing: true).actions,
      isEmpty,
    );
    expect(
      const BackgroundWorkStatus.settling('AI 找書', pausing: true).text,
      '正在暫停…',
    );
    expect(
      const BackgroundWorkStatus.settling('校驗書源', pausing: false).text,
      '正在結束…',
    );
  });

  test('opening the app clears a notification left by an engine that was '
      'torn down, but not one a running job owns', () async {
    work.clearLeftover();
    await _flush();
    expect(platform.calls, ['hide']);

    final job = _Job();
    work.begin(job, _start);
    await _flush();
    platform.calls.clear();
    work.clearLeftover();
    await _flush();
    expect(platform.calls, isEmpty);
  });

  test('a queued job starts when the running one ends, and the notification '
      'changes over without being taken down', () async {
    // 自動換源排在別件後面（ADR 0069）：收掉再開的話，夜讀不在前景時
    // Android 不讓它重開前景服務。
    final first = _Job();
    final queued = _Job();
    work.begin(first, _start);
    await _flush();
    var started = false;
    unawaited(
      work.beginAfterCurrent(queued, _switching).then((_) {
        started = true;
      }),
    );
    await _flush();
    expect(started, isFalse);
    expect(work.current, same(first));
    expect(work.begin(_Job(), _start), isFalse, reason: '排隊的也佔著位置');

    platform.calls.clear();
    work.end(first);
    await _flush();
    expect(started, isTrue);
    expect(work.current, same(queued));
    expect(platform.calls, ['show 自動換源｜正在找替代的書源｜null']);

    work.end(queued);
    await _flush();
    expect(work.isBusy, isFalse);
    expect(platform.calls.last, 'hide');
  });

  test('滑掉或時限到先撤回換源，當件立即停好也不會交接', () async {
    late final _Job first;
    first = _Job(onPause: () => work.end(first));
    final queued = _Job();
    work.begin(first, _start);
    await _flush();
    final waiting = work.beginAfterCurrent(queued, _switching);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    platform.handler!('terminate');
    await _flush();

    expect(work.isBusy, isFalse);
    expect(first.pauses, 1);
    await expectLater(waiting, completion(isFalse));
    expect(platform.calls, ['show 校驗書源｜第 0／4 個｜0', 'hide']);
    await expectLater(
      work.beginAfterCurrent(queued, _switching),
      completion(isFalse),
    );
    expect(work.reserve(_Job()), isFalse);
    expect(work.begin(_Job(), _start), isFalse);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _flush();
    expect(work.isBusy, isFalse, reason: '被撤回的工作不自行重開');
    await expectLater(
      work.beginAfterCurrent(queued, _switching),
      completion(isTrue),
    );
    await _flush();
    expect(work.current, same(queued));
    expect(platform.calls.last, 'show 自動換源｜正在找替代的書源｜null');
    work.end(queued);
  });

  test('全域停止後排進來的換源也停下，回前景只接新的，不重送舊進度', () async {
    final first = _Job();
    work.begin(first, _start);
    await _flush();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    platform.handler!('terminate');
    platform.handler!('terminate');
    expect(first.pauses, 1);
    await expectLater(
      work.beginAfterCurrent(_Job(), _switching),
      completion(isFalse),
    );
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    work.update(
      first,
      const BackgroundWorkStatus.settling('校驗書源', pausing: true),
    );
    final next = _Job();
    final waiting = work.beginAfterCurrent(next, _switching);
    expect(work.current, same(first));
    work.end(first);
    await expectLater(waiting, completion(isTrue));
    await _flush();
    expect(platform.calls, [
      'show 校驗書源｜第 0／4 個｜0',
      'hide',
      'show 自動換源｜正在找替代的書源｜null',
    ]);
    work.end(next);
  });

  test('只退到背景或按通知的暫停、結束，換源仍可接手', () async {
    for (final action in [null, 'pause', 'end']) {
      final first = _Job();
      final queued = _Job();
      work.begin(first, _start);
      await _flush();
      final waiting = work.beginAfterCurrent(queued, _switching);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      if (action != null) platform.handler!(action);
      expect(first.pauses, action == 'pause' ? 1 : 0);
      expect(first.stops, action == 'end' ? 1 : 0);
      work.end(first);
      await waiting;
      await _flush();
      expect(work.current, same(queued));
      expect(queued.pauses, 0);
      expect(platform.calls.last, 'show 自動換源｜正在找替代的書源｜null');
      work.end(queued);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
  });

  test('排隊剛交接就被系統停止，不再發換源通知', () async {
    final first = _Job();
    final queued = _Job();
    work.begin(first, _start);
    await _flush();
    final waiting = work.beginAfterCurrent(queued, _switching);
    work.end(first);
    platform.handler!('terminate');
    await waiting;
    work.end(queued);
    await _flush();
    expect(queued.pauses, 1);
    expect(platform.calls, ['show 校驗書源｜第 0／4 個｜0', 'hide']);
  });

  test('停止與重開交錯，同一個換源工作只重新申請一次', () async {
    final job = _Job();
    final first = work.beginAfterCurrent(job, _switching);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    platform.handler!('terminate');
    work.end(job);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final next = work.beginAfterCurrent(job, _switching);
    await Future.wait([first, next]);
    await _flush();
    expect(platform.calls, ['hide', 'show 自動換源｜正在找替代的書源｜null']);
    work.end(job);
  });

  test('系統停止遇到剛佔住的位置，不送舊按鈕、不留住排隊工作', () async {
    final reserved = _Job();
    work.reserve(reserved);
    final waiting = work.beginAfterCurrent(_Job(), _switching);
    platform.handler!('terminate');
    expect(await waiting, isFalse);
    expect(reserved.pauses, 0);
    expect(work.isBusy, isFalse);
    expect(work.begin(reserved, _start), isFalse);
    expect(permissionAsks, 0);
  });

  test('a job pressed while its page is still sliding in holds the slot '
      'without a notification, and starts with one', () async {
    // 推入動畫播完才開始（ADR 0018），位置在按下去那一刻就佔住：這段時間
    // 別件開不了，自動換源排在後面。
    final job = _Job();
    expect(work.reserve(job), isTrue);
    expect(work.isBusy, isTrue);
    expect(work.current, same(job));
    expect(work.reserve(_Job()), isFalse);
    expect(work.begin(_Job(), _start), isFalse);

    work.update(job, _start);
    platform.handler!('end');
    platform.handler!('pause');
    await _flush();
    expect(platform.calls, isEmpty, reason: '還沒開始，不送通知');
    expect(permissionAsks, 0, reason: '權限框不在轉場中跳');
    expect(job.stops, 0, reason: '舊通知上的按鈕不交給還沒開始的這件');
    expect(job.pauses, 0);

    expect(work.begin(job, _start), isTrue);
    await _flush();
    expect(permissionAsks, 1);
    expect(platform.calls, ['show 校驗書源｜第 0／4 個｜0']);
    platform.handler!('end');
    expect(job.stops, 1, reason: '開始了，通知控制這一件');
  });

  test('a queued job waits behind one that only holds the slot, and takes '
      'over when it is let go', () async {
    final held = _Job();
    final queued = _Job();
    work.reserve(held);
    var started = false;
    unawaited(
      work.beginAfterCurrent(queued, _switching).then((_) {
        started = true;
      }),
    );
    await _flush();
    expect(started, isFalse);
    expect(work.current, same(held));

    work.end(held);
    await _flush();
    expect(started, isTrue);
    expect(work.current, same(queued));
    expect(platform.calls, ['show 自動換源｜正在找替代的書源｜null']);
  });

  test('a job that does not wait starts at once without asking for the '
      'notification permission', () async {
    final job = _Job();
    await work.beginAfterCurrent(job, _switching);
    await _flush();
    expect(work.current, same(job));
    expect(permissionAsks, 0, reason: '自動換源是靜默的');
    expect(platform.calls, ['show 自動換源｜正在找替代的書源｜null']);
  });

  test('without a platform (iPhone, tests on a computer) nothing is sent but '
      'the slot still works', () {
    final quiet = BackgroundWork(platform: null);
    final job = _Job();
    expect(quiet.begin(job, _start), isTrue);
    expect(quiet.isBusy, isTrue);
    quiet.end(job);
    expect(quiet.isBusy, isFalse);
  });
}
