import 'dart:async';

import 'package:drift/drift.dart' show TableInfo, TableUpdateQuery;
import 'package:flutter/foundation.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:synchronized/synchronized.dart';

import 'bookmark_sync.dart';
import 'ai_find_sync.dart';
import 'highlight_sync.dart';
import 'bookshelf_sync.dart';
import 'google_drive_auth.dart';
import 'google_drive_sync_store.dart';
import 'local_book_sync.dart';
import 'login_data_sync.dart';
import 'progress_sync.dart';
import 'read_stats_sync.dart';
import 'replace_rule_sync.dart';
import 'settings_sync.dart';
import 'shelf_group_sync.dart';
import 'source_sync.dart';
import 'sync_base_storage.dart';
import 'sync_kind.dart';
import 'sync_limits.dart';
import 'sync_merge.dart';
import 'sync_records.dart';
import 'sync_settings.dart';
import 'sync_store.dart';
import 'webdav_sync_store.dart';

/// 同步的狀態，給「備份與同步」頁顯示。
@immutable
class SyncStatus {
  const SyncStatus({
    this.space = SyncSpace.none,
    this.phase = SyncPhase.idle,
    this.lastSyncAt,
    this.error,
    this.progress,
  });

  final SyncSpace space;

  /// 讀者看到的同步階段。沒設同步空間時，就算一段同步跑著（什麼都不做）
  /// 也是閒著。
  final SyncPhase phase;
  final DateTime? lastSyncAt;

  /// 目前正在處理的資料及順序；不是傳輸百分比。
  final ({String kind, int step, int total})? progress;

  /// 上次同步失敗的原因；成功一次就清掉。全面同步失敗的原因只有下一次
  /// 全面同步成功才清：之後日常同步成功，仍寫著全面同步沒做完的原因。
  final String? error;

  bool get enabled => space != SyncSpace.none;

  /// 「同步中」：副標寫正在同步哪一種。
  bool get running => phase != SyncPhase.idle;

  SyncStatus copyWith({
    SyncSpace? space,
    SyncPhase? phase,
    DateTime? lastSyncAt,
    bool clearLastSyncAt = false,
    String? error,
    bool clearError = false,
    ({String kind, int step, int total})? progress,
    bool clearProgress = false,
  }) => SyncStatus(
    space: space ?? this.space,
    phase: phase ?? this.phase,
    lastSyncAt: clearLastSyncAt ? null : lastSyncAt ?? this.lastSyncAt,
    error: clearError ? null : error ?? this.error,
    progress: clearProgress ? null : progress ?? this.progress,
  );
}

/// 閱讀器開書或回到前景時抓到、比這台新的進度。跳過去、存好位置之後，把
/// 位置移動的時間記成 `BookDao.markProgressSynced` 傳回的、再用存下的那一筆
/// （[ProgressSync.recordOf]）呼叫 [commit]，把它記成和雲端那筆同步過，離開
/// 時不會再當成新的改動上傳；之後又讀了的話，和它比得出來。沒跳成（取不
/// 到那一章、落到別章、被別的操作取代、存檔失敗）就不要呼叫，下次還會再
/// 抓到。開書前就抓到的用 [applyBeforeOpen]。
class PulledProgress {
  PulledProgress(
    this.progress,
    this._commit, {
    bool Function()? isCurrent,
    Future<SyncRecord?> Function()? applyStored,
  }) : _isCurrent = isCurrent ?? _always,
       _applyStored = applyStored ?? _nothing;

  final SyncedProgress progress;
  final Future<void> Function(SyncRecord applied) _commit;
  final bool Function() _isCurrent;
  final Future<SyncRecord?> Function() _applyStored;

  static bool _always() => true;

  static Future<SyncRecord?> _nothing() async => null;

  /// 抓的這段時間沒有換同步空間、也沒停用：換過的話抓到的是舊空間的進度，
  /// 不能跳過去，不然之後會被當成這台的新進度送進新的空間。
  bool get isCurrent => _isCurrent();

  /// 寫不成只記日誌、不丟出來：沒記成同步過，下次同步照指紋比對還是對得上。
  Future<void> commit(SyncRecord applied) async {
    try {
      await _commit(applied);
    } catch (error, stackTrace) {
      AppLog.e('記下同步紀錄失敗', error: loggableError(error), stackTrace: stackTrace);
    }
  }

  /// 開書前（這本書還沒顯示）就抓到：像整次同步套用關著的書一樣，把位置
  /// 寫進這台的資料庫，記成同步過，閱讀器再照資料庫的位置開。傳回寫成了
  /// 沒有。記成同步過要等正在跑的那輪同步做完，不等它：那輪看到的這台位置
  /// 已經和雲端一樣，不會上傳也不會套用。
  Future<bool> applyBeforeOpen() async {
    if (!isCurrent) return false;
    final applied = await _applyStored();
    if (applied == null) return false;
    unawaited(commit(applied));
    return true;
  }
}

/// 等 [future]（開書時抓雲端進度），最多 [limit]；傳回它有沒有在時限內完成
/// （失敗也算完成）。
Future<bool> settlesWithin(Future<Object?> future, Duration limit) {
  final done = Completer<bool>();
  final timer = Timer(limit, () {
    if (!done.isCompleted) done.complete(false);
  });
  unawaited(
    future.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
      timer.cancel();
      if (!done.isCompleted) done.complete(true);
    }),
  );
  return done.future;
}

/// 同步現在在哪個階段。
enum SyncPhase {
  /// 沒在同步。
  idle,

  /// 日常的同步：只有閱讀進度（[SyncService.syncProgress]）。
  progress,

  /// 全面同步：全部種類（[SyncService.syncAll]）。
  full,

  /// 全面同步按了取消（[SyncService.cancelSync]）：手上這一種做完就停。
  stopping,
}

