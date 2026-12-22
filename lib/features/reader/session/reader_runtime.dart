import 'dart:async';

import 'package:dio/dio.dart' show CancelToken, DioException;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/chapter_alignment.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/features/reader/chapter/reader_content.dart';
import 'package:night_reader/features/reader/text_view/progress/reader_chapter_shares.dart';
import 'package:night_reader/features/reader/layout/reader_layout_spec.dart';
import 'package:night_reader/features/reader/use_cases/coordinators/reader_chapter_navigation_resolver.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

import 'reader_location.dart';
import 'reader_operation_token.dart';
import 'reader_progress_controller.dart';
import 'reader_state.dart';
import 'reader_state_machine.dart';

import 'reader_viewport_bridge.dart';

typedef ReaderVisibleLocationCapture = ReaderLocation? Function();

/// 交給頁面顯示的提示；某一章取不到時 [chapterIndex] 是那一章。
typedef ReaderUserNotice = ({String message, int? chapterIndex});
typedef ReaderViewportRestore = Future<bool> Function(ReaderLocation location);

/// 開書取不到正文的那一次：要開的位置，與接到的錯誤（沒有時是 null）。
final class ReaderUnavailable {
  const ReaderUnavailable(this.location, this.cause);

  final ReaderLocation location;
  final Object? cause;
}

class ReaderRuntime extends ChangeNotifier {
  factory ReaderRuntime({
    required Book book,
    required ReaderChapterRepository repository,
    required ReaderProgressController progressController,
    required ReaderLayoutSpec initialLayoutSpec,
    ReaderLocation? initialLocation,
  }) {
    final location =
        (initialLocation ??
                ReaderLocation(
                  chapterIndex: book.chapterIndex,
                  charOffset: book.charOffset,
                  visualOffsetPx: book.visualOffsetPx,
                ))
            .normalized();
    return ReaderRuntime._(
      repository: repository,
      progressController: progressController,
      initialLayoutSpec: initialLayoutSpec,
      initialLocation: location,
    );
  }

  ReaderRuntime._({
    required this.repository,
    required this.progressController,
    required ReaderLayoutSpec initialLayoutSpec,
    required ReaderLocation initialLocation,
  }) : _initialLocation = initialLocation,
       stateMachine = ReaderStateMachine(
         ReaderState(
           lifecycle: ReaderLifecycle.cold,
           committedLocation: initialLocation,
           visibleLocation: initialLocation,
           layoutSpec: initialLayoutSpec,
           layoutGeneration: 0,
           contentGeneration: repository.contentGeneration,
         ),
       ) {
    viewportBridge = ReaderViewportBridge(this);
  }

  final ReaderChapterRepository repository;
  final ReaderProgressController progressController;

  /// 開著的這本書。
  Book get book => progressController.book;

  /// 開書的位置，開書前跳章失敗時也回到這裡（[openBook]）。
  ReaderLocation _initialLocation;

  /// 開書開始了沒有（[openBook]）。開始之前不排正文，只記下要怎麼開：跳章
  /// 記在 [_jumpedBeforeOpen]，開書時開在那裡，不蓋掉使用者的選擇；版面
  /// 變了換掉開書要用的版面（[applyPresentation]）。先排了的話，開書會再排
  /// 一次，骨架長出、換上正文後又被紙蓋回去重長一次。
  bool _openStarted = false;
  ReaderLocation? _jumpedBeforeOpen;

  /// 開書前對好目錄（[alignChaptersBeforeOpen]）的那一次。
  Future<void>? _alignment;

  /// 開書前拿到的位置已經換成現在目錄的座標了沒（[_takeLocationRefresh]）：
  /// 之後才拿到的位置本來就是現在目錄的，不再換。
  bool _locationsRefreshed = false;

  /// 開書時目錄換過，開書前拿到的位置照它換成現在目錄的座標；沒換過是 null。
  ReaderLocation Function(ReaderLocation location)? _refreshLocation;

  /// 開書前拿到的位置照檔案裡的位置換算過（TXT 重新分章）：舊章名對不上
  /// 新目錄，開書時不再照書籤的章名對。
  bool _refreshedByPosition = false;

  /// 開書做完（含取不到正文）或閱讀器關掉時完成；開書前的跳章等它。
  final Completer<void> _openFinished = Completer<void>();
  final ReaderStateMachine stateMachine;
  final ChangeNotifier _viewportGeometryNotifier = ChangeNotifier();

  late final ReaderViewportBridge viewportBridge;

