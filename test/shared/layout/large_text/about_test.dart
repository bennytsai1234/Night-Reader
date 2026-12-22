import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/app_lock/app_lock.dart';
import 'package:night_reader/core/app_update/app_update_installer.dart';
import 'package:night_reader/core/app_update/app_update_service.dart';
import 'package:night_reader/features/about/about_page.dart';
import 'package:night_reader/features/about/app_log_page.dart';
import 'package:night_reader/features/about/crash_log_page.dart';
import 'package:night_reader/features/about/licenses_page.dart';
import 'package:night_reader/features/about/log_page.dart';
import 'package:night_reader/features/about/privacy_pages.dart';
import 'package:night_reader/features/about/release_notes_page.dart';
import 'package:night_reader/features/about/update_dialog.dart';
import 'package:night_reader/features/home/startup_failure_panel.dart';
import 'package:night_reader/shared/widgets/app_lock_scope.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';
import 'package:night_reader/shared/widgets/zoomable_image_viewer.dart';

import '../../../support/large_text.dart';

class _Notes extends AppUpdateService {
  _Notes(this.load) : super(dio: Dio(), currentVersionLoader: () async => '1');

  final Future<ReleaseNotesBatch> Function() load;

  @override
  Future<ReleaseNotesBatch> fetchReleaseNotes({
    bool includeBeta = false,
    int page = 1,
  }) => load();
}

class _Installer extends AppUpdateInstaller {
  _Installer(this.result) : super(dio: Dio());

  /// null 時停在下載中。
  final Object? result;

  @override
  Future<File> download(
    UpdateInfo info, {
    void Function(int received, int total)? onProgress,
    CancelToken? cancelToken,
  }) {
    onProgress?.call(info.assetSize ~/ 3, info.assetSize);
    return switch (result) {
      null => Completer<File>().future,
      final File file => Future.value(file),
      final error => Future.error(error),
    };
  }

  @override
  Future<void> install(File apk) async {}
}

const _update = UpdateInfo(
  versionName: '12.34.56-beta.7',
  tagName: 'v12.34.56-beta.7',
  updateLog: '- 修正換源後回到開頭的問題\n- 書架可以照分組排序，也能一次選好幾本加入分組',
  downloadUrl: 'https://example.com/night-reader.apk',
  assetSize: 48 << 20,
  releasePageUrl: 'https://example.com/release',
);

OpenScreen _updateDialog(Object? result, {bool start = true}) =>
    (tester) async {
      await popup(
        (context) => showAppDialog<void>(
          context: context,
          builder: (_) =>
              UpdateDialog(info: _update, installer: _Installer(result)),
        ),
      )(tester);
      if (start) await tapOn(tester, '立即更新');
    };

LogPage _log(Future<List<String>> Function() read) => LogPage(
  title: '崩潰日誌',
  emptyTitle: '目前沒有崩潰日誌',
  fileName: 'log',
  readLogs: read,
  clearLogs: () async {},
);

final _startup = Scaffold(
  body: SafeArea(
    child: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: StartupFailurePanel(
          title: '核心初始化失敗',
          message: '核心服務沒有完成初始化，請重試或查看錯誤詳情。',
          details: 'DatabaseException: unable to open database file\n' * 12,
          onRetry: () {},
        ),
      ),
    ),
  ),
);

/// 一個點的圖。
final _dot = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA'
  '60e6kgAAAABJRU5ErkJggg==',
);

OpenScreen _notice(String message, {String? action}) => popup(
  (context) => AppNotice.of(context).show(
    message,
    action: action == null ? null : (label: action, onPressed: () {}),
  ),
);