/// 一次全面同步（[SyncService.syncAll]）要的那一輪怎麼結束，給進度框收掉後
/// 那一行提示。看的是那一輪自己，不看之後補跑的輪次。
sealed class FullSyncResult {
  const FullSyncResult();
}

/// 全部種類都同步完了（沒設定同步空間、沒有要做的也算）。
final class FullSyncDone extends FullSyncResult {
  const FullSyncDone();
}

/// 按了取消，在兩種資料之間停下；寫完的留著。[failure] 是停下之前就失敗
/// 的那一種給讀者看的原因，都成功是 null。
final class FullSyncStopped extends FullSyncResult {
  const FullSyncStopped({this.failure});

  final String? failure;
}

/// 那一輪失敗：[message] 是給讀者看的原因。
final class FullSyncFailed extends FullSyncResult {
  const FullSyncFailed(this.message);

  final String message;
}

/// 跑的途中又有人要的那一輪。
enum _Next { none, progress, full }

/// 正在跑的一段同步：這一輪在哪個階段、跑完要不要接著再一輪。整段（含補跑
/// 的輪次）做完就放掉，[SyncService] 回到閒著。
class _SyncRun {
  _SyncRun(this.round);

  /// 這一輪：同步進度、全面同步或停下中，不會是閒著。
  SyncPhase round;

  /// 排著的下一輪。同時要過進度與全面同步時排全面同步，它含進度。
  _Next next = _Next.none;

  /// 有人要閱讀進度插隊先送（[SyncService.requestSyncProgressFirst]），還沒
  /// 送；和這一輪、排著的下一輪同時成立。
  bool progressFirst = false;

  /// 這一輪是全面同步時，等它結果的人（[SyncService.syncAll]）。
  Completer<FullSyncResult>? fullWaiters;

  /// 排著的全面同步，等它結果的人。
  Completer<FullSyncResult>? nextFullWaiters;

  /// 整段做完時完成。
  late final Future<void> done;
}

/// 閱讀器或播放器把一本書登記成開著的一筆（[SyncService.openBook]），關掉
/// 時放掉自己這一筆（[release]）。同一本書可能同時有兩筆：目錄改了從詳情
/// 點章節、換源、反轉目錄都是新閱讀器先開、舊的才關，舊的放掉自己那筆，
/// 新的那筆照樣算開著。放兩次只算一次。
final class OpenBookHold {
  OpenBookHold(this.key, [this._onRelease]);

  /// 書名加作者（[ProgressSync.keyOf]），登記當下算好：之後書改名或換了
  /// 指紋，放掉的還是登記的那一筆。
  final String key;

  final void Function(OpenBookHold hold)? _onRelease;
  bool _released = false;

  void release() {
    if (_released) return;
    _released = true;
    _onRelease?.call(this);
  }
}

/// 多台手機同步（ADR 0039）：每種資料（[SyncKind]）讀雲端、每筆合併、
/// 寫回。日常只同步閱讀進度（[syncProgress]），全部種類要使用者按「立即
/// 全面同步」（[syncAll]，ADR 0046）。同一時間只跑一次；跑的途中又有人要
/// 同步，跑完再補一次。
class SyncService {
  SyncService({
    SyncSettings? settings,
    SyncBaseStorage? bases,
    SyncStore? Function(
      SyncSpace space,
      WebDavAccount? webDav,
      String? googleAccount,
    )?
    storeFactory,
    this._bookDao,
    this._chapterDao,
    this._database,
    List<SyncKind> Function(SyncService service)? kinds,
    GoogleDriveAuth? googleAuth,
    DateTime Function()? clock,
    SyncRunner? runner,
    int? maxDataFileBytes,
  }) : _settings = settings ?? SyncSettings(),
       _bases = bases ?? SyncBaseStorage(),
       _googleAuth = googleAuth ?? GoogleSignInDriveAuth.instance,
       _storeFactory =
           storeFactory ??
           ((space, webDav, googleAccount) => _defaultStore(
             space,
             webDav,
             googleAccount,
             googleAuth ?? GoogleSignInDriveAuth.instance,
           )),
       _kinds = kinds ?? _defaultKinds,
       _clock = clock ?? DateTime.now,
       _runner = runner ?? runSyncWorkInBackground,
       _maxDataFileBytes = maxDataFileBytes ?? SyncLimits.maxDataFileBytes;

  static SyncService instance = SyncService();

  final SyncSettings _settings;
  final SyncBaseStorage _bases;
  final SyncStore? Function(
    SyncSpace space,
    WebDavAccount? webDav,
    String? googleAccount,
  )
  _storeFactory;
  final GoogleDriveAuth _googleAuth;
  final BookDao? _bookDao;
  final ChapterDao? _chapterDao;

  /// 看書源與替換規則有沒有改（[_watchEdits]）；沒給時用 App 的資料庫。
  final AppDatabase? _database;
  final List<SyncKind> Function(SyncService service) _kinds;
  final DateTime Function() _clock;

  /// 合併計算交給誰跑：預設背景 isolate；元件測試的假時間等不到 isolate
  /// 回覆，給 [runSyncWorkInline]。
  final SyncRunner _runner;

  /// 合併後一份同步檔的上限；測試換成小數字。
  final int _maxDataFileBytes;

  final Lock _lock = Lock();

  /// 同一份檔案被別台同時寫入時，重讀再合併的次數。
  static const int _maxAttempts = 3;

  final ValueNotifier<SyncStatus> status = ValueNotifier(const SyncStatus());

  /// 上次全面同步失敗（含取消前就失敗）的原因，下一次全面同步成功才清。
  /// 日常同步成功時 [SyncStatus.error] 退回這個，不把全面同步的原因清掉。
  String? _fullSyncError;

  /// 閱讀器開著的書：全部同步時不改這幾本（進度由閱讀器自己跳，移出書架
  /// 與使用者改的資料等關掉後下次同步）。每個閱讀器、播放器各登記一筆，
  /// 同一本書還有一筆沒放掉就算開著。
  final Set<OpenBookHold> _openBooks = {};