  bool disposed = false;
  ReaderUserNotice? _pendingUserNotice;
  ReaderLocation? get pendingLocation => stateMachine.pendingLocation;

  /// 正在跳到別章、還沒排好。同一章內的跳轉（例如拖進度條預覽）不算。
  bool get isJumpingToAnotherChapter {
    final operation = stateMachine.currentOperation;
    final target = pendingLocation;
    return operation != null &&
        operation.kind == ReaderOperationKind.jump &&
        target != null &&
        target.chapterIndex != state.visibleLocation.chapterIndex;
  }

  /// 正文正在照新的排版設定重排，或照新的內容設定（繁簡轉換、替換規則等）
  /// 重新載入，還沒排好。
  bool get isRebuildingText {
    final kind = stateMachine.currentOperation?.kind;
    return kind == ReaderOperationKind.presentation ||
        kind == ReaderOperationKind.contentReload;
  }

  ReaderState get state => stateMachine.state;

  /// 畫面上這一章，見 [ReaderStateMachine.visibleChapterIndex]。
  ValueListenable<int> get visibleChapterIndex =>
      stateMachine.visibleChapterIndex;

  int get chapterCount => repository.chapterCount;
  List<BookChapter> get chapters => repository.chapters;

  /// 目錄換過幾次；閱讀頁靠它換面板的目錄，不跟著跳章重建。
  int get chapterRevision => repository.chaptersRevision;

  void addViewportGeometryListener(VoidCallback listener) {
    _viewportGeometryNotifier.addListener(listener);
  }

  void removeViewportGeometryListener(VoidCallback listener) {
    _viewportGeometryNotifier.removeListener(listener);
  }

  BookChapter? chapterAt(int index) => repository.chapterAt(index);
  String titleFor(int index) => repository.titleFor(index);
  String? displayTitleFor(int index) => repository.displayTitleFor(index);
  String chapterUrlAt(int index) => chapterAt(index)?.url ?? '';

  // -- Viewport bridge delegation --

  void registerVisibleLocationCapture(
    Object owner,
    ReaderVisibleLocationCapture capture,
  ) {
    viewportBridge.registerVisibleLocationCapture(owner, capture);
  }

  void unregisterVisibleLocationCapture(Object owner) {
    viewportBridge.unregisterVisibleLocationCapture(owner);
  }

  void registerViewportRestore(Object owner, ReaderViewportRestore restore) {
    viewportBridge.registerViewportRestore(owner, restore);
  }

  void unregisterViewportRestore(Object owner) {
    final detachedActiveOwner = viewportBridge.unregisterViewportRestore(owner);
    if (!detachedActiveOwner || disposed) return;
    final operation = stateMachine.currentOperation;
    if (operation == null || !stateMachine.abandonOperation(operation)) return;
    notifyListeners();
  }

  ReaderLocation? captureVisibleLocation() =>
      viewportBridge.captureVisibleLocation();

  /// 這本書要換目錄了（改編碼）：停止存正文、停止寫進度；之後舊閱讀器關掉
  /// 也不再存。呼叫前先 [flushProgress]。
  void retire() {
    _retired = true;
    repository.retire();
    progressController.retire();
  }

  /// 換目錄失敗、閱讀器照舊時恢復。
  void resume() {
    _retired = false;
    repository.resume();
    progressController.resume();
  }

  bool _retired = false;

  Future<ReaderLocation?> saveProgress({
    ReaderLocation? location,
    bool immediate = true,
  }) async {
    if (_retired) return null;
    return viewportBridge.saveProgress(
      location: location,
      immediate: immediate,
    );
  }

  Future<ReaderLocation?> flushProgress() {
    if (_retired) return Future<ReaderLocation?>.value();
    return viewportBridge.flushProgress();
  }

  // -- Reader commands --

  /// 跳到 [chapterIndex] 章首。一開始就蓋紙；[settled] 給了的話，等它完成
  /// （例如收起目錄與紙蓋上的動畫播完）才開始載入（ADR 0018）。
  Future<void> jumpToChapter(int chapterIndex, {Future<void>? settled}) =>
      _jumpToChapter(chapterIndex, settled: settled);

  /// 跳到 [location]；[settled] 同 [jumpToChapter]。傳回有沒有真的定位到
  /// [location]：跳轉途中使用者自己捲動（[cancelJumpForUserScroll]）、被更新
  /// 的操作取代、那一章取不到、閱讀器關掉都傳回 false，畫面不在目標上。
  Future<bool> jumpToLocation(
    ReaderLocation location, {
    bool immediateSave = true,
    Future<void>? settled,
  }) =>
      _jumpToLocation(location, immediateSave: immediateSave, settled: settled);

