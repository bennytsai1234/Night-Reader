import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:night_reader/features/settings/appearance_settings_page.dart';
import 'package:night_reader/features/settings/backup_sync_page.dart';
import 'package:night_reader/features/settings/reading_settings_page.dart';
import 'package:night_reader/features/settings/restore_confirm_dialog.dart';
import 'package:night_reader/features/settings/settings_page.dart';
import 'package:night_reader/features/settings/sync_space_page.dart';
import 'package:night_reader/features/settings/sync_status_text.dart';
import 'package:night_reader/features/settings/tts_settings_page.dart';
import 'package:night_reader/features/settings/webdav_settings_page.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/large_text.dart';

/// 同步空間設好以後的樣子；開 App 後才設，不會真的開始同步。
OpenScreen _synced(OpenScreen open) => (tester) async {
  final prefs = getIt<SharedPreferences>();
  await tester.runAsync(() async {
    await prefs.setString('sync.space', 'webdav');
    await prefs.setString(
      'sync.webdav.url',
      'https://dav.example.com/dav/night-reader/',
    );
    await prefs.setString('sync.webdav.user', 'reader@mail.example');
    await prefs.setString('sync.webdav.password', 'secret');
  });
  await open(tester);
};

OpenScreen _progress(String title, SyncProgressView content) => popup(
  (context) => showClosableAppAlert<void>(
    context: context,
    builder: (_, _) => AppAlert<bool>(
      title: title,
      content: content,
      actions: const [AppAlertAction(label: '取消', value: true)],
    ),
  ),
);

void main() {
  setUpAll(loadLargeTextFonts);

  testWidgets('設定的每一頁在最大字級下看得完、按得到', (tester) async {
    OpenScreen reading([List<String> then = const []]) =>
        page(() => const ReadingSettingsPage(), then: then);
    OpenScreen look([List<String> then = const []]) =>
        page(() => const AppearanceSettingsPage(), then: then);
    OpenScreen voice([List<String> then = const []]) =>
        page(() => const TtsSettingsPage(), then: then);

    await checkLargeText(tester, {
      'mine': tapping(['我的']),
      'mine_pushed': page(() => const SettingsPage()),
      'reading': reading(),
      'reading_number': reading(['18']),
      'reading_number_error': (tester) async {
        await reading(['18'])(tester);
        await tester.enterText(find.byType(TextField).last, '999');
        await tapOn(tester, '確定');
      },
      'reading_font': reading(['字型']),
      'reading_tap_action': reading(['選單']),
      'reading_tts': reading(['畫面跟著朗讀捲動']),
      'appearance': look(),
      'appearance_accent': look(['強調色']),
      'appearance_language': look(['介面語言']),
      'appearance_transition': look(['換頁動畫']),
      'appearance_tab_bar': look(['分頁列']),
      'appearance_font': look(['App 字型']),
      'tts': voice(),
      'tts_engine': voice(['語音引擎']),
      'backup': page(() => const BackupSyncPage()),
      'backup_help': page(() => const BackupSyncPage(), then: ['什麼時候同步']),
      'backup_restore': popup(confirmRestore),
      'backup_synced': _synced(page(() => const BackupSyncPage())),
      'sync_space': _synced(page(() => const SyncSpacePage())),
      'sync_space_help': _synced(
        page(() => const SyncSpacePage(), then: ['怎麼讓兩台同步']),
      ),
      'sync_space_disable': _synced(
        page(() => const SyncSpacePage(), then: ['停用同步']),
      ),
      'webdav': _synced(
        page(
          () => WebDavSettingsPage(
            settings: SyncSettings(),
            sync: SyncService.instance,
          ),
        ),
      ),
      'webdav_help': _synced(
        page(
          () => WebDavSettingsPage(
            settings: SyncSettings(),
            sync: SyncService.instance,
          ),
          then: ['密碼要填什麼'],
        ),
      ),
      'sync_progress': _progress(
        '全面同步中',
        const SyncProgressView(value: 0.4, label: '過去的找書（4/10）'),
      ),
      'sync_books_confirm': popup(
        (context) => showAppConfirm(
          context: context,
          title: '同步本地書？',
          message:
              '上傳 3 本，共 128.6 MB\n下載 12 本，共 1024.5 MB\n'
              '從這台書架移出 2 本（另一台移出了）\n\n沒連 Wi-Fi 時用行動數據傳。',
          confirmLabel: '開始同步',
        ),
      ),
      'sync_books_progress': _progress(
        '同步本地書中',
        const SyncProgressView(
          value: 0.2,
          label: '第 3／15 本：下載《三體之後：一部很長很長很長的書名測試》（24.6 MB）',
        ),
      ),
    });
  });
}