  /// 登記過幾次開書：看得出一輪同步的途中有沒有書被打開過。
  int _opened = 0;

  /// 退到背景時自己存好進度再送的閱讀器與播放器（[uploadsOnHide]）。
  final Set<Object> _hideUploaders = {};

  /// 換同步空間或停用時加一：之前抓到、還沒 commit 的進度屬於舊的空間，
  /// 不再記進上次同步的紀錄。
  int _generation = 0;

  /// 正在跑的那一段同步；閒著時是 null。
  _SyncRun? _run;

  /// Google 系統登入畫面會使 App 暫停／恢復，這段期間不需要額外同步舊空間。
  bool _authorizingGoogleDrive = false;

  static SyncStore? _defaultStore(
    SyncSpace space,
    WebDavAccount? webDav,
    String? googleAccount,
    GoogleDriveAuth googleAuth,
  ) {
    return switch (space) {
      SyncSpace.none => null,
      SyncSpace.webdav when webDav != null => WebDavSyncStore(
        url: webDav.url,
        user: webDav.user,
        password: webDav.password,
      ),
      SyncSpace.googleDrive when googleAccount != null => GoogleDriveSyncStore(
        auth: googleAuth,
        account: googleAccount,
      ),
      SyncSpace.webdav || SyncSpace.googleDrive => null,
    };
  }

  /// 閱讀進度這一種：日常同步與全面同步用的同一份設定。
  ProgressSync get progress => ProgressSync(
    bookDao: _bookDao ?? getIt<BookDao>(),
    chapterDao: _chapterDao ?? getIt<ChapterDao>(),
    isOpen: isBookOpen,
    run: _runner,
    repeatedTitles: _repeatedTitles,
  );

  /// 「同步本地書」用的，綁著目前設定的同步空間；沒設定時是 null。取同步
  /// 空間與作廢別的空間的紀錄在 [_lock] 裡做，之後的上傳下載不佔這把鎖：
  /// 一本書要傳好幾分鐘，日常的進度同步照常跑（兩邊讀寫不同的檔）。
  Future<LocalBookSync?> localBooks() async {
    final store = await _lock.synchronized(() async {
      final store = await _store();
      if (store != null) await _claimBases();
      return store;
    });
    if (store == null) return null;
    return LocalBookSync(
      store: store,
      bases: _bases,
      bookDao: _bookDao ?? getIt<BookDao>(),
      chapterDao: _chapterDao ?? getIt<ChapterDao>(),
      run: _runner,
      clock: _clock,
      isOpen: isBookOpen,
      syncProgress: _requestProgress,
    );
  }

  /// 書名加作者是 [key] 的書正開在閱讀器裡（[openBook]）。
  bool isBookOpen(String key) => _openBooks.any((hold) => hold.key == key);

  /// 全面同步的順序：閱讀進度最先。書源先到，書架上新加的書才
  /// 找得到書源；書先加進書架，進度才套用得上，所以書架之後再同步一次進度
  /// （只在中間有套用改動時，[_syncOnce]）。
  static List<SyncKind> _defaultKinds(SyncService service) => [
    service.progress,
    SourceSync(),
    ReplaceRuleSync(),
    BookshelfSync(isOpen: service.isBookOpen),
    service.progress,
    ShelfGroupSync(isOpen: service.isBookOpen),
    BookmarkSync(),
    HighlightSync(),
    AiFindSync(),
    ReadStatsSync(settings: service._settings, bases: service._bases),
    SettingsSync(),
    ...LoginDataSync.kinds(),
  ];

  /// 讀出設定，更新 [status]。
  Future<void> load() async {
    // 還原備份直接改了同步設定、還沒同步過（[_claimBases] 還沒跑）：上一個
    // 空間的時間不算，升級前存的沒記空間，照合併紀錄屬於誰判斷。
    final owner = (await _bases.readJson(_ownerFile))['space'];
    if (owner != await _settings.identity()) await _settings.forgetLastSync();
    final lastSyncAt = await _settings.lastSyncAt();
    status.value = status.value.copyWith(
      space: await _settings.space(),
      lastSyncAt: lastSyncAt,
      clearLastSyncAt: lastSyncAt == null,
    );
  }

  /// 同一個同步空間沿用同一個 store：Google 雲端硬碟的 store 每次新建立都
  /// 會另開一條連線，開書抓進度時重新連線要一秒多。身分（空間、網址、帳號、
  /// 帳密）變了或停用時換掉。
  SyncStore? _cachedStore;
  String? _cachedStoreIdentity;

  /// 目前設定的同步空間。要寫入的只在 [_lock] 裡呼叫：讀設定到用完同步空間
  /// 之間，不會被停用或換帳號插進來，寫到已經不用的空間。
  Future<SyncStore?> _store() async {
    final space = await _settings.space();
    final webDav = await _settings.webDavAccount();
    final googleAccount = await _settings.googleAccount();
    final identity = _identityOf(space, webDav, googleAccount);
    if (_cachedStoreIdentity == identity) return _cachedStore;
    final store = _storeFactory(space, webDav, googleAccount);
    _cachedStore = store;
    _cachedStoreIdentity = identity;
    return store;
  }

  /// 同步空間的身分。WebDAV 帶帳密：只改了密碼也要用新的連線。沒同步空間
  /// 也是身分之一，換過去之後不再重試。
  static String _identityOf(
    SyncSpace space,
    WebDavAccount? webDav,
    String? googleAccount,
  ) => switch (space) {
    SyncSpace.none => 'none',
    SyncSpace.webdav =>
      'webdav\t${webDav?.url.trim() ?? ''}\t${webDav?.user ?? ''}'
          '\t${webDav?.password ?? ''}',
    SyncSpace.googleDrive => 'google_drive\t${googleAccount ?? ''}',
  };