  Future<bool> restoreFromLocation(ReaderLocation location) async {
    final token = beginRestoreOperation(location: location);
    try {
      return await _positionViewport(location: location, token: token);
    } on ReaderContentUnavailableException catch (error) {
      await _finishContentUnavailable(token, error);
      return false;
    } catch (error, stackTrace) {
      _rethrowOperationFailure(token, error, stackTrace);
    }
  }

  // -- Runtime-owned methods --

  ReaderUserNotice? takeUserNotice() {
    final notice = _pendingUserNotice;
    _pendingUserNotice = null;
    return notice;
  }

  /// 交給頁面顯示的提示；通知監聽者，頁面才會馬上取走並顯示。是某一章
  /// 取不到時帶著 [chapterIndex]。
  void emitUserNotice(String message, {int? chapterIndex}) {
    _pendingUserNotice = (message: message, chapterIndex: chapterIndex);
    notifyListeners();
  }

  /// 每章佔全書多少，全書進度照它算。開書時先讀好（[openBook]）再排正文：
  /// 頁尾第一次出現就是加權過的數字，之後不會在換場途中換數字。讀到之前
  /// 是 `even(0)`（章數對不上，照章數平均）。
  ValueListenable<ReaderChapterShares> get chapterShares => _chapterShares;
  final ValueNotifier<ReaderChapterShares> _chapterShares =
      ValueNotifier<ReaderChapterShares>(const ReaderChapterShares.even(0));

  /// 只讀資料庫（目錄已經載入）；讀不到就照章數平均，不擋開書。
  Future<void> _loadChapterShares() async {
    try {
      final shares = await repository.loadChapterShares();
      if (!disposed) _chapterShares.value = shares;
    } catch (error) {
      AppLog.w('讀每章長度失敗，全書進度照章數平均: $error');
    }
  }

  /// 本地書開書前先對好目錄（EPUB 的轉法版本、TXT 的分章版本）：目錄換過
  /// 時，開書的位置與開書前的跳章（都是舊目錄的座標）換成現在目錄的，畫面
  /// 記著的位置也一起換。之後才讀資料庫的位置（剛同步來的進度）就是現在
  /// 目錄的座標。只做一次；對不了的錯誤留給開書處理。
  Future<void> alignChaptersBeforeOpen() =>
      _alignment ??= _alignChaptersBeforeOpen();

  Future<void> _alignChaptersBeforeOpen() async {
    await repository.ensureChapters();
    if (disposed || _openStarted) return;
    final refresh = _takeLocationRefresh();
    if (refresh == null) return;
    _initialLocation = refresh.map(_initialLocation).normalized();
    final jumped = _jumpedBeforeOpen;
    if (jumped != null) _jumpedBeforeOpen = refresh.map(jumped);
    stateMachine
      ..updateVisibleLocation(_initialLocation)
      ..commitLocation(_initialLocation);
    notifyListeners();
  }

  /// 拿目錄換過的對照（[ReaderChapterRepository.takeLocationRefresh]），只拿
  /// 一次；目錄要先讀好。
  ReaderLocationRefresh? _takeLocationRefresh() {
    if (_locationsRefreshed) return null;
    _locationsRefreshed = true;
    final refresh = repository.takeLocationRefresh();
    if (refresh != null) {
      _refreshLocation = refresh.map;
      _refreshedByPosition = refresh.byPosition;
    }
    return refresh;
  }

  /// 先在背景讀開書位置那一章的正文，見 [prefetchChapter]。停在付費章節時
  /// 讀開書會改到的那一章（[_skipLockedChapter]）。
  void prefetchOpening() =>
      _prefetch(() => _skipLockedChapter(_initialLocation).chapterIndex);

  /// 先在背景讀第 [chapterIndex] 章的正文（讀資料庫、下載、轉換都不佔主
  /// 執行緒），換頁還在播、紙還在蓋時就開始，排版時直接拿到
  /// （[ReaderOpening.prefetchOnTap]，ADR 0097）。讀不到的由排版那時照常
  /// 處理；本地書開書前可能要重新分章，不先讀；付費章節不抓（ADR 0057）。
  /// 同一章正在讀時共用那一次（`ReaderChapterRepository.loadContent`）。
  void prefetchChapter(int chapterIndex) => _prefetch(() => chapterIndex);

