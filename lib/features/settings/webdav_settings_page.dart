import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/filled_text_builder.dart';

/// 用 WebDAV 當同步空間（ADR 0039）：填網址、帳號、密碼，連得上才存起來。
class WebDavSettingsPage extends StatefulWidget {
  const WebDavSettingsPage({
    super.key,
    this.settings,
    this.sync,
    this.onConnected,
  });

  final SyncSettings? settings;
  final SyncService? sync;

  /// 連上、存好之後做的事：打開這一頁的「同步空間」接著全面同步。這一頁
  /// 在連線中先關掉了也照樣呼叫；途中改選了別的空間或停用了就不呼叫。
  final Future<void> Function()? onConnected;

  @override
  State<WebDavSettingsPage> createState() => _WebDavSettingsPageState();
}

class _WebDavSettingsPageState extends State<WebDavSettingsPage> {
  final TextEditingController _url = TextEditingController();
  final TextEditingController _user = TextEditingController();
  final TextEditingController _password = TextEditingController();
  late final SyncSettings _settings = widget.settings ?? SyncSettings();
  late final SyncService _sync = widget.sync ?? SyncService.instance;
  bool _connecting = false;
  bool _revealed = false;
  bool _usingWebDav = false;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSaved());
  }

  Future<void> _loadSaved() async {
    try {
      final account = await _settings.webDavAccount();
      final space = await _settings.space();
      if (!mounted) return;
      if (account != null) {
        _url.text = account.url;
        _user.text = account.user;
        _password.text = account.password;
      }
      _usingWebDav = space == SyncSpace.webdav;
    } catch (error, stackTrace) {
      AppLog.e('讀取 WebDAV 設定失敗', error: error, stackTrace: stackTrace);
    } finally {
      if (mounted) setState(() => _loaded = true);
    }
  }

  @override
  void dispose() {
    _url.dispose();
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  void _say(String message) {
    AppNotice.of(context).show(message);
  }

  Future<void> _connect() async {
    // 按鈕連線中會停用，密碼欄按鍵盤的完成也走這裡：一次只連一個，晚回來的
    // 舊連線才不會把剛選好的同步空間改回去。
    if (_connecting) return;
    if (!_url.isFilled) return;
    final url = _url.text.trim();
    FocusScope.of(context).unfocus();
    final onConnected = widget.onConnected;
    setState(() => _connecting = true);
    try {
      final picked = await _sync.useWebDav((
        url: url,
        user: _user.text.trim(),
        password: _password.text,
      ));
      if (!picked) return;
      if (mounted) {
        setState(() => _usingWebDav = true);
        // 先回到「同步空間」，那裡看得到選了哪個，也由它開進度框。
        // 立刻返回（maybePop 要等一下才返回，那時關掉的會是剛開的進度框）。
        // 使用者已經按了返回、動畫還在播：再返回一次會把「同步空間」也關掉。
        if (ModalRoute.of(context)?.isCurrent ?? false) {
          Navigator.of(context).pop();
        }
      }
      await onConnected?.call();
    } catch (error, stackTrace) {
      if (mounted) _say(failureMessage('連線 WebDAV ', error, stackTrace));
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const GlassNavHeader(title: 'WebDAV'),
      body: GroupedListView(
        // 原有設定讀回前留白，讀回後直接換場成內容。
        ready: _loaded,
        children: [
          GroupedSection(
            children: [
              GroupedTextFieldRow(
                label: '網址',
                controller: _url,
                hintText: 'https://dav.example.com/dav/',
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
              ),
              GroupedTextFieldRow(
                label: '帳號',
                controller: _user,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
              ),
              GroupedTextFieldRow(
                label: '密碼',
                controller: _password,
                obscureText: !_revealed,
                keyboardType: TextInputType.visiblePassword,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => unawaited(_connect()),
                suffix: PasswordRevealButton(
                  revealed: _revealed,
                  onPressed: () => setState(() => _revealed = !_revealed),
                ),
              ),
              const GroupedHelpRow(
                title: '密碼要填什麼',
                sections: [
                  (
                    heading: '堅果雲',
                    items: ['填應用密碼，不是登入密碼', '應用密碼在堅果雲網頁版的「第三方應用管理」產生'],
                  ),
                ],
              ),
            ],
          ),
          GroupedSection(
            children: [
              // 帳號、密碼有的空間不用填，只看網址。
              ValueListenableBuilder(
                valueListenable: _url,
                builder: (context, _, _) => GroupedRow(
                  title: _connecting
                      ? '連線中…'
                      : _usingWebDav
                      ? '重新連線並全面同步'
                      : '連線並開始全面同步',
                  accent: true,
                  showChevron: false,
                  enabled: _url.isFilled && !_connecting,
                  onTap: () => unawaited(_connect()),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