  /// 上次同步的紀錄屬於哪個同步空間的檔名。
  static const String _ownerFile = 'owner';

  /// 上次同步的紀錄是另一個同步空間的（在「同步空間」換了，或還原備份直接
  /// 改了同步設定），就全部作廢，照從沒同步過合併；不然會拿另一個空間的
  /// 紀錄判斷，把舊資料當成新的改動蓋掉這個空間。只在 [_lock] 裡呼叫。
  /// 回傳是不是換了空間。
  Future<bool> _claimBases() async {
    final identity = await _settings.identity();
    final owner = (await _bases.readJson(_ownerFile))['space'];
    if (owner == identity) return false;
    _generation++;
    _forgetSettled();
    await _bases.clear();
    await _bases.writeJson(_ownerFile, {'space': identity});
    await _settings.forgetLastSync();
    status.value = status.value.copyWith(clearLastSyncAt: true);
    return true;
  }

  /// 選好同步空間之後的狀態：上次全面同步的時間照這個空間的（換了空間時
  /// 沒有）；換了空間時上一個空間的錯誤也不留。
  Future<void> _showSpace(SyncSpace space, {required bool changed}) async {
    final lastSyncAt = await _settings.lastSyncAt();
    if (changed) _fullSyncError = null;
    status.value = status.value.copyWith(
      space: space,
      lastSyncAt: lastSyncAt,
      clearLastSyncAt: lastSyncAt == null,
      clearError: changed,
    );
  }

  /// 改用 [account] 的 WebDAV：先試連，連得上才存起來。換了空間照從沒同步過
  /// 合併；同一個空間（只改了密碼）留著上次同步的紀錄。接著由畫面開進度框
  /// 全面同步一次（`runFullSync`；使用者 2026-11-03 定的：選好就全面同步）。
  /// 連線的途中又選了別的或停用了，這次就不算，傳回 false。
  Future<bool> useWebDav(WebDavAccount account) async {
    final choice = ++_spaceChoice;
    final store = _storeFactory(SyncSpace.webdav, account, null);
    await store!.check();
    return _pickSpace(
      SyncSpace.webdav,
      choice,
      () => _settings.useWebDav(account),
    );
  }

  /// 使用者第幾次選同步空間（停用也算）。連線要等，途中可以離開去改選或
  /// 停用：只認最後一次，晚連上的不蓋掉它。
  int _spaceChoice = 0;

  /// 連上了：第 [choice] 次還是最後一次選的，才用 [save] 存起來。
  Future<bool> _pickSpace(
    SyncSpace space,
    int choice,
    Future<void> Function() save,
  ) => _lock.synchronized(() async {
    if (choice != _spaceChoice) return false;
    await save();
    await _showSpace(space, changed: await _claimBases());
    return true;
  });

  /// 改用這個 Google 帳號的雲端硬碟：跳出 Google 登入與授權，連得上才存起來；
  /// 接著由畫面開進度框全面同步一次（同 [useWebDav]）。只在使用者按了按鈕時
  /// 呼叫；授權失效後重新登入同一個帳號也走這裡，留著上次同步的紀錄。
  Future<bool> useGoogleDrive() async {
    final choice = ++_spaceChoice;
    _authorizingGoogleDrive = true;
    try {
      final account = await _googleAuth.signIn();
      final store = _storeFactory(SyncSpace.googleDrive, null, account);
      await store!.check();
      return await _pickSpace(
        SyncSpace.googleDrive,
        choice,
        () => _settings.useGoogleDrive(account),
      );
    } finally {
      _authorizingGoogleDrive = false;
    }
  }

  Future<void> disable() async {
    _spaceChoice++;
    // 一按就排隊、在裡面做完：接著馬上選的新空間排在後面，不會被清掉。
    final wasGoogle = await _lock.synchronized(() async {
      final wasGoogle = await _settings.space() == SyncSpace.googleDrive;
      _generation++;
      _forgetSettled();
      await _settings.disable();
      await _bases.clear();
      _cachedStore = null;
      _cachedStoreIdentity = null;
      _fullSyncError = null;
      status.value = const SyncStatus();
      return wasGoogle;
    });
    if (wasGoogle) {
      try {
        await _googleAuth.signOut();
      } catch (error, stackTrace) {
        AppLog.e('登出 Google 帳號失敗', error: error, stackTrace: stackTrace);
      }
    }
  }

  /// 把 [book] 登記成開著：背景的同步不改它，由閱讀器自己跳。關掉時放掉
  /// 傳回的這一筆（[OpenBookHold.release]），不影響同一本書的其他閱讀器。
  OpenBookHold openBook(Book book) {
    final hold = OpenBookHold(ProgressSync.keyOf(book), _openBooks.remove);
    _openBooks.add(hold);
    _opened++;
    return hold;
  }

  /// 日常的同步（開 App、回到前景、退到背景、離開閱讀器、讀書途中畫面停住
  /// 時）：只同步閱讀進度，不等結果。其他資料在主執行緒上比對很重，開書時
  /// 跟著跑會讓動畫掉幀，只在使用者按「立即全面同步」時同步（[syncAll]，
  /// ADR 0046）。正在同步時，跑完再補一次。
  void syncProgress() => unawaited(_requestProgress());

  /// 全面同步：書架、書源、替換規則、設定、登入資料……全部種類。使用者在
  /// 「備份與同步」按「立即全面同步」、或剛選好同步空間時呼叫。正在同步時
  /// 不搶先，排在後面，那一輪做完就傳回它怎麼結束（之後補跑的輪次不等）。
  /// 失敗也記在 [status]、不丟出來；沒設定同步空間時什麼都不做。
  Future<FullSyncResult> syncAll() {
    final run = _run;
    if (run == null) return _start(SyncPhase.full).fullWaiters!.future;
    run.next = _Next.full;
    return (run.nextFullWaiters ??= Completer<FullSyncResult>()).future;
  }

