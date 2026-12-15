// 離開閱讀器時「加入書架？」的三個選擇：加入書架、直接退出（再按一次返回
// 也是）、取消（留在閱讀器）。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/reader/use_cases/coordinators/reader_page_exit_coordinator.dart';

class _Delegate implements ReaderExitFlowDelegate {
  _Delegate({this.prompt = true, this.failPersist = false});

  final bool prompt;
  final bool failPersist;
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
  Future<void> addCurrentBookToBookshelf() async => calls.add('add');

  @override
  Future<void> discardUnkeptBookStorage() async => calls.add('discard');
}

void main() {
  Future<_Delegate> leave(
    WidgetTester tester,
    Future<void> Function() answer,
  ) async {
    final delegate = _Delegate();
    final coordinator = ReaderPageExitCoordinator();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => coordinator.handleExitIntent(
              context: context,
              provider: delegate,
              popNavigator: () => delegate.calls.add('pop'),
            ),
            child: const Text('返回'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(find.textContaining('加入書架？'), findsOneWidget);
    await answer();
    await tester.pumpAndSettle();
    expect(find.textContaining('加入書架？'), findsNothing);
    return delegate;
  }

  testWidgets('加入書架：加進書架再離開', (tester) async {
    final delegate = await leave(tester, () => tester.tap(find.text('加入書架')));
    expect(delegate.calls, ['persist', 'add', 'pop']);
  });

  testWidgets('直接退出或再按一次返回：清掉不留的書再離開', (tester) async {
    for (final answer in <Future<void> Function()>[
      () => tester.tap(find.text('直接退出')),
      () => tester.binding.handlePopRoute(),
    ]) {
      final delegate = await leave(tester, answer);
      expect(delegate.calls, ['persist', 'discard', 'pop']);
    }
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

  testWidgets('三顆按鈕直排，加入書架在最上、取消在最下', (tester) async {
    await leave(tester, () async {
      final add = tester.getCenter(find.text('加入書架'));
      final leaveNow = tester.getCenter(find.text('直接退出'));
      final cancel = tester.getCenter(find.text('取消'));
      expect(add.dx, leaveNow.dx);
      expect(leaveNow.dx, cancel.dx);
      expect(add.dy, lessThan(leaveNow.dy));
      expect(leaveNow.dy, lessThan(cancel.dy));
      // 點在框裡按鈕以外的地方（標題）不收起。
      await tester.tap(find.textContaining('加入書架？'));
      await tester.pumpAndSettle();
      expect(find.textContaining('加入書架？'), findsOneWidget);
      await tester.tap(find.text('取消'));
    });
  });

  testWidgets('存進度失敗也照樣離開，不卡在閱讀器', (tester) async {
    for (final prompt in [false, true]) {
      final delegate = _Delegate(prompt: prompt, failPersist: true);
      final coordinator = ReaderPageExitCoordinator();
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => coordinator.handleExitIntent(
                context: context,
                provider: delegate,
                popNavigator: () => delegate.calls.add('pop'),
              ),
              child: const Text('返回'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
      if (prompt) {
        await tester.tap(find.text('直接退出'));
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      expect(delegate.calls, ['persist', 'discard', 'pop']);
    }
  });
}
