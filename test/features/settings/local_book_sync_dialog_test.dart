import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/sync/local_book_sync.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/features/settings/local_book_sync_dialog.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

/// 有一本要上傳，開始之後手機的同步紀錄讀不到（例如空間滿了）。
class _BrokenBooks extends Fake implements LocalBookSync {
  @override
  Future<LocalBookSyncPlan> plan() async => const LocalBookSyncPlan(
    tasks: [
      LocalBookTask(
        action: LocalBookAction.upload,
        fingerprint: 'f',
        name: '測試書',
        author: '測試作者',
        extension: 'txt',
        size: 1024,
      ),
    ],
    settled: {},
  );

  @override
  Future<LocalBookSyncResult> run(
    LocalBookSyncPlan plan, {
    void Function(LocalBookSyncProgress progress)? onProgress,
    bool Function()? cancelled,
  }) async => throw const FileSystemException('disk');
}

class _Sync extends Fake implements SyncService {
  @override
  Future<LocalBookSync?> localBooks() async => _BrokenBooks();
}

void main() {
  testWidgets('開始之後讀寫紀錄失敗：收掉進度框並說明原因', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => unawaited(runLocalBookSync(context, _Sync())),
              child: const Text('同步本地書'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('同步本地書'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('開始同步'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    expect(tester.takeException(), isNull);
    expect(find.text('同步本地書中'), findsNothing);
    expect(find.text('同步本地書失敗：讀寫檔案失敗'), findsOneWidget);
  });
}