  /// 目錄讀好之後才決定讀哪一章、是不是付費章節：還沒有目錄的書（同步來的）
  /// 點下去時還不知道。
  void _prefetch(int Function() chapterIndex) {
    if (disposed || book.isLocal) return;
    Future<void> read() async {
      await repository.ensureChapters();
      if (disposed) return;
      final index = chapterIndex();
      final chapter = repository.chapterAt(index);
      if (chapter == null || chapter.isLocked) return;
      await repository.loadContent(index);
    }

    unawaited(read().then<void>((_) {}, onError: (Object _) {}));
  }

  /// 開書，停在建立時給的位置；給了 [at]（開書前才從資料庫讀到的較新位置，
  /// 例如剛同步來的）就改停在那裡，之後跳章失敗也回到這裡。開書前使用者
  /// 已經跳章（例如在換頁動畫期間開了目錄），開在跳去的地方。給了
  /// [chapterTitle]（從書籤開書）時，讀到目錄後照章名對到這台目錄的那一章：
  /// 開書前目錄可能還沒抓，位置裡的章節序號是別處的座標。
  Future<void> openBook({ReaderLocation? at, String? chapterTitle}) async {
    try {
      await _openBook(at: at, chapterTitle: chapterTitle);
    } finally {
      if (!_openFinished.isCompleted) _openFinished.complete();
    }
  }

  Future<void> _openBook({ReaderLocation? at, String? chapterTitle}) async {
    _openStarted = true;
    if (at != null) _initialLocation = at.normalized();
    final jumped = _jumpedBeforeOpen;
    _jumpedBeforeOpen = null;
    var location = jumped ?? _initialLocation;
    final token = stateMachine.beginOpen(location: location);
    notifyListeners();
    try {
      // 目錄取不到的失敗和排版時一樣交給下面處理；目錄有了才讀每章長度
      // （幾十毫秒，這時紙剛蓋上），讀好才排正文。
      await repository.ensureChapters();
      await _loadChapterShares();
      if (!isCurrentOperationToken(token)) return;
      // 開書前沒先對好目錄（[alignChaptersBeforeOpen]）而目錄換過：建立時給
      // 的位置與開書前的跳章是舊目錄的座標，在這裡換。[at] 是讀好目錄之後
      // 才從資料庫讀到的，已經是現在目錄的。
      final refresh = _takeLocationRefresh();
      if (refresh != null) {
        if (at == null) {
          _initialLocation = refresh.map(_initialLocation).normalized();
        }
        location = jumped != null ? refresh.map(jumped) : _initialLocation;
      }
      if (jumped == null) {
        // 照檔案裡的位置換算過時，書籤記的舊章名對不上新目錄，不再照它對。
        if (chapterTitle != null &&
            chapterTitle.isNotEmpty &&
            !_refreshedByPosition) {
          location = location.copyWith(
            chapterIndex: alignChapterIndex(
              oldIndex: location.chapterIndex,
              oldTitle: chapterTitle,
              oldTotalCount: 0,
              newChapters: repository.chapters,
            ),
          );
        }
        location = _skipLockedChapter(location);
        _initialLocation = location;
      }
      await _positionViewport(location: location, token: token);
    } on ReaderContentUnavailableException catch (error) {
      await _finishContentUnavailable(token, error);
    } catch (error, stackTrace) {
      // 漏接的錯誤（例如規則等網站逾時）：還沒有排好的正文時只放下這次操作，
      // 開書會停在骨架、沒有說明也沒有重試；改成取不到正文，給重試與換源。
      // 取消照舊只放下這次操作；程式錯誤（Error）照舊拋出去讓它被回報，換源
      // 修不好。
      final cancelled = error is DioException && CancelToken.isCancel(error);
      if (error is Exception &&
          !cancelled &&
          !state.hasStableWorld &&
          isCurrentOperationToken(token)) {
        AppLog.e('開書失敗', error: error, stackTrace: stackTrace);
        await _finishContentUnavailable(
          token,
          ReaderContentUnavailableException(
            '開書失敗: ${userErrorReason(error)}',
            cause: error,
          ),
        );
        return;
      }
      _rethrowOperationFailure(token, error, stackTrace);
    }
  }

