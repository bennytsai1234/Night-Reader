import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_log.dart';

import 'settle_io.dart';

/// AI 工作（修書源、找書、找廣告）的完整紀錄放的暫存資料夾，測試結束時刪掉。
///
/// 紀錄一面做一面寫，換成下一次（補充條件、接著做）時前一份可能還在寫；開過的
/// 每一份都寫完才刪資料夾。元件測試的時間是假的，紀錄在測試結束後不會再往下寫，
/// 測試裡最後要呼叫 [leave]；沒有呼叫的，收尾時算失敗。
AiLogs useAiLogs() {
  final logs = AiLogs._(Directory.systemTemp.createTempSync('nr-ai-logs'));
  addTearDown(logs._close);
  return logs;
}

class AiLogs {
  AiLogs._(this.directory);

  final Directory directory;
  final _open = <AiRepairLog>[];

  /// 開一份找書的紀錄。
  AiRepairLog find(String description) => track(
    AiRepairLog.find(
      description: description,
      directory: () async => directory,
    ),
  );

  /// 開一份找廣告的紀錄。
  AiRepairLog shelfAds(String description) => track(
    AiRepairLog.shelfAds(
      description: description,
      directory: () async => directory,
    ),
  );

  /// 別處開在 [directory] 裡的紀錄，也等它寫完。
  AiRepairLog track(AiRepairLog log) {
    _open.add(log);
    return log;
  }

  /// 元件測試的最後：收掉頁面，等開過的紀錄都寫完。
  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    var written = false;
    unawaited(_written().then((_) => written = true));
    await pumpUntil(tester, () => written, what: 'AI 紀錄寫完');
    _open.clear();
  }

  Future<void> _written() => Future.wait([for (final log in _open) log.file()]);

  Future<void> _close() async {
    // 剛停掉的那一次還會補寫一段結尾，先讓它排進去。
    await pumpEventQueue();
    await _written().timeout(
      const Duration(seconds: 10),
      onTimeout: () => fail('AI 紀錄沒寫完：元件測試的最後要呼叫 AiLogs.leave'),
    );
    directory.deleteSync(recursive: true);
  }
}
