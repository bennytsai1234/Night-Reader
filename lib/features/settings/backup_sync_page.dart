import 'dart:async';
import 'dart:io';

import 'package:night_reader/core/exception/user_error.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/platform/app_file_selection_service.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/backup/backup_service.dart';
import 'package:night_reader/core/backup/restore_service.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:night_reader/features/settings/full_sync_dialog.dart';
import 'package:night_reader/features/settings/launch_screen_theme_sync.dart';
import 'package:night_reader/features/settings/local_book_sync_dialog.dart';
import 'package:night_reader/features/settings/restore_confirm_dialog.dart';
import 'package:night_reader/features/settings/sync_space_page.dart';
import 'package:night_reader/features/settings/sync_status_text.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:share_plus/share_plus.dart';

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
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: UiText('處理中，完成後才能離開')));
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
        // 同步空間與上次同步時間讀好才算骨架，避免新增副標撐高整列。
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
                  (heading: '備份', items: ['備份檔含登入資料']),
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
                enabled: !_isProcessing,
                trailing: _running == _ArchiveAction.backup
                    ? const _RowSpinner()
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
                    ? const _RowSpinner()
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
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: UiText('建立備份失敗')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: UiText(failureMessage('備份', e))));
      }
    } finally {
      if (mounted) setState(() => _running = null);
    }
  }

  Future<void> _handleManualRestore() async {
    final path = await AppFileSelectionService.instance.pickBackupArchivePath();
    if (!mounted) return;

    if (path == null) return;

    final choice = await confirmRestore(context);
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
      final failed = result.failedFiles.join('、');
      final message = result.invalidArchive
          ? '還原失敗，這不是可用的夜讀備份檔'
          : result.failedFiles.isEmpty && result.restoredAny
          ? '還原完成，重新啟動 App 後生效'
          : result.failedFiles.isEmpty
          ? '備份檔裡沒有可還原的資料'
          : result.restoredAny
          ? '部分資料已還原，$failed 匯入失敗；重新啟動 App 後生效'
          : '還原失敗，$failed 無法匯入';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(message)));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: UiText(failureMessage('還原', e))));
      }
    } finally {
      if (mounted) setState(() => _running = null);
    }
  }
}

/// 列尾的小轉圈（同「檢查更新」那一列）。
class _RowSpinner extends StatelessWidget {
  const _RowSpinner();

  @override
  Widget build(BuildContext context) => const SizedBox.square(
    dimension: 18,
    child: CircularProgressIndicator(strokeWidth: 2),
  );
}
