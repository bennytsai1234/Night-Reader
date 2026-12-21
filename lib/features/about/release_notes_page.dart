import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:intl/intl.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/app_update/update_preferences.dart';
import 'package:night_reader/core/app_update/app_update_service.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

/// 更新紀錄：列出 GitHub Releases 上各版的發布說明。
///
/// 有開「接收測試版更新」時包含測試版，沒開只列正式版。一打開先讀最新的一批，
/// 捲到底再接著讀更早的，一路讀到第一版。
class ReleaseNotesPage extends StatefulWidget {
  const ReleaseNotesPage({super.key, this.service, this.preferences});

  final AppUpdateService? service;
  final UpdatePreferences? preferences;

  @override
  State<ReleaseNotesPage> createState() => _ReleaseNotesPageState();
}

enum _ReleaseNotesStatus { loading, loaded, error }

/// 清單底部：還有更早的版本時在讀或等著讀、讀失敗了、還是讀完了。
enum _OlderStatus { idle, loading, failed, done }

/// 清單的一版，連同整理好要顯示的說明（只整理一次，接著讀更早的版本時不重算）。
typedef _Release = ({ReleaseNote note, String text});

class _ReleaseNotesPageState extends State<ReleaseNotesPage> {
  static final _dateFormat = DateFormat('yyyy-MM-dd');

  /// 捲到底接著讀的那一批至少湊到幾個版本才放上：只看正式版時一頁（一百個
  /// 發布）裡常常只有幾個正式版，一頁一頁讀的話捲一下就又到底。一打開只讀
  /// 第一頁、讀到就放上，開頁不多等（放不滿畫面時見 [_OlderReleasesRow]）。
  static const int _batchSize = 10;

  late final _service = widget.service ?? AppUpdateService();
  late final _preferences = widget.preferences ?? UpdatePreferences();
  _ReleaseNotesStatus _status = _ReleaseNotesStatus.loading;
  List<_Release> _releases = const [];

  /// 載入失敗後按了重試、還在等：錯誤畫面留著，按鈕寫「重新載入中…」。
  /// 這時不是推入頁面，沒有進場骨架可以接（[GroupedListView.ready]）。
  bool _retrying = false;

  _OlderStatus _older = _OlderStatus.idle;

  /// 下一次要讀的頁；第一次讀時定下的測試版設定，之後各批都照它。
  int _nextPage = 1;
  bool? _includeBeta;

  /// 讀過的版本：兩頁之間有新版發布時，整份清單往後移一筆，下一頁的第一筆是
  /// 上一頁的最後一筆。
  final Set<String> _seen = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _retry() {
    setState(() => _retrying = true);
    _load();
  }

  /// 讀下一批：一頁一頁讀到湊滿 [_batchSize] 個沒列過的版本（一打開時有一個就
  /// 夠）、讀到最後一頁，或這一批讀了 [AppUpdateService.maxPages] 頁為止，一次
  /// 放上去。中途失敗時已經讀到的照樣放上，重試從失敗的那一頁接著讀。
  Future<void> _load() async {
    // 一打開的第一頁裡一版都沒有時（連著一百個測試版）才往下讀，不然會說沒有紀錄。
    final enough = _releases.isEmpty ? 1 : _batchSize;
    final added = <_Release>[];
    Object? failure;
    var done = false;
    try {
      final includeBeta = _includeBeta ??= await _preferences.betaChannel();
      for (var pages = 0; pages < AppUpdateService.maxPages; pages++) {
        final batch = await _service.fetchReleaseNotes(
          includeBeta: includeBeta,
          page: _nextPage,
        );
        // 離開頁面了：結果丟掉，也不再讀下一頁。
        if (!mounted) return;
        _nextPage++;
        for (final note in batch.notes) {
          if (_seen.add(note.versionName)) {
            added.add((note: note, text: releaseNotesForDisplay(note.body)));
          }
        }
        if (batch.isLastPage) {
          done = true;
          break;
        }
        if (added.length >= enough) break;
      }
    } catch (error, stackTrace) {
      AppLog.e('讀取更新紀錄失敗', error: error, stackTrace: stackTrace);
      failure = error;
    }
    if (!mounted) return;
    setState(() {
      _retrying = false;
      if (failure != null && _releases.isEmpty && added.isEmpty) {
        _status = _ReleaseNotesStatus.error;
        return;
      }
      _releases = [..._releases, ...added];
      _status = _ReleaseNotesStatus.loaded;
      _older = failure != null
          ? _OlderStatus.failed
          : done
          ? _OlderStatus.done
          : _OlderStatus.idle;
    });
  }

  void _loadOlder() {
    if (_status != _ReleaseNotesStatus.loaded || _older != _OlderStatus.idle) {
      return;
    }
    setState(() => _older = _OlderStatus.loading);
    _load();
  }

  /// 這一趟已經捲到離底部不到一個畫面、叫過讀取了：讀好的版本排上去之前，
  /// 清單的捲動範圍還是舊的，手指再動一下也不再多讀一批。離開底部那一段或
  /// 再拖一次才算下一趟。
  bool _nearEnd = false;