  /// 開書的位置停在付費章節（不抓，ADR 0057）時，改到最近的免費章節章首：
  /// 先往後找，沒有再往前找，同漫畫與有聲書。整本都是付費章節就不動，排版
  /// 時照常顯示取不到。存的進度、同步來的進度與書籤都可能停在這種章。
  ReaderLocation _skipLockedChapter(ReaderLocation location) {
    final count = repository.chapterCount;
    if (count <= 0) return location;
    final index = location.chapterIndex.clamp(0, count - 1).toInt();
    bool locked(int chapterIndex) =>
        repository.chapterAt(chapterIndex)?.isLocked ?? false;
    if (!locked(index)) return location;
    int? nearest(int delta) =>
        ReaderChapterNavigationResolver.resolveRelativeTarget(
          currentChapterIndex: index,
          chapterCount: count,
          delta: delta,
          skip: locked,
        );
    final target = nearest(1) ?? nearest(-1);
    if (target == null) return location;
    return ReaderLocation(
      chapterIndex: target,
      charOffset: 0,
      visualOffsetPx: stateMachine.effectiveLayoutSpec.anchorOffsetInViewport,
    );
  }

  Future<void> applyPresentation({required ReaderLayoutSpec spec}) async {
    final stagedSpec = stateMachine.effectiveLayoutSpec;
    if (stagedSpec.presentationSignature == spec.presentationSignature) return;

    final sameTextLayout =
        stagedSpec.layoutSignature == spec.layoutSignature &&
        !_illustrationsResize(stagedSpec, spec);
    if (sameTextLayout) {
      if (stateMachine.updateViewportSpec(spec)) {
        _viewportGeometryNotifier.notifyListeners();
      }
      return;
    }
    if (!_openStarted) {
      // 還沒開書、沒有排好的正文：開書直接照新的版面排。
      stateMachine.replaceLayoutBeforeOpen(spec);
      notifyListeners();
      return;
    }

    final location =
        pendingLocation ??
        viewportBridge.captureVisibleLocation() ??
        state.visibleLocation;
    final token = stateMachine.beginPresentation(
      spec: spec,
      location: location,
      layoutGeneration: state.layoutGeneration + 1,
    );
    notifyListeners();
    try {
      await _positionViewport(location: location, token: token);
    } on ReaderContentUnavailableException catch (error) {
      await _finishContentUnavailable(token, error);
    } catch (error, stackTrace) {
      _rethrowOperationFailure(token, error, stackTrace);
    }
  }

  /// 開著「顯示插圖」時正文區高也排進版面：比正文區高的插圖等比縮到正文區
  /// 高（`IllustrationBox`），正文區高變了（狀態列、頁首頁尾的設定）就照新的
  /// 高度重排，不只換畫面範圍。沒開時換行與高度都和正文區高無關。
  bool _illustrationsResize(ReaderLayoutSpec from, ReaderLayoutSpec to) =>
      from.contentHeight != to.contentHeight &&
      repository.currentShowIllustrations();

  /// 重新整理目前這一章並停在原位。[refetch] 先向書源重抓（見
  /// [ReaderChapterRepository.reloadContent]）；抓不到時保留原本的正文，
  /// 並把原因交給頁面顯示。
  Future<bool> reloadContentPreservingLocation({
    bool refetch = false,
    void Function(ReaderContentUnavailableException error, int chapterIndex)?
    onUnavailable,
  }) async {
    final location =
        pendingLocation ??
        viewportBridge.captureVisibleLocation() ??
        state.visibleLocation;
    final previousContent = repository.cachedContent(location.chapterIndex);
    final token = stateMachine.beginContentReload(location: location);
    notifyListeners();
    try {
      final remappedLocation = await _remapReloadLocation(
        location: location,
        previousContent: previousContent,
        token: token,
        refetch: refetch,
      );
      if (!isCurrentOperationToken(token)) return true;
      await _positionViewport(location: remappedLocation, token: token);
      return true;
    } on ReaderContentUnavailableException catch (error) {
      await _finishContentUnavailable(
        token,
        error,
        onUnavailable: onUnavailable,
      );
      return false;
    } catch (error, stackTrace) {
      _rethrowOperationFailure(token, error, stackTrace);
    }
  }

  /// 存著的第 [chapterIndex] 章正文在閱讀器外換掉了（單章借源，ADR 0080）：
  /// 閱讀器手上那一章的舊正文作廢，重讀存著的。接著開書或跳過去時發布新的
  /// 內容世代，正文層排好的那一章跟著換掉。讀不到丟
  /// [ReaderContentUnavailableException]，閱讀器手上的維持原樣。
  Future<void> rereadStoredContent(int chapterIndex) async {
    await repository.reloadContent(chapterIndex);
  }

  Future<ReaderLocation> _remapReloadLocation({
    required ReaderLocation location,
    required ReaderContent? previousContent,
    required ReaderOperationToken token,
    required bool refetch,
  }) async {
    late final ReaderContent after;
    try {
      after = await repository.reloadContent(
        location.chapterIndex,
        refetch: refetch,
      );
    } finally {
      _publishRepositoryContentGeneration();
    }
    if (!isCurrentOperationToken(token)) return location;
    final before = previousContent;
    if (before == null) return location;
    return ReaderContentLocationMapper.remap(
      location: location,
      before: before,
      after: after,
    );
  }

