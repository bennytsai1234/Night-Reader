import 'dart:math';

import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/source/source_site.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';

import 'ai_repair_backups.dart';
import 'ai_repair_prompt.dart';
import 'trial_boundary.dart';

/// 存修好的書源（AI 修好、換網址或套用同網站修好的規則，ADR 0054）。修的
/// 這段時間書源被刪掉或改過（例如同步）時不存：存了會蓋掉別處的改動、或把
/// 刪掉的書源加回來。網址換了開頭時照書源編輯改網址的做法搬過去，書架上的
/// 書跟著搬；登入資訊與變數只在新網址還是原本用到的網站時才搬
/// （[keepsLoginData]，ADR 0054）。新網址已經有別的書源時不存。存之前留下
/// 改前的版本。
Future<void> saveRepairedSource(
  BookSource repaired,
  BookSource original, {
  AiRepairBackups? backups,
}) async {
  final dao = getIt<BookSourceDao>();
  final moved = repaired.bookSourceUrl != original.bookSourceUrl;
  Future<void> ensureAddressFree() async {
    if (moved && await dao.getByUrl(repaired.bookSourceUrl) != null) {
      throw AiRepairConflict('新網址 ${repaired.bookSourceUrl} 已經有別的書源，沒有存。');
    }
  }

  try {
    // 先看一次：搬網址要停下載、搬登入資料，新網址有別的書源就不用開始。
    await ensureAddressFree();
    await BookSourceService().saveEditedSource(
      repaired,
      previousUrl: moved ? original.bookSourceUrl : null,
      editedFrom: original.bookSourceUrl,
      carryLoginData: keepsLoginData(original, repaired),
      // 核對、留改前版本與寫入在同一個交易裡：中間別處改的不會被蓋掉。
      reconcile: (current) async {
        if (changedParts(original, current).isNotEmpty ||
            current.bookSourceName != original.bookSourceName) {
          throw const AiRepairConflict('修的這段時間書源被改過了（例如同步），沒有存。');
        }
        await ensureAddressFree();
        // 修好了：之前標的「AI 修不好」拿掉。開關、排序與權重照現在的：修的
        // 這段時間在別處（例如同步）改了，不蓋回修之前的值。
        repaired
          ..removeGroup(aiUnfixableSourceGroupTag)
          ..enabled = current.enabled
          ..enabledExplore = current.enabledExplore
          ..customOrder = current.customOrder
          ..weight = current.weight;
        await (backups ?? AiRepairBackups.instance).put(
          repaired.bookSourceUrl,
          current.toJson(),
        );
      },
    );
  } on SourceGoneException {
    throw _deleted;
  }
}

const _deleted = AiRepairConflict('修的這段時間書源被刪掉了，沒有存。');

/// 存 AI 從空白建立的書源（[url] 是使用者貼的網址），加在書源最後。已經有
/// 同一個網址，或同一個網站（[siteKey]）、同一類的書源時不存，不讓自動
/// 合併替使用者挑留哪一個。
Future<void> saveCreatedSource(BookSource created, String url) async {
  final dao = getIt<BookSourceDao>();
  final date = DateTime.now().toIso8601String().substring(0, 10);
  created
    ..bookSourceComment = '夜讀 AI 依 $url 建立（$date）'
    ..enabled = true
    ..enabledExplore = true;
  // 查重與寫入在同一個交易裡：查完到寫進去之間匯入或同步的書源不會被蓋掉。
  await dao.transaction(() async {
    final all = await dao.getAll();
    final key = siteKey(created);
    for (final other in all) {
      if (other.bookSourceUrl == created.bookSourceUrl ||
          (siteKey(other) == key &&
              other.bookSourceType == created.bookSourceType)) {
        throw AiRepairConflict('已經有同網站的書源「${other.bookSourceName}」，沒有存。');
      }
    }
    created.customOrder = all.isEmpty
        ? 0
        : all.map((source) => source.customOrder).reduce(max) + 1;
    await dao.saveEdited(created);
  });
}

/// 修好的書源存不進去：修的這段時間書源被刪掉或改過。
class AiRepairConflict implements Exception {
  const AiRepairConflict(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 還原只換回規則：名稱、說明、分組、開關、排序與權重照現在的 [current]，
/// 修好之後使用者改的留著。校驗標記說的是規則壞在哪，跟著換回的那份規則走。
void _keepOwnSettings(BookSource previous, BookSource current) {
  final marks = BookSource.fromJson(previous.toJson());
  previous
    ..bookSourceName = current.bookSourceName
    ..bookSourceGroup = current.bookSourceGroup
    ..bookSourceComment = current.bookSourceComment
    ..enabled = current.enabled
    ..enabledExplore = current.enabledExplore
    ..customOrder = current.customOrder
    ..weight = current.weight
    ..respondTime = current.respondTime
    ..lastCheckTime = current.lastCheckTime
    ..lastUpdateTime = current.lastUpdateTime;
  // 規則和現在一樣就都照現在的。換回改前的規則也是改了一版：記下時間，匯入
  // 預覽才認得這是新的一版。
  if (!rulesChanged(current, previous)) return;
  CheckSourceService.withCheckMarks(
    previous,
    marks,
    typeChanged: false,
  ).lastUpdateTime = DateTime.now().millisecondsSinceEpoch;
}

/// 把書源的規則還原成 AI 改之前的那份，並刪掉留著的改前版本；使用者自己的
/// 設定照現在的（[_keepOwnSettings]）。AI 換過網址開頭
/// 的，網址也換回去，書架上的書跟著搬回去；登入資訊與變數照套用時搬不搬
/// （[keepsLoginData]）：沒搬過去的，舊網址的本來就還在。
///
/// 傳回真的還原了沒：沒有改前版本、或書源已經刪掉了是 false。
Future<bool> restoreAiRepair(
  String sourceUrl, {
  AiRepairBackups? backups,
}) async {
  final store = backups ?? AiRepairBackups.instance;
  final json = await store.get(sourceUrl);
  if (json == null) return false;
  // 書源已經刪掉了（例如另一台同步刪的）：不還原，免得把它加回來。
  final current = await getIt<BookSourceDao>().getByUrl(sourceUrl);
  if (current == null) {
    await store.remove(sourceUrl);
    return false;
  }
  final previous = BookSource.fromJson(json);
  try {
    await BookSourceService().saveEditedSource(
      previous,
      previousUrl: previous.bookSourceUrl == sourceUrl ? null : sourceUrl,
      editedFrom: sourceUrl,
      carryLoginData: keepsLoginData(previous, current),
      reconcile: (current) async => _keepOwnSettings(previous, current),
    );
  } on SourceGoneException {
    // 讀完到寫進去之間才刪掉的也一樣。
    await store.remove(sourceUrl);
    return false;
  }
  await store.remove(sourceUrl);
  return true;
}
