import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

/// 開源許可證：App 用到的套件，點了看那個套件的授權全文。從「關於夜讀」
/// 進來。授權來自 [LicenseRegistry]（建置時收集的 NOTICES），讀檔與解壓在
/// 背景 isolate。
class LicensesPage extends StatefulWidget {
  const LicensesPage({super.key, this.licenses});

  /// 測試用；正式頁面讀 [LicenseRegistry.licenses]。
  final Stream<LicenseEntry> Function()? licenses;

  @override
  State<LicensesPage> createState() => _LicensesPageState();
}

class _LicensesPageState extends State<LicensesPage> {
  /// 套件名稱照字母排，各自的授權照收集的順序。null 是還在讀。
  Map<String, List<LicenseEntry>>? _packages;

  /// 讀取失敗的錯誤；null 是沒有失敗。
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final packages = <String, List<LicenseEntry>>{};
      await for (final entry
          in widget.licenses?.call() ?? LicenseRegistry.licenses) {
        for (final package in entry.packages) {
          packages.putIfAbsent(package, () => []).add(entry);
        }
      }
      final names = packages.keys.toList()
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      if (!mounted) return;
      setState(
        () => _packages = {for (final name in names) name: packages[name]!},
      );
    } catch (error, stackTrace) {
      AppLog.e('讀取開源許可證失敗', error: error, stackTrace: stackTrace);
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const GlassNavHeader(title: '開源許可證'),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_error case final error?) {
      return AppStateView(
        icon: Icons.description_outlined,
        title: '開源許可證載入失敗',
        description: userErrorReason(error),
        actions: [
          AppStateAction(
            label: '重試',
            icon: Icons.refresh_rounded,
            onPressed: () {
              if (_error == null) return;
              setState(() => _error = null);
              _load();
            },
          ),
        ],
        tone: AppStateTone.error,
      );
    }
    final packages = _packages;
    if (packages != null && packages.isEmpty) {
      return const AppStateView(
        icon: Icons.description_outlined,
        title: '沒有開源許可證',
      );
    }
    // 還不知道有哪些套件：載入中留白，讀到了直接換場成內容
    // （[GroupedListView.ready]）。
    return GroupedListView(
      ready: packages != null,
      loadingLabel: '正在載入開源許可證',
      children: [
        if (packages != null)
          GroupedSection(
            // 上百個套件：只建畫面附近的列。
            sliced: true,
            children: [
              for (final MapEntry(key: name, value: entries)
                  in packages.entries)
                GroupedRow(
                  title: name,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          PackageLicensePage(package: name, entries: entries),
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

/// 一個套件的授權全文：每份授權一組。
///
/// 段落在打開頁面的那一幀就切好，骨架直接照真正的字畫，只排到畫面底
/// （[_LicenseText]）。放到背景切的話，還得先畫一份固定樣子的骨架再變形。
class PackageLicensePage extends StatefulWidget {
  const PackageLicensePage({
    super.key,
    required this.package,
    required this.entries,
  });

  final String package;
  final List<LicenseEntry> entries;

  @override
  State<PackageLicensePage> createState() => _PackageLicensePageState();
}

class _PackageLicensePageState extends State<PackageLicensePage> {
  /// 每份授權的全文，段落之間空一行。
  late final List<String> _texts = [
    for (final entry in widget.entries)
      [for (final paragraph in entry.paragraphs) paragraph.text].join('\n\n'),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassNavHeader(title: widget.package),
      body: GroupedListView(
        children: [
          for (final text in _texts)
            GroupedSection(children: [_LicenseText(text)]),
        ],
      ),
    );
  }
}

/// 一份授權的全文。
class _LicenseText extends StatelessWidget implements GroupedSkeletonItem {
  const _LicenseText(this.text);

  final String text;

  static final TextStyle _style = AppTextStyles.bodySm.copyWith(height: 1.5);

  GroupedContent _content(BuildContext context, String text) => GroupedContent(
    padding: const EdgeInsets.symmetric(
      horizontal: AppGrouped.rowPadding,
      vertical: AppSpacing.lg,
    ),
    child: UiText(
      text,
      style: _style.copyWith(color: Theme.of(context).colorScheme.onSurface),
    ),
  );

  /// 骨架只畫得到畫面底：全文可能有好幾個畫面長，從開頭取幾段來排，排到
  /// 超過一個畫面為止。換場前全文會先在骨架底下建好，高度以那時的為準。
  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final screen = MediaQuery.sizeOf(context).height;
    final em = MediaQuery.textScalerOf(context).scale(_style.fontSize!);
    // 照半個字寬估每一段佔幾行，取滿一個畫面；估少了再加倍。
    final perLine = math.max(1, width / (em / 2));
    var lines = screen / (em * _style.height!);
    while (true) {
      var end = -1;
      for (var used = 0.0; used < lines;) {
        final next = text.indexOf('\n', end + 1);
        if (next < 0) {
          end = text.length;
          break;
        }
        used += math.max(1, ((next - end - 1) / perLine).ceil());
        end = next;
      }
      final shape = GroupedItemShape.of(
        _content(context, text.substring(0, end)),
        context: context,
        width: width,
      );
      if (end == text.length || shape.height >= screen) return shape;
      lines *= 2;
    }
  }

  @override
  Widget build(BuildContext context) => _content(context, text);
}