  /// 取消全面同步：正在跑的那一輪目前這一種做完就停，已經寫完的種類留著，
  /// 不回滾；還沒開始的那一輪不跑。之後才要求的進度同步照常補跑。
  void cancelSync() {
    final run = _run;
    if (run == null) return;
    // 排的時候可能也有人要過進度（退到背景、有聲書存好進度），分不出來就
    // 照要過算，不漏送。
    if (run.next == _Next.full) {
      run.next = _Next.progress;
      run.nextFullWaiters?.complete(const FullSyncStopped());
      run.nextFullWaiters = null;
    }
    // 排隊改完才通知：聽到「停下中」才要求的全面同步排在後面，不被這次取消。
    if (run.round == SyncPhase.full) {
      run.round = SyncPhase.stopping;
      if (status.value.phase == SyncPhase.full) {
        status.value = status.value.copyWith(phase: SyncPhase.stopping);
      }
    }
  }

  /// App 進入背景時同步本機改動；Google 帳號選取造成的暫停不算。閱讀器或
  /// 播放器開著時由它們存好進度再送（[uploadsOnHide]），這裡不另排一輪：
  /// 退到背景只同步一輪，而且讀的是存好之後的進度。
  void syncBeforeBackground() {
    if (_authorizingGoogleDrive || _hideUploaders.isNotEmpty) return;
    syncProgress();
  }

  /// [owner]（閱讀器、播放器）開著、退到背景時會自己存好進度再
  /// [requestSyncProgressFirst]：[on] 是 true 時登記，關掉或不再上傳時傳
  /// false。
  void uploadsOnHide(Object owner, bool on) {
    if (on) {
      _hideUploaders.add(owner);
    } else {
      _hideUploaders.remove(owner);
    }
  }

  /// 離開閱讀器、剛存好閱讀進度時用：同步閱讀進度，而且優先送出。正在全面
  /// 同步的話，不等這一輪全部做完，目前這一種做完就先把進度再同步一次，
  /// 另一台才在幾秒內拿得到。
  void requestSyncProgressFirst() {
    // 閒著時開始的那一輪本來就先做進度。
    _run?.progressFirst = true;
    syncProgress();
  }

  /// 要一輪進度同步；傳回整段（含補跑的輪次）做完的時候。
  Future<void> _requestProgress() {
    if (_run case final run?) {
      if (run.next == _Next.none) run.next = _Next.progress;
      return run.done;
    }
    return _start(SyncPhase.progress).done;
  }

  _SyncRun _start(SyncPhase round) {
    final run = _SyncRun(round);
    if (round == SyncPhase.full) run.fullWaiters = Completer<FullSyncResult>();
    _run = run;
    run.done = _runRounds(run);
    return run;
  }

  /// 一輪接一輪跑到沒有排著的。最後一次看排隊和放下 [_run] 在同一步：之後
  /// 才要求的開新的一段，不會排進已經不再看的隊。
  Future<void> _runRounds(_SyncRun run) async {
    final timer = Stopwatch()..start();
    var rounds = 0;
    var settled = false;
    try {
      while (true) {
        rounds++;
        final result = await _syncOnce(run);
        run.fullWaiters?.complete(result);
        run.fullWaiters = null;
        switch (run.next) {
          case _Next.none:
            settled = true;
            return;
          case _Next.progress:
            run.round = SyncPhase.progress;
          case _Next.full:
            run.round = SyncPhase.full;
            run.fullWaiters = run.nextFullWaiters;
            run.nextFullWaiters = null;
        }
        run.next = _Next.none;
      }
    } finally {
      // 出錯跳出來的話，等著的人也放掉。
      run.fullWaiters?.complete(const FullSyncFailed('同步失敗'));
      run.nextFullWaiters?.complete(const FullSyncFailed('同步失敗'));
      _finishRun();
      // 放下之後才記：記日誌時要求的同步開新的一段，不排進已經不再看的隊。
      if (settled &&
          status.value.enabled &&
          timer.elapsedMilliseconds >= 1000) {
        AppLog.i('同步總耗時：${timer.elapsedMilliseconds}ms，共 $rounds 輪');
      }
    }
  }

  /// 整段（包含途中補跑的輪次）結束。先放下 [_run] 再通知畫面：聽到「同步
  /// 完成」時又要求同步的，會開新的一段，不會拿到這一段的 future。
  void _finishRun() {
    _run = null;
    status.value = status.value.copyWith(
      phase: SyncPhase.idle,
      clearProgress: true,
    );
  }

  /// 開 App 進場播完時：讀出設定、同步一次閱讀進度，並開始數這台的改動
  /// （[_watchEdits]）。
  Future<void> start() async {
    try {
      await load();
    } catch (error, stackTrace) {
      AppLog.e('讀同步設定失敗', error: loggableError(error), stackTrace: stackTrace);
      return;
    }
    _watchEdits();
    await _requestProgress();
  }

  /// App 回到前景：同步閱讀進度，把別台在這段時間讀到的地方接過來。開著
  /// 的書由閱讀器自己抓（[pullProgress]）。
  void syncAfterResume() {
    if (_authorizingGoogleDrive) return;
    syncProgress();
  }

  final List<StreamSubscription<void>> _edits = [];

  /// 這台改了幾次，鍵是 [SyncKind.name]；只數閱讀進度、書源、替換規則、
  /// 書籤與標註（[_watchEdits]）。
  final Map<String, int> _localEdits = {};

  /// 上次同步時兩邊都沒變的種類：當時雲端檔的版本與這台改了幾次。之後兩邊
  /// 都還一樣，就不讀出整份來比（書源可能有幾百個），只問一次雲端檔的版本。
  final Map<String, ({String version, int edits})> _settled = {};

