import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/app_lock/app_lock.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePlatform implements AppLockPlatform {
  bool deviceSupported = true;
  Object? supportedError;
  String? reason = 'away';
  Completer<String?>? slowReason;
  final List<AppLockAuthResult> results = [];
  int prompts = 0;
  Completer<AppLockAuthResult>? pending;
  bool? cover;
  bool? locked;
  int currentCover = 1;
  final uncovered = <int>[];
  VoidCallback? retry;

  @override
  Future<bool> supported() async {
    if (supportedError case final error?) throw error;
    return deviceSupported;
  }

  @override
  Future<AppLockAuthResult> authenticate() {
    prompts++;
    if (results.isNotEmpty) return Future.value(results.removeAt(0));
    return (pending = Completer<AppLockAuthResult>()).future;
  }

  @override
  Future<String?> leaveReason() async =>
      slowReason == null ? reason : slowReason!.future;

  @override
  Future<void> markOwnExcursion() async {}

  @override
  Future<void> clearOwnExcursion() async {}

  @override
  Future<void> configure({required bool cover, required bool locked}) async {
    this.cover = cover;
    this.locked = locked;
  }

  @override
  Future<int?> coverId() async => cover == true ? currentCover : null;

  @override
  Future<void> uncover(int id) async => uncovered.add(id);

  @override
  void onRetryUncover(VoidCallback? retry) => this.retry = retry;
}