  /// 捲到離底部不到一個畫面時接著讀（清單捲不動時見 [_OlderReleasesRow]）。
  /// 讀失敗後不管怎麼捲都不再讀，只有點一下底部那一列才重試。
  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _nearEnd = false;
    }
    if (notification is! ScrollUpdateNotification) return false;
    final metrics = notification.metrics;
    if (metrics.extentAfter >= metrics.viewportDimension) {
      _nearEnd = false;
    } else if (!_nearEnd) {
      _nearEnd = true;
      _loadOlder();
    }
    return false;
  }

  void _retryOlder() {
    if (_older != _OlderStatus.failed) return;
    setState(() => _older = _OlderStatus.idle);
    _loadOlder();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const GlassNavHeader(title: '更新紀錄'),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_status == _ReleaseNotesStatus.error) {
      return AppStateView(
        icon: Icons.cloud_off_outlined,
        title: '更新紀錄載入失敗',
        description: '請確認網路連線後再試一次。',
        tone: AppStateTone.error,
        primaryAction: AppStateAction(
          label: _retrying ? '重新載入中…' : '重試',
          icon: Icons.refresh,
          onPressed: _retrying ? null : _retry,
        ),
      );
    }
    final loading = _status == _ReleaseNotesStatus.loading;
    if (!loading && _releases.isEmpty) {
      return const AppStateView(icon: Icons.history_rounded, title: '目前沒有更新紀錄');
    }
    // 還不知道有幾版、各寫了多少：載入中留白，讀到了直接換場成內容
    // （[GroupedListView.ready]）。
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: GroupedListView(
        ready: !loading,
        loadingLabel: '正在載入更新紀錄',
        children: [
          for (final release in _releases) _buildRelease(context, release),
          if (!loading && _older != _OlderStatus.done)
            _OlderReleasesRow(
              failed: _older == _OlderStatus.failed,
              onRetry: _retryOlder,
              onShortList: _loadOlder,
            ),
        ],
      ),
    );
  }

  Widget _buildRelease(BuildContext context, _Release release) {
    final chrome = AppChrome.of(context);
    final (:note, :text) = release;
    final publishedAt = note.publishedAt;
    return GroupedSection(
      children: [
        GroupedRow(
          title: note.isCurrent
              ? 'v${note.versionName}（目前版本）'
              : 'v${note.versionName}',
          heading: true,
          value: publishedAt == null ? null : _dateFormat.format(publishedAt),
          translateValue: false,
        ),
        GroupedContent(
          child: UiText(
            text.isEmpty ? '這個版本沒有附更新說明。' : text,
            style: AppTextStyles.bodySm.copyWith(
              height: 1.5,
              color: text.isEmpty
                  ? chrome.sectionText
                  : Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
      ],
    );
  }
}

/// 清單最底下一行小字：還有更早的版本時是小轉圈加「正在載入更早的版本」
/// （docs/design/components.md「狀態視圖」），讀失敗了寫
/// 「載入失敗，點一下重試」；兩種一樣高，換過去時捲動範圍不變。全部讀完就拿掉。
class _OlderReleasesRow extends StatefulWidget implements GroupedSkeletonItem {
  const _OlderReleasesRow({
    required this.failed,
    required this.onRetry,
    required this.onShortList,
  });

  /// 上方和組與組之間一樣空一段，再一列的高度。
  static const double _height = AppGrouped.sectionGap + AppGrouped.rowMinHeight;

  final bool failed;
  final VoidCallback onRetry;

  /// 排好版後清單捲不動（讀到的版本放不滿畫面）：捲到底這件事不會發生，
  /// 直接接著讀。
  final VoidCallback onShortList;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => const GroupedItemShape(_height);

  @override
  State<_OlderReleasesRow> createState() => _OlderReleasesRowState();
}

class _OlderReleasesRowState extends State<_OlderReleasesRow> {
  @override
  void initState() {
    super.initState();
    _checkAfterLayout();
  }

  @override
  void didUpdateWidget(_OlderReleasesRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    _checkAfterLayout();
  }

  /// 清單放得下全部內容時捲動範圍不變，捲動的通知不會來；這一列一定在畫面上，
  /// 由它在排好版的下一格看清單捲不捲得動。
  void _checkAfterLayout() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.failed) return;
      final position = Scrollable.maybeOf(context)?.position;
      if (position != null &&
          position.hasContentDimensions &&
          position.maxScrollExtent <= 0) {
        widget.onShortList();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final failed = widget.failed;
    final label = UiText(
      failed ? '載入失敗，點一下重試' : '正在載入更早的版本',
      style: AppTextStyles.bodyXs.copyWith(
        color: failed
            ? Theme.of(context).colorScheme.error
            : AppChrome.of(context).sectionText,
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: AppGrouped.sectionGap),
      child: SizedBox(
        height: AppGrouped.rowMinHeight,
        child: failed
            ? InkWell(
                onTap: widget.onRetry,
                child: Center(child: label),
              )
            : Semantics(
                liveRegion: true,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    ExcludeSemantics(
                      child: LoadingSpinner(
                        size: 14,
                        strokeWidth: 2,
                        color: AppChrome.of(context).sectionText,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    label,
                  ],
                ),
              ),
      ),
    );
  }
}
