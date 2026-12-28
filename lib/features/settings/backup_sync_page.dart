import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/platform/app_file_selection_service.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/backup/backup_service.dart';
import 'package:night_reader/core/backup/restore_service.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';
import 'package:night_reader/features/settings/full_sync_dialog.dart';
import 'package:night_reader/features/settings/launch_screen_theme_sync.dart';
import 'package:night_reader/features/settings/local_book_sync_dialog.dart';
import 'package:night_reader/features/settings/restore_confirm_dialog.dart';
import 'package:night_reader/features/settings/sync_space_page.dart';
import 'package:night_reader/features/settings/sync_status_text.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';
import 'package:share_plus/share_plus.dart';

String _backupSection(String file) => switch (file) {
  'bookshelf.json' || 'books.json' => '書架',
  'bookSource.json' || 'bookSources.json' => '書源',
  'replaceRule.json' || 'replaceRules.json' => '替換規則',
  'bookGroup.json' || 'bookGroups.json' => '書架分組',
  'bookmark.json' || 'bookmarks.json' => '書籤',
  'highlight.json' => '標註',
  'aiFind.json' => 'AI 找書紀錄',
  'downloadTask.json' || 'downloadTasks.json' => '下載任務',
  'readerChapterContent.json' || 'readerChapterContents.json' => '離線正文',
  'readRecord.json' || 'readRecords.json' || 'readDay.json' => '閱讀統計',
  'cache.json' || 'cookie.json' || 'cookieJar.json' => '登入資料',
  'config.json' => '設定',
  _ => '備份資料',
};

class BackupSyncPage extends StatefulWidget {
  const BackupSyncPage({super.key});

  @override
  State<BackupSyncPage> createState() => _BackupSyncPageState();
}

enum _ArchiveAction { backup, restore }

class _BackupSyncPageState extends State<BackupSyncPage> {
  /// 正在建立備份或還原；那一列的列尾轉圈，兩列都暫時不能按。
  _ArchiveAction? _running;
  bool get _isProcessing => _running != null;

  /// 正在選備份檔、確認要不要還原：這時再按不會多開一個選檔器。
  bool _choosing = false;
  bool _loaded = false;

  final SyncService _sync = SyncService.instance;

  @override
  void initState() {
    super.initState();
    _sync.status.addListener(_onSyncStatus);
    unawaited(_loadSyncStatus());
  }

  Future<void> _loadSyncStatus() async {
    try {
      await _sync.load();
    } catch (error, stackTrace) {
      AppLog.e('讀取同步狀態失敗', error: error, stackTrace: stackTrace);
    } finally {
      if (mounted) setState(() => _loaded = true);
    }
  }

  @override
  void dispose() {
    _sync.status.removeListener(_onSyncStatus);
    super.dispose();
  }