  bool isCurrentOperationToken(ReaderOperationToken token) {
    return !disposed && stateMachine.isCurrent(token);
  }

  ReaderOperationToken beginJumpOperation({ReaderLocation? location}) {
    if (!_openStarted && location != null) _jumpedBeforeOpen = location;
    final token = stateMachine.beginJump(location: location);
    notifyListeners();
    return token;
  }

  ReaderOperationToken beginRestoreOperation({ReaderLocation? location}) {
    final token = stateMachine.beginRestore(location: location);
    notifyListeners();
    return token;
  }

  bool completeOperation(
    ReaderOperationToken token, {
    ReaderLocation? visibleLocation,
  }) {
    if (!isCurrentOperationToken(token)) return false;
    final completed = stateMachine.completeOperation(
      token,
      visibleLocation: visibleLocation,
    );
    if (completed) notifyListeners();
    return completed;
  }

  /// 跳轉還沒完成，使用者就自己捲動正文：以使用者捲到的位置為準，
  /// 放棄這次跳轉。開書、排版與內容重載不受影響，它們不是使用者發起的移動。
  void cancelJumpForUserScroll() {
    final operation = stateMachine.currentOperation;
    if (operation == null || operation.kind != ReaderOperationKind.jump) {
      return;
    }
    if (stateMachine.abandonOperation(operation)) notifyListeners();
  }

  Future<void> _finishContentUnavailable(
    ReaderOperationToken token,
    ReaderContentUnavailableException error, {
    void Function(ReaderContentUnavailableException error, int chapterIndex)?
    onUnavailable,
  }) async {
    if (!isCurrentOperationToken(token)) return;
    // 取不到的那一章：頁面給登入或前往驗證的路時，回來重抓的是它。
    final notice = (
      message: error.message,
      chapterIndex: token.targetLocation
          .normalized(chapterCount: repository.chapterCount)
          .chapterIndex,
    );
    if (state.lifecycle == ReaderLifecycle.cold &&
        _targetsAnotherChapterThanOpen(token)) {
      // 開書還沒排好就跳到別章（之後可能又改了排版、沿用同一個目標），
      // 那一章取不到：取不到的是跳到的章，不是這本書。回到開書的位置重新開，
      // 新的開書接手這次操作，連同已經改好的排版；並告訴使用者原因。
      _pendingUserNotice = notice;
      _jumpedBeforeOpen = null;
      await openBook();
      return;
    }
    if (state.hasStableWorld) {
      if (!stateMachine.abandonOperation(token)) return;
      if (onUnavailable == null) {
        _pendingUserNotice = notice;
      } else {
        onUnavailable(error, notice.chapterIndex);
      }
    } else {
      if (!stateMachine.markUnavailable(token, error)) return;
      _unavailable = ReaderUnavailable(
        token.targetLocation.normalized(chapterCount: repository.chapterCount),
        error.cause,
      );
    }
    notifyListeners();
  }

  /// 開書取不到正文（[ReaderLifecycle.unavailable]）時要開的位置：失敗頁的
  /// 「單章借源」借的是這一章，借好在這裡重開（ADR 0080）。開書時位置會照
  /// 章名、付費章節改過，不一定是建立時給的。
  ReaderLocation? get unavailableLocation => _unavailable?.location;

  /// 最近一次開書取不到正文；每失敗一次是新的一個。
  ReaderUnavailable? get unavailable => _unavailable;
  ReaderUnavailable? _unavailable;

  /// 讀者在這本書讀到的位置：開書取不到正文時是要開的那一處
  /// （[unavailableLocation]），否則是畫面上的位置。開書取不到時畫面上的
  /// 位置還是建立閱讀器時給的，開書前才拿到的較新位置（例如剛同步來的）
  /// 只在要開的那一處；失敗頁的重試、換源照這裡，不退回舊的位置。
  ReaderLocation get readingLocation =>
      state.lifecycle == ReaderLifecycle.unavailable
      ? unavailableLocation ?? state.visibleLocation
      : state.visibleLocation;

  bool _targetsAnotherChapterThanOpen(ReaderOperationToken token) {
    final count = repository.chapterCount;
    return token.targetLocation.normalized(chapterCount: count).chapterIndex !=
        _initialLocation.normalized(chapterCount: count).chapterIndex;
  }

