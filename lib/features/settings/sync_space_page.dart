import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:night_reader/core/sync/sync_store.dart';
import 'package:night_reader/features/settings/full_sync_dialog.dart';
import 'package:night_reader/features/settings/webdav_settings_page.dart';
import 'package:night_reader/features/settings/sync_status_text.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

/// 選這台手機的同步空間（ADR 0039）：Google 雲端硬碟或 WebDAV，每台自己選。
/// Google 雲端硬碟只在 Android：iOS 版是使用者自己重新簽章安裝的，Google
/// 登入認不得改過的套件名。
class SyncSpacePage extends StatefulWidget {
  const SyncSpacePage({super.key, this.settings, this.sync});

  final SyncSettings? settings;
  final SyncService? sync;

  @override
  State<SyncSpacePage> createState() => _SyncSpacePageState();
}

class _SyncSpacePageState extends State<SyncSpacePage> {
  late final SyncSettings _settings = widget.settings ?? SyncSettings();
  late final SyncService _sync = widget.sync ?? SyncService.instance;
  SyncSpace _space = SyncSpace.none;
  String? _googleAccount;
  String? _webDavUrl;
  bool _connecting = false;
  bool _loaded = false;

  static bool get _googleAvailable =>
      defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    _sync.status.addListener(_onSyncStatus);
    unawaited(_load());
  }

  @override
  void dispose() {
    _sync.status.removeListener(_onSyncStatus);
    super.dispose();
  }

  void _onSyncStatus() {
    if (!mounted) return;
    // WebDAV 頁連線中先返回、之後才連上：這裡跟著換成新的空間。
    if (_sync.status.value.space != _space) unawaited(_load());
    setState(() {});
  }

  Future<void> _load() async {
    try {
      final space = await _settings.space();
      final google = await _settings.googleAccount();
      final webDav = await _settings.webDavAccount();
      if (!mounted) return;
      _space = space;
      _googleAccount = google;
      _webDavUrl = webDav?.url;
    } catch (error, stackTrace) {
      AppLog.e('讀取同步空間失敗', error: error, stackTrace: stackTrace);
    } finally {
      if (mounted) setState(() => _loaded = true);
    }
  }

  void _say(String message) {
    AppNotice.of(context).show(message);
  }

  /// 剛選好同步空間：開進度框全面同步一次（ADR 0046）。連線要等，等的時候
  /// 使用者可能已經離開這一頁（返回的動畫還在播也算），那就不跳框，等下次按
  /// 「立即全面同步」。上面還開著 WebDAV 那一頁或確認框時，這一頁還在。
  Future<void> _syncAfterPicked() async {
    if (!mounted || !(ModalRoute.of(context)?.isActive ?? false)) return;
    await runFullSync(context, _sync);
  }

  Future<void> _useGoogleDrive() async {
    setState(() => _connecting = true);
    try {
      final picked = await _sync.useGoogleDrive();
      await _load();
      if (!picked || !mounted) return;
      // 登入好了就收起「登入中…」，接著開進度框全面同步。
      setState(() => _connecting = false);
      await _syncAfterPicked();
    } catch (error, stackTrace) {
      final message =
          error is SyncStoreException && error.message == '沒有登入 Google 帳號'
          ? error.message
          : failureMessage('連線同步空間', error, stackTrace);
      if (mounted) _say(message);
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _openWebDav() async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => WebDavSettingsPage(
          settings: _settings,
          sync: _sync,
          onConnected: _syncAfterPicked,
        ),
      ),
    );
    await _load();
  }

  Future<void> _disable() async {
    final confirmed = await showAppConfirm(
      context: context,
      title: '停用同步？',
      message: '這台的書、進度、書源與設定都留著。',
      confirmLabel: '停用',
    );
    if (!confirmed || !mounted) return;
    var message = '已停用同步';
    try {
      await _sync.disable();
    } catch (error, stackTrace) {
      message = failureMessage('停用同步', error, stackTrace);
    }
    await _load();
    if (mounted) _say(message);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const GlassNavHeader(title: '同步空間'),
      body: GroupedListView(
        // 原有設定讀回前留白，讀回後直接換場成內容。
        ready: _loaded,
        children: [
          GroupedSection(
            children: [
              if (_googleAvailable)
                GroupedCheckRow(
                  title: _connecting ? '登入中…' : 'Google 雲端硬碟',
                  subtitle: _space == SyncSpace.googleDrive
                      ? _googleAccount
                      : null,
                  selected: _space == SyncSpace.googleDrive,
                  enabled: !_connecting,
                  // 已經選了也能再點：授權失效時在這裡重新登入（或換帳號）。
                  onTap: _connecting
                      ? null
                      : () => unawaited(_useGoogleDrive()),
                ),
              GroupedCheckRow(
                title: 'WebDAV',
                subtitle: _space == SyncSpace.webdav ? _webDavUrl : null,
                selected: _space == SyncSpace.webdav,
                enabled: !_connecting,
                onTap: _connecting ? null : () => unawaited(_openWebDav()),
              ),
              GroupedHelpRow(
                title: '怎麼讓兩台同步',
                sections: [
                  (
                    heading: null,
                    items: _googleAvailable
                        ? [
                            '每台手機選同一個空間',
                            'Google 雲端硬碟：登入同一個 Google 帳號',
                            'WebDAV：填同一個網址與帳號',
                          ]
                        : ['每台手機選同一個 WebDAV：填同一個網址與帳號'],
                  ),
                ],
              ),
            ],
          ),
          if (_space != SyncSpace.none)
            GroupedSection(
              children: [
                GroupedRow(
                  title: '同步狀態',
                  subtitle: syncStatusSubtitle(_sync.status.value),
                  showChevron: false,
                ),
                GroupedRow(
                  title: '停用同步',
                  destructive: true,
                  showChevron: false,
                  enabled: !_connecting,
                  onTap: _connecting ? null : () => unawaited(_disable()),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