void main() {
  setUpAll(loadLargeTextFonts);

  testWidgets('關於夜讀與啟動失敗的畫面在最大字級下看得完、按得到', (tester) async {
    const entry = LicenseEntryWithLineBreaks([
      'a_package_with_a_rather_long_name',
      'zeta',
    ], 'Permission is hereby granted, free of charge.\n\nSecond paragraph');
    // 辨識沒過，停在「解鎖」。
    final locked = AppLock()
      ..lockState.value = const AppLockState(
        AppLockPhase.locked,
        promptFailed: true,
      );
    addTearDown(locked.dispose);
    await checkLargeText(
      tester,
      reopen: {'notice', 'notice_action'},
      {
        'about': page(() => const AboutPage()),
        'about_disclaimer': page(() => const AboutPage(), then: ['免責聲明']),
        'about_leave_menu': page(() => const AboutPage(), then: ['離開時']),
        'about_update_menu': page(() => const AboutPage(), then: ['自動更新']),
        'about_clear_web': page(() => const AboutPage(), then: ['清除網頁資料']),
        'about_clear_cache': page(() => const AboutPage(), then: ['清除快取']),
        'licenses': page(
          () => LicensesPage(licenses: () => Stream.value(entry)),
        ),
        'licenses_loading': page(
          () => LicensesPage(
            licenses: () => StreamController<LicenseEntry>().stream,
          ),
        ),
        'licenses_failed': page(
          () => LicensesPage(licenses: () => Stream.error(Exception('讀取失敗'))),
        ),
        'licenses_empty': page(
          () => LicensesPage(licenses: () => const Stream.empty()),
        ),
        'license': page(
          () => const PackageLicensePage(
            package: 'a_package_with_a_rather_long_name',
            entries: [entry, entry],
          ),
        ),
        'privacy': page(() => const PrivacyNoticePage()),
        'permissions': page(() => const PermissionsPage()),
        'release_notes': page(
          () => ReleaseNotesPage(
            service: _Notes(
              () async => ReleaseNotesBatch(
                notes: [
                  for (var i = 3; i > 0; i--)
                    ReleaseNote(
                      versionName: '0.$i.0-beta.$i',
                      publishedAt: DateTime(2026, 10, i),
                      body: _update.updateLog,
                      isCurrent: i == 2,
                    ),
                ],
                isLastPage: true,
              ),
            ),
          ),
        ),
        'release_notes_loading': page(
          () => ReleaseNotesPage(
            service: _Notes(() => Completer<Never>().future),
          ),
        ),
        'release_notes_failed': page(
          () => ReleaseNotesPage(
            service: _Notes(() async => throw Exception('斷線')),
          ),
        ),
        'release_notes_empty': page(
          () => ReleaseNotesPage(
            service: _Notes(
              () async => const ReleaseNotesBatch(notes: [], isLastPage: true),
            ),
          ),
        ),
        'log': page(() => _log(() async => ['2026-10-01 21:00 錯誤 #1\n' * 40])),
        'log_menu': page(
          () => _log(() async => ['錯誤 #1\n' * 40]),
          then: ['更多'],
        ),
        'log_clear': page(
          () => _log(() async => ['錯誤 #1\n' * 40]),
          then: ['更多', '清除日誌'],
        ),
        'log_loading': page(() => _log(() => Completer<Never>().future)),
        'log_failed': page(() => _log(() async => throw Exception('讀不到'))),
        'log_empty': page(() => _log(() async => [])),
        'crash_log': page(() => const CrashLogPage()),
        'app_log': page(() => const AppLogPage()),
        'update': _updateDialog(null, start: false),
        'update_downloading': _updateDialog(null),
        'update_ready': _updateDialog(File('night-reader.apk')),
        'update_failed': _updateDialog(Exception('斷線')),
        'app_lock': page(
          () => AppLockScope(lock: locked, child: const SizedBox.expand()),
        ),
        'image_viewer': page(
          () => ZoomableImageViewer(
            image: MemoryImage(_dot),
            showBackButton: true,
          ),
        ),
        'notice': _notice('背景下載失敗：連不上網站，檢查網路後重試或換源'),
        'notice_action': _notice('已把《三體之後：一部很長很長的書名》移出書架', action: '復原'),
        'startup_failure': page(() => _startup),
        'startup_failure_details': page(() => _startup, then: ['錯誤詳情']),
        'startup_failure_copied': page(() => _startup, then: ['複製錯誤詳情']),
      },
    );
  });
}