  Never _rethrowOperationFailure(
    ReaderOperationToken token,
    Object error,
    StackTrace stackTrace,
  ) {
    if (isCurrentOperationToken(token)) {
      stateMachine.abandonOperation(token);
      notifyListeners();
    }
    Error.throwWithStackTrace(error, stackTrace);
  }

  Never _failOperationInvariant(ReaderOperationToken token, String message) {
    if (isCurrentOperationToken(token)) {
      stateMachine.abandonOperation(token);
      notifyListeners();
    }
    throw StateError(message);
  }

  /// 捲動讀到的位置。不通知整個 Runtime 的監聽者：位置每一格都在變，
  /// 要跟著位置變的只有章（[visibleChapterIndex]）與章內進度（正文發布的
  /// 進度），各自是小訊號；Runtime 的通知只留給操作、排版與內容換代。
  void updateVisibleLocation(ReaderLocation location) {
    if (disposed) return;
    stateMachine.updateVisibleLocation(location);
  }

  void commitProgressLocation(ReaderLocation location) {
    if (disposed) return;
    // committedLocation is persistence bookkeeping, not rendered Reader state.
    // visibleLocation already owns viewport notifications, so a background
    // flush must not rebuild the Reader merely because persistence caught up.
    stateMachine.commitLocation(location);
  }

  void notifySessionChanged() {
    if (disposed) return;
    notifyListeners();
  }

  Future<void> ensureChapters() {
    return repository.ensureChapters();
  }

  Future<String> textFromVisibleLocation() async {
    final location = state.visibleLocation.normalized(
      chapterCount: repository.chapterCount,
    );
    final content = await loadContentForTts(location);
    final safeOffset = location.charOffset
        .clamp(0, content.displayText.length)
        .toInt();
    return content.displayText.substring(safeOffset).trim();
  }

  Future<ReaderContent> loadContentForTts(ReaderLocation location) {
    final normalized = location.normalized(
      chapterCount: repository.chapterCount,
    );
    return _loadContentAt(normalized.chapterIndex);
  }

  Future<ReaderContent> loadContentAt(int chapterIndex) {
    return _loadContentAt(chapterIndex);
  }

  Future<ReaderContent> _loadContentAt(int chapterIndex) async {
    ReaderContent? content;
    try {
      content = await repository.loadContent(chapterIndex);
      return content;
    } finally {
      // Repository generations fence its async/cache work. Runtime publishes
      // that semantic generation before a caller can consume newly loaded
      // coordinates, so the text view and TTS never need to infer invalidation.
      _publishRepositoryContentGeneration(materializedContent: content);
    }
  }

  void _publishRepositoryContentGeneration({
    ReaderContent? materializedContent,
  }) {
    if (disposed) return;
    final generation = repository.contentGeneration;
    if (generation == state.contentGeneration) return;

    final operation = stateMachine.currentOperation;
    final content = materializedContent;
    if (operation == null &&
        content != null &&
        content.chapterIndex == state.visibleLocation.chapterIndex) {
      stateMachine.updateVisibleLocation(
        ReaderContentLocationMapper.resolve(
          location: state.visibleLocation,
          target: content,
        ),
      );
    }

    if (stateMachine.publishContentGeneration(generation)) {
      notifyListeners();
    }
  }

  Future<void> _jumpToChapter(int chapterIndex, {Future<void>? settled}) {
    return _jumpToLocation(
      ReaderLocation(
        chapterIndex: chapterIndex,
        charOffset: 0,
        visualOffsetPx: state.layoutSpec.anchorOffsetInViewport,
      ),
      immediateSave: true,
      settled: settled,
    );
  }

  Future<bool> _jumpToLocation(
    ReaderLocation location, {
    required bool immediateSave,
    Future<void>? settled,
  }) async {
    final token = beginJumpOperation(location: location);
    AppLog.d(
      'Reader jump operation id=${token.id} '
      'target=${location.chapterIndex}',
    );
    if (AppMotion.readerOpening.prefetchOnTap) {
      prefetchChapter(location.chapterIndex);
    }
    if (!_openStarted) return _jumpWithOpen(location, immediateSave);
    try {
      if (settled != null) {
        await settled;
        if (!isCurrentOperationToken(token)) return false;
      }
      final positioned = await _positionViewport(
        location: location,
        token: token,
      );
      AppLog.d(
        'Reader jump operation id=${token.id} positioned=$positioned '
        'current=${stateMachine.isCurrent(token)} lifecycle=${state.lifecycle.name} '
        'visible=${state.visibleLocation.chapterIndex}',
      );
      if (!positioned) return false;
      if (immediateSave) {
        await viewportBridge.saveProgressLocation(state.visibleLocation);
      }
      return true;
    } on ReaderContentUnavailableException catch (error) {
      await _finishContentUnavailable(token, error);
      return false;
    } catch (error, stackTrace) {
      _rethrowOperationFailure(token, error, stackTrace);
    }
  }