  /// 上次同步進度後兩邊都不用再改：當時雲端那份的內容與這台改了幾次。之後
  /// 兩邊都還一樣就不必再比；比一次要讀出整個書架。切換 App 就會同步一次，
  /// 多半什麼都沒變。直接比內容，不靠版本。
  ({String content, int edits})? _settledProgress;

  /// 上次解開的雲端進度。內容一樣就不再解一次。
  ({String content, Map<String, SyncRecord> records})? _decodedProgress;

  void _forgetSettled() {
    _settled.clear();
    _settledProgress = null;
  }

  /// 開始聽資料庫的變動（[_watchEdits]）才有；沒聽就每次都問。
  RepeatedTitles? _repeatedTitles;

  /// 數閱讀進度（書與目錄）、書源、替換規則、書籤與標註改了幾次，給
  /// [_settled]、[_settledProgress] 判斷這台有沒有改過；改了不自動同步。
  /// 同步自己套用雲端的改動也算，下次會整份比一次。
  void _watchEdits() {
    if (_edits.isNotEmpty) return;
    final db =
        _database ??
        (getIt.isRegistered<AppDatabase>() ? getIt<AppDatabase>() : null);
    if (db == null) return;
    for (final (tables, kind) in <(List<TableInfo>, String)>[
      ([db.books, db.chapters], ProgressSync.kind),
      ([db.bookSources], SourceSync.kind),
      ([db.replaceRules], ReplaceRuleSync.kind),
      ([db.bookmarks], BookmarkSync.kind),
      ([db.highlights], HighlightSync.kind),
    ]) {
      _localEdits[kind] = 0;
      _edits.add(
        db
            .tableUpdates(TableUpdateQuery.onAllTables(tables))
            .listen((_) => _localEdits.update(kind, (count) => count + 1)),
      );
    }
    final repeated = _repeatedTitles = RepeatedTitles();
    _edits.add(
      db.tableUpdates().listen(
        (updates) => repeated.databaseChanged(
          updates,
          chapters: db.chapters.actualTableName,
        ),
      ),
    );
  }

  /// 同步一輪：[run] 這一輪是全面同步時全部種類，否則只有閱讀進度。傳回
  /// 這一輪怎麼結束（只同步進度的那種沒人看）。
  Future<FullSyncResult> _syncOnce(_SyncRun run) async {
    final full = run.round != SyncPhase.progress;
    final kindTimes = <String, int>{};
    try {
      return await _lock.synchronized(() async {
        final store = await _store();
        if (store == null) return const FullSyncDone();
        status.value = status.value.copyWith(
          phase: run.round,
          clearProgress: true,
        );
        // 換了同步空間就作廢上次同步的紀錄，只同步進度時也要。
        await _claimBases();
        // 一種資料失敗不擋其他種：都試過一次，再報第一個失敗。
        Object? failure;
        StackTrace? failureStack;
        // 排了兩次的種類，第二次只在中間有別種套用了改動時才跑。
        final appliedAfter = <String, bool>{};
        final kinds = full
            ? _kinds(this)
            : _kinds(this).whereType<ProgressSync>().take(1).toList();
        for (final (index, kind) in kinds.indexed) {
          // 取消在種類之間停：寫到一半的那一種做完，已經寫完的留著。按取消
          // 之前就失敗的那一種照樣記下、告訴讀者。
          if (run.round == SyncPhase.stopping) {
            return FullSyncStopped(
              failure: failure == null ? null : _recordFailure(failure, full),
            );
          }
          if (appliedAfter[kind.name] == false) continue;
          appliedAfter[kind.name] = false;
          // 這一種讀這台資料的時候，要求優先送出的進度已經存好了。
          if (kind is ProgressSync) run.progressFirst = false;
          status.value = status.value.copyWith(
            progress: (kind: kind.name, step: index + 1, total: kinds.length),
          );
          final kindTimer = Stopwatch()..start();
          try {
            if (await _syncKind(store, kind)) {
              appliedAfter.updateAll((name, _) => name != kind.name);
            }
          } catch (error, stackTrace) {
            // 整個空間用不了（連不上、授權失效）才停下；只有這一份檔案被
            // 拒絕（[SyncStoreException.file]），其他種類照常同步，最後仍
            // 報第一個失敗。
            if (error is SyncStoreException && error.wholeSpace) rethrow;
            AppLog.e(
              '同步 ${kind.name} 失敗',
              error: loggableError(error),
              stackTrace: stackTrace,
            );
            failure ??= error;
            failureStack ??= stackTrace;
          } finally {
            kindTimes.update(
              kind.name,
              (elapsed) => elapsed + kindTimer.elapsedMilliseconds,
              ifAbsent: () => kindTimer.elapsedMilliseconds,
            );
          }
          if (run.progressFirst) {
            run.progressFirst = false;
            await _syncProgressAgain(store, kinds);
          }
        }
        if (failure != null) {
          Error.throwWithStackTrace(failure, failureStack!);
        }
        if (!full) {
          // 日常同步只清自己的錯，全面同步失敗的原因留著。
          status.value = status.value.copyWith(
            error: _fullSyncError,
            clearError: _fullSyncError == null,
          );
          return const FullSyncDone();
        }
        // 「上次全面同步」只記全面同步：其他資料到這時才算同步過。最後一種
        // 做著時按了取消的，也是全部做完了。
        final now = _clock();
        await _settings.setLastSyncAt(now);
        _fullSyncError = null;
        status.value = status.value.copyWith(lastSyncAt: now, clearError: true);
        return const FullSyncDone();
      });
    } catch (error, stackTrace) {
      AppLog.e('同步失敗', error: loggableError(error), stackTrace: stackTrace);
      return FullSyncFailed(_recordFailure(error, full));
    } finally {
      if (kindTimes.values.any((ms) => ms >= 500)) {
        AppLog.i(
          '同步各類耗時（ms）：${kindTimes.entries.map((e) => '${e.key}=${e.value}').join('、')}',
        );
      }
    }
  }