void main() {
  late _FakePlatform platform;
  late DateTime now;
  late AppLock lock;

  Future<AppLock> start(
    WidgetTester tester, {
    AppLockMode mode = AppLockMode.off,
    bool cover = false,
  }) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    SharedPreferences.setMockInitialValues({
      PreferKey.appLockMode: mode.name,
      PreferKey.appCoverOnLeave: cover,
    });
    lock = AppLock(platform: platform, clock: () => now)
      ..start(await SharedPreferences.getInstance());
    addTearDown(lock.dispose);
    await tester.pump();
    return lock;
  }

  Future<void> leave(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
  }

  Future<void> comeBack(WidgetTester tester, Duration after) async {
    now = now.add(after);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
  }

  AppLockPhase phase() => lock.lockState.value.phase;

  setUp(() {
    platform = _FakePlatform();
    now = DateTime(2026, 11, 24, 21);
  });

  testWidgets('without the lock, leaving and coming back changes nothing', (
    tester,
  ) async {
    await start(tester);
    expect(phase(), AppLockPhase.open);
    await leave(tester);
    expect(phase(), AppLockPhase.open);
    await comeBack(tester, const Duration(hours: 1));
    expect(phase(), AppLockPhase.open);
    expect(platform.prompts, 0);
  });

  testWidgets('同一幀又離開時，前一次返回不能拿掉新的遮罩', (tester) async {
    await start(tester, cover: true);
    await leave(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.idle();
    platform.currentCover++;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(platform.uncovered, isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(platform.uncovered, [2]);
  });

  // 只 pump 不送引擎的畫好時間：撤罩不能靠它，正式版一秒才回報一批。
  Future<void> expectUncoverAfterLockFrame(
    WidgetTester tester,
    List<int> uncovered,
  ) async {
    await tester.idle();
    final before = List.of(platform.uncovered);
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pump();
    expect(platform.uncovered, before, reason: '鎖頁那幀剛送出，還不能撤');
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pump();
    expect(platform.uncovered, uncovered);
  }

  Future<void> resume(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  testWidgets('鎖定時等鎖頁送出再一幀才撤罩，按重試也不跳過鎖頁', (tester) async {
    platform.results.add(AppLockAuthResult.passed);
    await start(tester, mode: AppLockMode.onLeave);
    await leave(tester);
    await resume(tester);
    await expectUncoverAfterLockFrame(tester, [1]);
    expect(phase(), AppLockPhase.authenticating);
    platform.pending!.complete(AppLockAuthResult.failed);
    await tester.pump(const Duration(seconds: 2));
    expect(phase(), AppLockPhase.locked);
    platform.retry!();
    await expectUncoverAfterLockFrame(tester, [1, 1]);
    expect(phase(), AppLockPhase.locked);
    expect(lock.lockState.value.promptFailed, isTrue);
  });

  testWidgets('鎖頁送出後、撤罩前又離開，不撤新的遮罩', (tester) async {
    platform.results.add(AppLockAuthResult.passed);
    await start(tester, mode: AppLockMode.onLeave);
    await leave(tester);
    await resume(tester);
    await tester.idle();
    await tester.pump();
    expect(platform.uncovered, isEmpty);
    platform.currentCover++;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    await tester.pump();
    expect(platform.uncovered, isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await expectUncoverAfterLockFrame(tester, [2]);
  });

  testWidgets('opening the app asks to unlock before anything shows', (
    tester,
  ) async {
    final lock = await start(tester, mode: AppLockMode.onLeave);
    expect(platform.prompts, 1);
    expect(phase(), AppLockPhase.authenticating);
    var done = false;
    unawaited(lock.whenOpen().then((_) => done = true));
    platform.pending!.complete(AppLockAuthResult.passed);
    await tester.pump();
    expect(phase(), AppLockPhase.open);
    expect(done, isFalse, reason: 'the entrance waits for the fade-out');
    lock.markOpened();
    await tester.pump();
    expect(done, isTrue);
  });

  testWidgets(
    'leaving with the lock on covers the screen and locks on return',
    (tester) async {
      platform.results.addAll([
        AppLockAuthResult.passed,
        AppLockAuthResult.passed,
      ]);
      await start(tester, mode: AppLockMode.onLeave);
      await leave(tester);
      expect(phase(), AppLockPhase.away);
      expect(platform.locked, isTrue);
      await comeBack(tester, const Duration(seconds: 5));
      expect(platform.prompts, 2);
      expect(phase(), AppLockPhase.open);
    },
  );

  testWidgets(
    'screens 夜讀 opened itself and turning the screen off do not lock',
    (tester) async {
      platform.results.add(AppLockAuthResult.passed);
      await start(tester, mode: AppLockMode.onLeave);
      for (final reason in ['own', 'screenOff']) {
        platform.reason = reason;
        await leave(tester);
        expect(phase(), AppLockPhase.open, reason: reason);
        await comeBack(tester, const Duration(seconds: 30));
        expect(phase(), AppLockPhase.open, reason: reason);
      }
      expect(platform.prompts, 1);
    },
  );

  testWidgets('a browser 夜讀 opened counts only for the leave right after it', (
    tester,
  ) async {
    platform
      ..reason = null
      ..results.addAll([AppLockAuthResult.passed, AppLockAuthResult.passed]);
    await start(tester, mode: AppLockMode.onLeave);
    await lock.markOwnExcursion();
    await leave(tester);
    expect(phase(), AppLockPhase.open);
    await comeBack(tester, const Duration(seconds: 20));
    await leave(tester);
    expect(phase(), AppLockPhase.away, reason: 'the mark was used up');

    await comeBack(tester, const Duration(seconds: 1));
    await lock.markOwnExcursion();
    now = now.add(const Duration(seconds: 10));
    await leave(tester);
    expect(phase(), AppLockPhase.away, reason: 'a stale mark does not count');
  });

  testWidgets('five-minute mode unlocks by itself within five minutes', (
    tester,
  ) async {
    platform.results.addAll([
      AppLockAuthResult.passed,
      AppLockAuthResult.passed,
    ]);
    await start(tester, mode: AppLockMode.afterFiveMinutes);
    await leave(tester);
    expect(phase(), AppLockPhase.away);
    await comeBack(tester, const Duration(minutes: 4));
    expect(phase(), AppLockPhase.open);
    expect(platform.prompts, 1);

    await leave(tester);
    await comeBack(tester, const Duration(minutes: 5));
    expect(platform.prompts, 2);
  });

  testWidgets('five-minute mode locks when the clock went backwards', (
    tester,
  ) async {
    platform.results.add(AppLockAuthResult.passed);
    await start(tester, mode: AppLockMode.afterFiveMinutes);
    await leave(tester);
    await comeBack(tester, const Duration(minutes: -10));
    expect(phase(), AppLockPhase.authenticating);
  });

  testWidgets('losing the window always needs an unlock, even within five '
      'minutes', (tester) async {
    platform.results.add(AppLockAuthResult.passed);
    await start(tester, mode: AppLockMode.afterFiveMinutes);
    await leave(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
    await tester.pump();
    await comeBack(tester, const Duration(seconds: 3));
    expect(phase(), AppLockPhase.authenticating);
  });

  testWidgets(
    'cancelling keeps it locked with an unlock button that asks again',
    (tester) async {
      platform.results.add(AppLockAuthResult.failed);
      await start(tester, mode: AppLockMode.onLeave);
      expect(
        lock.lockState.value,
        const AppLockState(AppLockPhase.locked, promptFailed: true),
      );
      // 辨識框收掉、焦點回來不會一直跳。
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(platform.prompts, 1);

      platform.results.add(AppLockAuthResult.passed);
      await lock.unlock();
      expect(phase(), AppLockPhase.open);
    },
  );

  testWidgets('leaving while the prompt is open asks again on return', (
    tester,
  ) async {
    await start(tester, mode: AppLockMode.onLeave);
    expect(phase(), AppLockPhase.authenticating);
    await leave(tester);
    expect(phase(), AppLockPhase.authenticating);
    platform.pending!.complete(AppLockAuthResult.interrupted);
    await tester.pump();
    expect(phase(), AppLockPhase.locked);
    platform.results.add(AppLockAuthResult.passed);
    await comeBack(tester, const Duration(seconds: 2));
    expect(platform.prompts, 2);
    expect(phase(), AppLockPhase.open);
  });

  testWidgets('a phone without a screen lock never locks', (tester) async {
    platform.deviceSupported = false;
    await start(tester, mode: AppLockMode.onLeave);
    await tester.pump();
    expect(phase(), AppLockPhase.open);
    expect(lock.supported, isFalse);
    await leave(tester);
    expect(phase(), AppLockPhase.open);
  });

  testWidgets('turning the lock on needs one unlock first', (tester) async {
    await start(tester);
    platform.results.add(AppLockAuthResult.failed);
    expect(await lock.setMode(AppLockMode.onLeave), isFalse);
    expect(lock.mode, AppLockMode.off);
    platform.results.add(AppLockAuthResult.passed);
    expect(await lock.setMode(AppLockMode.onLeave), isTrue);
    expect(lock.coverEffective, isTrue);
    expect(platform.cover, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(PreferKey.appLockMode), 'onLeave');
    // 換成 5 分鐘、或關掉，不用再辨識。
    expect(await lock.setMode(AppLockMode.afterFiveMinutes), isTrue);
    expect(await lock.setMode(AppLockMode.off), isTrue);
    expect(platform.prompts, 2);
  });

  test('the four leave options map to the two stored values', () {
    expect(
      AppLeaveChoice.of(cover: false, mode: AppLockMode.off),
      AppLeaveChoice.none,
    );
    expect(
      AppLeaveChoice.of(cover: true, mode: AppLockMode.off),
      AppLeaveChoice.coverOnly,
    );
    expect(
      AppLeaveChoice.of(cover: false, mode: AppLockMode.onLeave),
      AppLeaveChoice.lockOnLeave,
    );
    expect(
      AppLeaveChoice.of(cover: true, mode: AppLockMode.onLeave),
      AppLeaveChoice.lockOnLeave,
    );
    expect(
      AppLeaveChoice.of(cover: false, mode: AppLockMode.afterFiveMinutes),
      AppLeaveChoice.lockAfterFiveMinutes,
    );
    expect(
      AppLeaveChoice.of(cover: true, mode: AppLockMode.afterFiveMinutes),
      AppLeaveChoice.lockAfterFiveMinutes,
    );
  });

  testWidgets('picking a leave option writes the two old values', (
    tester,
  ) async {
    await start(tester);
    final prefs = await SharedPreferences.getInstance();
    expect(lock.leaveChoice, AppLeaveChoice.none);

    expect(await lock.setLeaveChoice(AppLeaveChoice.coverOnly), isTrue);
    expect(lock.leaveChoice, AppLeaveChoice.coverOnly);
    expect(lock.cover, isTrue);
    expect(lock.mode, AppLockMode.off);
    expect(prefs.getBool(PreferKey.appCoverOnLeave), isTrue);
    expect(prefs.getString(PreferKey.appLockMode), AppLockMode.off.name);

    // 從不鎖改成鎖之前先辨識一次。
    platform.results.add(AppLockAuthResult.passed);
    expect(await lock.setLeaveChoice(AppLeaveChoice.lockOnLeave), isTrue);
    expect(lock.leaveChoice, AppLeaveChoice.lockOnLeave);
    expect(lock.cover, isTrue);
    expect(lock.mode, AppLockMode.onLeave);
    expect(prefs.getString(PreferKey.appLockMode), AppLockMode.onLeave.name);

    expect(
      await lock.setLeaveChoice(AppLeaveChoice.lockAfterFiveMinutes),
      isTrue,
    );
    expect(lock.leaveChoice, AppLeaveChoice.lockAfterFiveMinutes);
    expect(lock.cover, isTrue);
    expect(
      prefs.getString(PreferKey.appLockMode),
      AppLockMode.afterFiveMinutes.name,
    );
    expect(platform.prompts, 1);

    expect(await lock.setLeaveChoice(AppLeaveChoice.none), isTrue);
    expect(lock.leaveChoice, AppLeaveChoice.none);
    expect(lock.cover, isFalse);
    expect(lock.mode, AppLockMode.off);
    expect(prefs.getBool(PreferKey.appCoverOnLeave), isFalse);
    expect(prefs.getString(PreferKey.appLockMode), AppLockMode.off.name);
  });

  testWidgets('back does nothing while locked', (tester) async {
    platform.results.add(AppLockAuthResult.failed);
    await start(tester, mode: AppLockMode.onLeave);
    expect(await lock.didPopRoute(), isTrue);
    platform.results.add(AppLockAuthResult.passed);
    await lock.unlock();
    expect(await lock.didPopRoute(), isFalse);
  });

  testWidgets('coming straight back before the reason arrives still locks', (
    tester,
  ) async {
    platform.results.addAll([
      AppLockAuthResult.passed,
      AppLockAuthResult.passed,
    ]);
    await start(tester, mode: AppLockMode.onLeave);
    platform.slowReason = Completer<String?>();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(phase(), AppLockPhase.away, reason: 'covered at once');
    await comeBack(tester, Duration.zero);
    expect(phase(), AppLockPhase.away, reason: 'stays covered while waiting');
    platform.slowReason!.complete('away');
    await tester.pump();
    expect(platform.prompts, 2);
    expect(phase(), AppLockPhase.open);
  });

  // 真的離開過一次、原因還沒問到就回來又關螢幕：前一次照樣要解鎖。
  testWidgets('a second, excused leave does not cancel the first one', (
    tester,
  ) async {
    platform.results.add(AppLockAuthResult.passed);
    await start(tester, mode: AppLockMode.onLeave);
    final first = platform.slowReason = Completer<String?>();
    await leave(tester);
    await comeBack(tester, const Duration(seconds: 1));
    expect(phase(), AppLockPhase.away);

    final second = platform.slowReason = Completer<String?>();
    await leave(tester);
    first.complete('away');
    second.complete('screenOff');
    await tester.pump();
    await comeBack(tester, const Duration(seconds: 1));

    expect(platform.prompts, 2);
    expect(phase(), AppLockPhase.authenticating);
  });

  testWidgets('a screen 夜讀 opened is uncovered while still outside', (
    tester,
  ) async {
    platform.results.add(AppLockAuthResult.passed);
    await start(tester, mode: AppLockMode.onLeave);
    platform.reason = 'own';
    await leave(tester);
    expect(phase(), AppLockPhase.open, reason: 'no lock screen flashes back');
    expect(platform.locked, isFalse, reason: 'the window drops its cover too');
  });

  testWidgets('a failed capability check keeps the lock', (tester) async {
    platform.supportedError = Exception('channel');
    await start(tester, mode: AppLockMode.onLeave);
    await tester.pump();
    expect(lock.lockState.value.covering, isTrue);
    expect(lock.supported, isTrue);
  });

  testWidgets('adding a screen lock in settings enables the row on return', (
    tester,
  ) async {
    platform.deviceSupported = false;
    await start(tester);
    await tester.pump();
    expect(lock.supported, isFalse);
    platform
      ..deviceSupported = true
      ..reason = 'own';
    await leave(tester);
    await comeBack(tester, const Duration(seconds: 30));
    expect(lock.supported, isTrue);
  });

  testWidgets('a prompt the system closed without leaving waits for the '
      'button', (tester) async {
    platform.results.addAll([
      AppLockAuthResult.interrupted,
      AppLockAuthResult.interrupted,
    ]);
    await start(tester, mode: AppLockMode.onLeave);
    await tester.pump();
    expect(platform.prompts, 1);
    expect(lock.lockState.value.promptFailed, isTrue);
  });

  testWidgets('focus coming back uses up a mark 夜讀 left', (tester) async {
    platform
      ..reason = null
      ..results.add(AppLockAuthResult.passed);
    await start(tester, mode: AppLockMode.onLeave);
    await lock.markOwnExcursion();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await leave(tester);
    expect(phase(), AppLockPhase.away);
  });
}
