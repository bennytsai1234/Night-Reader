// 離開閱讀器時「加入書架？」：取消（留在閱讀器）、加入書架，再按一次返回
// 是不加入直接離開。

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/reader/use_cases/coordinators/reader_page_exit_coordinator.dart';

import '../../support/opener.dart';

class _Delegate implements ReaderExitFlowDelegate {
  _Delegate({this.prompt = true, this.failPersist = false});

  final bool prompt;
  final bool failPersist;
  bool failAdd = false;
  final List<String> calls = [];

  @override
  final Book book = Book(bookUrl: 'https://example.com/b', name: '夜雨聽書');

  @override
  bool shouldPromptAddToBookshelfOnExit() => prompt;

  @override
  Future<void> persistExitProgress() async {
    calls.add('persist');
    // 磁碟滿、讀寫錯誤：進度寫不進資料庫。
    if (failPersist) {
      throw const FileSystemException('database or disk is full');
    }
  }

  @override
  Future<void> addCurrentBookToBookshelf() async {
    calls.add('add');
    if (failAdd) throw StateError('儲存空間不足');
  }

  @override
  Future<void> discardUnkeptBookStorage() async => calls.add('discard');
}

void main() {
  /// 一顆「返回」：按了走閱讀器的離開流程，同一個 coordinator 跨幾次按。
  Future<void> pumpBackButton(WidgetTester tester, _Delegate delegate) {
    final coordinator = ReaderPageExitCoordinator();
    return pumpOpener(
      tester,
      (context) => coordinator.handleExitIntent(
        context: context,
        provider: delegate,
        popNavigator: () => delegate.calls.add('pop'),
      ),
      label: '返回',
    );
  }

  Future<_Delegate> leave(
    WidgetTester tester,
    Future<void> Function() answer,
  ) async {
    final delegate = _Delegate();
    await pumpBackButton(tester, delegate);
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(find.textContaining('加入書架？'), findsOneWidget);
    await answer();
    await tester.pumpAndSettle();
    expect(find.textContaining('加入書架？'), findsNothing);
    return delegate;
  }

  testWidgets('加入書架失敗留在原頁，說明原因，再按返回可以重試', (tester) async {
    final delegate = _Delegate()..failAdd = true;
    await pumpBackButton(tester, delegate);
    for (final fail in [true, false]) {
      delegate.failAdd = fail;
      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加入書架'));
      await tester.pumpAndSettle();
      if (fail) {
        expect(delegate.calls, ['persist', 'add']);
        expect(find.textContaining('儲存空間不足'), findsOneWidget);
      }
    }
    expect(delegate.calls, ['persist', 'add', 'persist', 'add', 'pop']);
  });

  testWidgets('加入書架：加進書架再離開', (tester) async {
    final delegate = await leave(tester, () => tester.tap(find.text('加入書架')));
    expect(delegate.calls, ['persist', 'add', 'pop']);
  });

  testWidgets('再按一次返回：清掉不留的書再離開', (tester) async {
    final delegate = await leave(tester, tester.binding.handlePopRoute);
    expect(delegate.calls, ['persist', 'discard', 'pop']);
  });

  testWidgets('iPhone 按過一次取消，再按返回就不加入直接離開、不再問', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final delegate = _Delegate();
    await pumpBackButton(tester, delegate);
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(delegate.calls, isEmpty);

    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(find.textContaining('加入書架？'), findsNothing);
    expect(delegate.calls, ['persist', 'discard', 'pop']);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('橫向拖過提示框（含左緣）不選任何答案', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final delegate = _Delegate();
    await pumpBackButton(tester, delegate);
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    for (final start in [
      const Offset(4, 300),
      tester.getCenter(find.textContaining('加入書架？')),
    ]) {
      await tester.dragFrom(start, const Offset(300, 0));
      await tester.pumpAndSettle();
      await tester.dragFrom(start, const Offset(30, 0));
      await tester.pumpAndSettle();
    }
    expect(find.textContaining('加入書架？'), findsOneWidget);
    expect(delegate.calls, isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('取消、點框外：留在閱讀器，不加也不清', (tester) async {
    for (final answer in <Future<void> Function()>[
      () => tester.tap(find.text('取消')),
      () => tester.tapAt(const Offset(4, 4)),
    ]) {
      final delegate = await leave(tester, answer);
      expect(delegate.calls, isEmpty, reason: '取消離開不打斷閱讀中的動作');
    }
  });

  testWidgets('兩顆按鈕橫排，左取消、右加入書架', (tester) async {
    await leave(tester, () async {
      expect(find.text('直接退出'), findsNothing);
      final add = tester.getCenter(find.text('加入書架'));
      final cancel = tester.getCenter(find.text('取消'));
      expect(cancel.dy, add.dy);
      expect(cancel.dx, lessThan(add.dx));
      // 點在框裡按鈕以外的地方（標題）不收起。
      await tester.tap(find.textContaining('加入書架？'));
      await tester.pumpAndSettle();
      expect(find.textContaining('加入書架？'), findsOneWidget);
      await tester.tap(find.text('取消'));
    });
  });

  for (final fail in [true, false]) {
    testWidgets('在架的小說或漫畫存進度${fail ? "失敗才提醒，仍能回到書架" : "成功不提醒"}', (
      tester,
    ) async {
      final delegate = _Delegate(prompt: false, failPersist: fail)
        ..book.isInBookshelf = true;
      final coordinator = ReaderPageExitCoordinator();
      await pumpOpener(tester, (context) {
        Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (page) => Scaffold(
              body: TextButton(
                onPressed: () => coordinator.handleExitIntent(
                  context: page,
                  provider: delegate,
                  popNavigator: () => Navigator.of(page).pop(),
                ),
                child: const Text('離開閱讀器'),
              ),
            ),
          ),
        );
      }, label: '書架');
      await tester.tap(find.text('書架'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('離開閱讀器'));
      await tester.pumpAndSettle();
      expect(find.text('書架'), findsOneWidget);
      expect(
        find.textContaining('閱讀進度沒有存好'),
        fail ? findsOneWidget : findsNothing,
      );
      expect(delegate.calls, ['persist']);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  }

  testWidgets('存進度失敗也照樣離開，不卡在閱讀器', (tester) async {
    for (final prompt in [false, true]) {
      final delegate = _Delegate(prompt: prompt, failPersist: true);
      await pumpBackButton(tester, delegate);
      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
      if (prompt) {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      expect(delegate.calls, ['persist', 'discard', 'pop']);
      expect(find.textContaining('閱讀進度沒有存好'), findsNothing);
    }
  });
}