  /// 同步途中有人要進度優先送出：把閱讀進度再同步一次，之後才接著做下一種。
  /// 失敗只記下來：這一輪本來就會報錯，下一次同步也還會再送。
  Future<void> _syncProgressAgain(SyncStore store, List<SyncKind> kinds) async {
    final progress = kinds.whereType<ProgressSync>().firstOrNull;
    if (progress == null) return;
    try {
      await _syncKind(store, progress);
    } catch (error, stackTrace) {
      AppLog.e(
        '優先同步閱讀進度失敗',
        error: loggableError(error),
        stackTrace: stackTrace,
      );
    }
  }

  /// 把這一輪的失敗寫進 [status]，傳回給讀者看的原因；[full] 是全面同步
  /// 的那一輪，原因留到下一次全面同步成功（[_fullSyncError]）。
  String _recordFailure(Object error, bool full) {
    final message = _messageOf(error);
    if (full) _fullSyncError = message;
    status.value = status.value.copyWith(error: message);
    return message;
  }

  static String _messageOf(Object error) => switch (error) {
    SyncStoreException(:final message) => message,
    FormatException() => '同步空間裡的檔案不是夜讀寫的，沒有動它',
    _ => '同步失敗',
  };

  /// 同步一種資料：讀雲端、每筆和上次同步時三方比對、寫回雲端，再把雲端
  /// 較新的套用到這台。傳回有沒有套用到這台。
  Future<bool> _syncKind(SyncStore store, SyncKind kind) async {
    final edits = _localEdits[kind.name];
    if (_settled[kind.name] case final last? when last.edits == edits) {
      final version = await store.version(kind.fileName);
      // 問版本的這段時間這台又改了，就照常整份比。
      if (version == last.version && _localEdits[kind.name] == edits) {
        return false;
      }
    }
    _settled.remove(kind.name);
    final isProgress = kind is ProgressSync;
    final opened = _opened;
    final noneOpen = _openBooks.isEmpty;
    final fingerprint = kind.fingerprint;
    for (var attempt = 1; ; attempt++) {
      // 讀寫同步空間、讀這台的資料、套用在主執行緒；解 JSON、算指紋、比對
      // 與編碼在背景 isolate（ADR 0046）。
      final file = await store.read(kind.fileName);
      if (isProgress) {
        if (_settledProgress case final last?
            when last.content == file?.content &&
                last.edits == _localEdits[kind.name]) {
          return false;
        }
        _settledProgress = null;
      }
      final remote = file == null
          ? <String, SyncRecord>{}
          : isProgress
          ? await _decodeProgress(file.content)
          : await decodeSyncFileOn(_runner, file.content, kind.prune);
      final base = await _bases.read(kind.name);
      final lastBase = Map.of(base);
      final now = _clock().millisecondsSinceEpoch;
      SyncMergeInput inputFor(Map<String, SyncRecord> local) => SyncMergeInput(
        remote: remote,
        local: local,
        base: base,
        now: now,
        fingerprint: fingerprint,
        hasOwnTime: kind.hasOwnTime,
        syncsDeletion: kind.syncsDeletion,
        addedTimeOf: kind.addedTimeOf,
      );
      final plan = await planSyncMergeOn(
        _runner,
        inputFor(await kind.reconcile(await kind.local(), remote, base)),
      );
      final nextBase = plan.base;
      final toApply = [
        for (final MapEntry(:key, value: (:mine, print: _))
            in plan.incoming.entries)
          if (kind.canApply(key, mine)) key,
      ];

      final changesRemote = plan.upload != null;
      if (plan.upload case final upload?) {
        // 兩台各自沒超限、合併後卻超過：不能把別台讀不回來的檔寫上去，
        // 也不動上次同步的基準，讓這一類照失敗處理。
        if (_maxDataFileBytes < store.maxDataFileBytes) {
          SyncLimits.checkDataFile(upload, _maxDataFileBytes);
        }
        try {
          // 試到最後一次仍被別台搶先，就不再比版本直接寫：寧可蓋掉別台
          // 剛寫的（下次同步會再合併回來），不讓同步一直失敗。
          final lastTry = attempt >= _maxAttempts;
          await store.write(
            kind.fileName,
            upload,
            ifVersion: lastTry ? null : file?.version,
            ifAbsent: !lastTry && file == null,
          );
        } on SyncConflict {
          continue;
        }
      }

      var appliedAny = false;
      if (toApply.isNotEmpty) {
        // 寫雲端的這段時間，這台可能又改了（書被打開讀了幾頁、書源剛編輯
        // 過）：和合併時不同的不套用，上次同步的紀錄留著，下次重新比。
        // 讀完馬上比，不交給背景 isolate：等它回覆的空檔裡使用者改的會被
        // 漏看、蓋掉。只算要套用的那幾筆。
        final fresh = inputFor(await kind.local());
        final ready = <String, SyncRecord>{
          for (final key in toApply)
            if (timedSyncRecordOf(fresh, key) case final current
                when _printOf(fingerprint, current) ==
                        plan.incoming[key]!.print &&
                    kind.canApply(key, current))
              key: remote[key]!,
        };
        final applied = ready.isEmpty
            ? const <String, SyncRecord>{}
            : await kind.apply(ready);
        appliedAny = applied.isNotEmpty;
        for (final MapEntry(:key, value: mine) in applied.entries) {
          final theirs = ready[key]!;
          nextBase[key] = SyncBaseEntry(
            local: fingerprint(mine),
            remote: fingerprint(theirs),
            time: theirs.time,
          );
        }
      }
      // 沒變就不寫：日常同步多半什麼都沒變，不必每次都重寫、等它落到磁碟。
      if (!mapEquals(lastBase, nextBase)) {
        await _bases.write(kind.name, nextBase);
      }
      if (isProgress) {
        // 還有開著的書等著接雲端的進度時不能算：關掉之後要再比一次。雲端有、
        // 這台書架上沒有的不影響，加進書架就算這台改過。
        final waitsForOpenBook =
            (!noneOpen || opened != _opened) &&
            plan.incoming.values.any((incoming) => incoming.mine != null);
        if ((plan.upload ?? file?.content, edits)
            case (final content?, final edits?)
            when !appliedAny && !waitsForOpenBook) {
          _settledProgress = (content: content, edits: edits);
        }
        return appliedAny;
      }
      if ((file?.version, edits) case (final version?, final edits?)
          when !changesRemote && toApply.isEmpty) {
        _settled[kind.name] = (version: version, edits: edits);
      }
      return appliedAny;
    }
  }