  /// 開書前的跳章（[beginJumpOperation] 已記下目標）：不先排，等開書開在
  /// 那裡。傳回開書有沒有停在目標那一章。
  Future<bool> _jumpWithOpen(
    ReaderLocation location,
    bool immediateSave,
  ) async {
    // 對好目錄之前的跳章是舊目錄的座標，開書時換過（[_takeLocationRefresh]）。
    final beforeRefresh = !_locationsRefreshed;
    await _openFinished.future;
    if (disposed || !state.hasStableWorld) return false;
    final refresh = _refreshLocation;
    final target =
        (beforeRefresh && refresh != null ? refresh(location) : location)
            .normalized(chapterCount: repository.chapterCount);
    if (state.visibleLocation.chapterIndex != target.chapterIndex) return false;
    if (immediateSave) {
      await viewportBridge.saveProgressLocation(state.visibleLocation);
    }
    return true;
  }

  Future<bool> _positionViewport({
    required ReaderLocation location,
    required ReaderOperationToken token,
  }) async {
    await repository.ensureChapters();
    if (!isCurrentOperationToken(token)) return false;
    final chapterCount = repository.chapterCount;
    if (chapterCount <= 0) {
      _failOperationInvariant(
        token,
        'Reader chapter repository has no chapters after ensureChapters().',
      );
    }
    final chapterIndex = location.chapterIndex
        .clamp(0, chapterCount - 1)
        .toInt();

    while (isCurrentOperationToken(token)) {
      final content = await _loadContentAt(chapterIndex);
      if (!isCurrentOperationToken(token)) return false;

      final previousLayoutGeneration = state.layoutGeneration;
      final previousPresentationSignature =
          state.layoutSpec.presentationSignature;
      if (!stateMachine.commitLayoutForOperation(token)) return false;
      if (state.layoutGeneration != previousLayoutGeneration ||
          state.layoutSpec.presentationSignature !=
              previousPresentationSignature) {
        notifyListeners();
      }

      // `charOffset` is meaningful only in the display-text identity that
      // owned it when captured. Re-resolve the same operation intent whenever
      // the semantic document generation advances during viewport work.
      final resolved =
          ReaderContentLocationMapper.resolve(
            location: location.copyWith(chapterIndex: chapterIndex),
            target: content,
          ).normalized(
            chapterCount: chapterCount,
            chapterLength: content.displayText.length,
          );
      final targetContentGeneration = state.contentGeneration;

      final restore = viewportBridge.viewportRestore;
      if (restore == null) {
        _failOperationInvariant(
          token,
          'Reader viewport owner is not registered.',
        );
      }
      AppLog.d(
        'Reader viewport restore start op=${token.id} '
        'target=${resolved.chapterIndex} '
        'contentGeneration=$targetContentGeneration',
      );
      final restored = await restore(resolved);
      AppLog.d(
        'Reader viewport restore done op=${token.id} restored=$restored '
        'current=${stateMachine.isCurrent(token)} lifecycle=${state.lifecycle.name} '
        'visible=${state.visibleLocation.chapterIndex} '
        'contentGeneration=${state.contentGeneration}',
      );
      if (!isCurrentOperationToken(token)) return false;

      if (state.contentGeneration != targetContentGeneration) {
        // The operation still owns the same semantic intent, but its viewport
        // attempt belonged to an older document generation. Re-resolve it
        // against the newly published content without creating a new token.
        continue;
      }
      if (!restored) {
        _failOperationInvariant(
          token,
          'Reader viewport could not materialize the current operation target.',
        );
      }

      final completed = completeOperation(token, visibleLocation: resolved);
      AppLog.d(
        'Reader viewport complete op=${token.id} completed=$completed '
        'lifecycle=${state.lifecycle.name} '
        'visible=${state.visibleLocation.chapterIndex}',
      );
      return completed;
    }
    return false;
  }

  @override
  void dispose() {
    disposed = true;
    if (!_openFinished.isCompleted) _openFinished.complete();
    repository.dispose();
    progressController.dispose();
    _viewportGeometryNotifier.dispose();
    _chapterShares.dispose();
    stateMachine.dispose();
    super.dispose();
  }
}