  void _onSyncStatus() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    // 備份或還原進行中不離開頁面，結果提示與分享面板才會出現在這裡。
    return PopScope<Object?>(
      canPop: !_isProcessing,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        AppNotice.of(context).show('處理中，完成後才能離開');
      },
      child: _buildScaffold(),
    );
  }

  Widget _buildScaffold() {
    final status = _sync.status.value;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const GlassNavHeader(title: '備份與同步'),
      body: GroupedListView(
        // 同步空間與上次同步時間讀好前留白，讀好了直接換場成內容。
        ready: _loaded,
        children: [
          GroupedSection(
            children: [
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.cloud_sync_outlined,
                  tint: AppTint.azurite,
                ),
                title: '同步空間',
                value: switch (status.space) {
                  SyncSpace.none => '未設定',
                  SyncSpace.webdav => 'WebDAV',
                  SyncSpace.googleDrive => 'Google 雲端硬碟',
                },
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const SyncSpacePage(),
                  ),
                ),
              ),
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.sync_rounded,
                  tint: AppTint.azurite,
                ),
                title: '立即全面同步',
                subtitle: syncStatusSubtitle(status),
                // 正在同步閱讀進度時也能按：等那一輪做完接著全面同步。
                enabled: status.enabled,
                showChevron: false,
                onTap: status.enabled
                    ? () => unawaited(runFullSync(context, _sync))
                    : null,
              ),
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.file_open_outlined,
                  tint: AppTint.azurite,
                ),
                title: '同步本地書',
                enabled: status.enabled,
                showChevron: false,
                onTap: status.enabled
                    ? () => unawaited(runLocalBookSync(context, _sync))
                    : null,
              ),
              const GroupedHelpRow(
                leading: GroupedIconTile(
                  Icons.schedule_rounded,
                  tint: AppTint.azurite,
                ),
                title: '什麼時候同步',
                sections: [
                  (
                    heading: '同步',
                    items: [
                      '閱讀進度自動同步',
                      '剛選好或換了同步空間時，先全面同步一次',
                      '其他資料按「立即全面同步」才同步',
                      '本地書的原檔按「同步本地書」才同步',
                    ],
                  ),
                  (
                    heading: '備份',
                    items: [
                      '含書架、離線正文和登入資料，請妥善保管',
                      '本地書原檔請另外保存或同步',
                      '不含漫畫圖片、插圖、音訊和字型檔',
                    ],
                  ),
                ],
              ),
            ],
          ),
          GroupedSection(
            children: [
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.backup_outlined,
                  tint: AppTint.tea,
                ),
                title: '建立備份',
                subtitle: '含登入資料，本地書原檔請另存',
                enabled: !_isProcessing,
                trailing: _running == _ArchiveAction.backup
                    ? const LoadingSpinner(size: 18, strokeWidth: 2)
                    : null,
                onTap: _isProcessing ? null : _handleManualBackup,
              ),
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.restore_rounded,
                  tint: AppTint.tea,
                ),
                title: '從備份檔還原',
                enabled: !_isProcessing,
                trailing: _running == _ArchiveAction.restore
                    ? const LoadingSpinner(size: 18, strokeWidth: 2)
                    : null,
                onTap: _isProcessing ? null : _handleManualRestore,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _handleManualBackup() async {
    setState(() => _running = _ArchiveAction.backup);
    try {
      final file = await BackupService().createBackupZip();
      if (!mounted) return;
      if (file != null && await file.exists()) {
        await SharePlus.instance.share(
          ShareParams(files: [XFile(file.path)], text: '夜讀備份檔'),
        );
      } else if (mounted) {
        AppNotice.of(context).show(failureMessage('建立備份', '沒有產生備份檔'));
      }
    } catch (e) {
      if (mounted) {
        AppNotice.of(context).show(failureMessage('備份', e));
      }
    } finally {
      if (mounted) setState(() => _running = null);
    }
  }

  Future<void> _handleManualRestore() async {
    if (_choosing) return;
    _choosing = true;
    final String? path;
    final ({bool restoreSettings})? choice;
    try {
      path = await AppFileSelectionService.instance.pickBackupArchivePath();
      if (path == null || !mounted) return;
      choice = await confirmRestore(context);
    } catch (e) {
      if (mounted) AppNotice.of(context).show(failureMessage('還原', e));
      return;
    } finally {
      _choosing = false;
    }
    if (choice == null || !mounted) return;

    final file = File(path);
    // 還原途中退出這一頁，寫入的設定仍要套用到下次啟動。
    final navigator = Navigator.of(context, rootNavigator: true);
    setState(() => _running = _ArchiveAction.restore);
    try {
      final result = await RestoreService().restoreFromZip(
        file,
        restoreSettings: choice.restoreSettings,
      );
      if (choice.restoreSettings && result.restoredAny && navigator.mounted) {
        await LaunchScreenThemeSync.prepareNextLaunch(navigator.context);
      }
      if (!mounted) return;
      final failed = result.failedFiles.map(_backupSection).toSet().join('、');
      final message = result.invalidArchive
          ? failureMessage('還原', '這不是可用的夜讀備份檔')
          : result.interrupted
          ? failureMessage('還原', '讀寫檔案失敗，部分資料已還原，重新啟動 App 後生效')
          : result.failedFiles.isEmpty && result.restoredAny
          ? '還原完成，重新啟動 App 後生效'
          : result.failedFiles.isEmpty
          ? '備份檔裡沒有可還原的資料'
          : result.restoredAny
          ? failureMessage('匯入$failed', '其餘重啟後生效')
          : failureMessage('還原', '$failed 無法匯入');
      AppNotice.of(context).show(message);
    } catch (e) {
      if (mounted) {
        AppNotice.of(context).show(failureMessage('還原', e));
      }
    } finally {
      // 播著的有聲書被還原換掉了就照還原的進度重開，之後的進度才存得進去；
      // 文字與漫畫閱讀器從設定回去時自己重開。部分失敗也可能已換掉。
      unawaited(AudiobookPlayer.followRestoreIfOpen());
      if (mounted) setState(() => _running = null);
    }
  }
}