  /// 解開雲端的進度檔（[ProgressSync]）；和上次的內容一樣就用上次解開的。
  Future<Map<String, SyncRecord>> _decodeProgress(String content) async {
    if (_decodedProgress case final last? when last.content == content) {
      return last.records;
    }
    final records = await decodeSyncFileOn(
      _runner,
      content,
      keepEverySyncRecord,
    );
    _decodedProgress = (content: content, records: records);
    return records;
  }

  static String? _printOf(SyncFingerprint fingerprint, SyncRecord? record) =>
      record == null ? null : fingerprint(record);

  /// 閱讀器開書、App 回到前景時抓這本書的雲端進度（整次同步不改開著的
  /// 書）：比這台的新才傳回，否則 null。連不上、沒設定同步空間也是 null，
  /// 閱讀器照常停在原處。
  ///
  /// 不等 [_lock]：回到前景時整次同步也在跑，這本書的進度不排在它後面。
  /// 這裡只讀不寫；寫上次同步的紀錄在 [PulledProgress.commit]，在鎖裡、
  /// 換過同步空間就不寫。
  Future<PulledProgress?> pullProgress(String bookUrl) async {
    try {
      final generation = _generation;
      final store = await _store();
      if (store == null) return null;
      final bookDao = _bookDao ?? getIt<BookDao>();
      final book = await bookDao.getByUrl(bookUrl);
      if (book == null) return null;
      final key = ProgressSync.keyOf(book);
      final file = await store.read(progress.fileName);
      if (file == null) return null;
      final theirs = (await _decodeProgress(file.content))[key];
      // 上次同步的紀錄是另一個同步空間的：當成從沒同步過，由下次同步作廢
      // 它（[_claimBases]）。
      final owned =
          (await _bases.readJson(_ownerFile))['space'] ==
          await _settings.identity();
      final base = owned
          ? await _bases.read(ProgressSync.kind)
          : const <String, SyncBaseEntry>{};
      final chapterDao = _chapterDao ?? getIt<ChapterDao>();
      // 和整次同步一樣讀目錄補上章指紋與章名重複，指紋才和上次同步的紀錄
      // 對得上。
      final mine = await ProgressSync.recordOn(book, chapterDao);
      final decision = decideSync(
        local: mine,
        remote: theirs,
        // 鍵底下換了一本時舊的紀錄不算數，同整次同步（[ProgressSync.reconcile]）。
        base: switch (base[key]) {
          final last? when ProgressSync.baseHolds(mine, last) => last,
          _ => null,
        },
        fingerprint: ProgressSync.fingerprintOf,
      );
      if (decision != SyncDecision.apply ||
          theirs == null ||
          generation != _generation) {
        return null;
      }
      // 雲端比較新還不夠：讀到的位置也要在這台後面才接。兩台螢幕大小不同，
      // 開書對齊行首存下的位置常差幾行；只看誰新會往回跳（使用者
      // 2026-11-26）。
      if (!ProgressSync.isAhead(
        book: book,
        remote: theirs,
        titles: await chapterDao.titlesByBook(book.bookUrl),
        ids: await ProgressSync.chapterIdsOf(book, chapterDao),
      )) {
        return null;
      }
      return PulledProgress(
        SyncedProgress.fromRecord(theirs),
        (applied) async {
          // 閱讀器給的是記憶體裡的書（[ProgressSync.recordOf]），沒讀目錄：
          // 補上章名重複，指紋才和之後整次同步算的一樣。
          final marked = await ProgressSync.markRepeatedTitle(
            applied,
            bookUrl,
            chapterDao,
          );
          await _commitPulled(key, theirs, marked, generation);
        },
        isCurrent: () => generation == _generation,
        applyStored: () async {
          final current = await bookDao.getByUrl(bookUrl);
          if (current == null) return null;
          // 點書當下就抓的，到開書時這台可能已經被背景那輪推到更後面：
          // 寫入前照這台現在的位置再比一次，不在後面就不蓋。
          if (!await progress.isAheadOn(current, theirs)) return null;
          return progress.applyTo(current, theirs);
        },
      );
    } catch (error, stackTrace) {
      AppLog.e('抓雲端進度失敗', error: loggableError(error), stackTrace: stackTrace);
      return null;
    }
  }

  /// 閱讀器跳到雲端的進度、存好之後：存下的那一筆（[applied]）記成和雲端那筆
  /// 同步過。用存下的那一筆、不重讀資料庫：等這把鎖的期間又讀了幾頁的話，
  /// 新的位置下次同步看得出是改過的。
  Future<void> _commitPulled(
    String key,
    SyncRecord theirs,
    SyncRecord applied,
    int generation,
  ) {
    return _lock.synchronized(() async {
      if (generation != _generation) return;
      final base = await _bases.read(ProgressSync.kind);
      base[key] = SyncBaseEntry(
        local: ProgressSync.fingerprintOf(applied),
        remote: ProgressSync.fingerprintOf(theirs),
        time: theirs.time,
      );
      await _bases.write(ProgressSync.kind, base);
    });
  }
}
