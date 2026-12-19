import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:intl/intl.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/app_update/update_preferences.dart';
import 'package:night_reader/core/app_update/app_update_service.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

/// 更新紀錄：列出 GitHub Releases 上各版的發布說明。
///
/// 有開「接收測試版更新」時包含測試版，沒開只列正式版。
class ReleaseNotesPage extends StatefulWidget {
  const ReleaseNotesPage({super.key, this.service, this.preferences});

  final AppUpdateService? service;
  final UpdatePreferences? preferences;

  @override
  State<ReleaseNotesPage> createState() => _ReleaseNotesPageState();
}

enum _ReleaseNotesStatus { loading, loaded, error }

class _ReleaseNotesPageState extends State<ReleaseNotesPage> {
  static final _dateFormat = DateFormat('yyyy-MM-dd');

  late final _service = widget.service ?? AppUpdateService();
  late final _preferences = widget.preferences ?? UpdatePreferences();
  _ReleaseNotesStatus _status = _ReleaseNotesStatus.loading;
  List<ReleaseNote> _notes = const [];

  /// 載入失敗後按了重試、還在等：錯誤畫面留著，按鈕寫「重新載入中…」。
  /// 這時不是推入頁面，沒有進場骨架可以接（[GroupedListView.ready]）。
  bool _retrying = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _retry() {
    setState(() => _retrying = true);
    _load();
  }

  Future<void> _load() async {
    try {
      final notes = await _service.fetchReleaseNotes(
        includeBeta: await _preferences.betaChannel(),
      );
      if (!mounted) return;
      setState(() {
        _notes = notes;
        _status = _ReleaseNotesStatus.loaded;
        _retrying = false;
      });
    } catch (error, stackTrace) {
      AppLog.e('讀取更新紀錄失敗', error: error, stackTrace: stackTrace);
      if (mounted) {
        setState(() {
          _status = _ReleaseNotesStatus.error;
          _retrying = false;
        });
      }
    }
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
    if (!loading && _notes.isEmpty) {
      return const AppStateView(icon: Icons.history_rounded, title: '目前沒有更新紀錄');
    }
    // 還不知道有幾版、各寫了多少：載入中留白，讀到了直接換場成內容
    // （[GroupedListView.ready]）。
    return GroupedListView(
      ready: !loading,
      loadingLabel: '正在載入更新紀錄',
      children: [for (final note in _notes) _buildRelease(context, note)],
    );
  }

  Widget _buildRelease(BuildContext context, ReleaseNote note) {
    final chrome = AppChrome.of(context);
    final notes = releaseNotesForDisplay(note.body);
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
            notes.isEmpty ? '這個版本沒有附更新說明。' : notes,
            style: AppTextStyles.bodySm.copyWith(
              height: 1.5,
              color: notes.isEmpty
                  ? chrome.sectionText
                  : Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
      ],
    );
  }
}
