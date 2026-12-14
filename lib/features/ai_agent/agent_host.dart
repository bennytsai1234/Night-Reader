import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import 'package:night_reader/core/ai_agent/agent_tools.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/shared/navigation/root_navigator.dart';

import 'agent_fab.dart';
import 'agent_page.dart';

/// 追蹤目前是不是閱讀器頁（ADR 0096 D6）：`BookOpenRoute` 的 route name 是
/// `reader`，在這裡設 [isReader]。掛進 `MaterialApp.navigatorObservers`。
/// 根部沒有自己的 ModalRoute，用 NavigatorObserver 比 RouteAware 可靠。
class AgentFabObserver extends NavigatorObserver {
  AgentFabObserver();

  final ValueNotifier<bool> isReader = ValueNotifier<bool>(false);
  final Set<Route<dynamic>> _routes = <Route<dynamic>>{};

  void _sync() {
    final nowReader = _routes.any((route) => route.settings.name == 'reader');
    if (isReader.value != nowReader) isReader.value = nowReader;
  }

  @override
  void didPush(Route route, Route? previousRoute) {
    _routes.add(route);
    _sync();
  }

  @override
  void didPop(Route route, Route? previousRoute) {
    _routes.remove(route);
    _sync();
  }

  @override
  void didRemove(Route route, Route? previousRoute) {
    _routes.remove(route);
    _sync();
  }

  @override
  void didReplace({Route? newRoute, Route? oldRoute}) {
    if (oldRoute != null) _routes.remove(oldRoute);
    if (newRoute != null) _routes.add(newRoute);
    _sync();
  }
}

/// 全 App 一顆 AI Agent 浮動按鈕（ADR 0096／0098）：右下 56 玻璃圓鈕，
/// 閱讀器頁（[AgentFabObserver] 追蹤）與鍵盤打開時隱藏。
///
/// 用 [OverlayEntry] 插在 root overlay，不改動 child 的 widget 樹——直接包
/// Stack 會讓換頁動畫的「播完」偵測失效（frame_budget 量不到段落），
/// 所以這裡用 overlay。
class AgentFabHost extends StatefulWidget {
  const AgentFabHost({super.key, required this.observer, required this.child});

  final AgentFabObserver observer;
  final Widget child;

  @override
  State<AgentFabHost> createState() => _AgentFabHostState();
}

class _AgentFabHostState extends State<AgentFabHost> {
  OverlayEntry? _entry;

  Future<AiReply> _ask(List<AiMessage> messages, CancelToken cancel) async {
    final service = await AiRepairSettings().findService();
    if (service == null) {
      throw const AiServiceException('還沒設定 AI 服務（找書模型）');
    }
    final client = AiChatClient(service);
    return client.complete(
      messages,
      tools: readOnlyTools(buildAgentRegistry()),
      cancelToken: cancel,
    );
  }

  void _open() {
    rootNavigatorKey.currentState?.push(
      MaterialPageRoute<void>(builder: (_) => AgentPage(ask: _ask)),
    );
  }

  Widget _fab(BuildContext context) {
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (keyboardOpen) return const SizedBox.shrink();
    return Positioned(
      right: 20,
      bottom: 20,
      // 隔離重畫：換頁動畫的幀預算只算主畫面，別把這顆鈕算進去。
      child: RepaintBoundary(child: AgentFab(onOpen: _open)),
    );
  }

  void _insert() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _entry != null) return;
      final overlay = Overlay.maybeOf(context, rootOverlay: true);
      if (overlay == null) return;
      final entry = OverlayEntry(
        builder: (context) => ValueListenableBuilder<bool>(
          valueListenable: widget.observer.isReader,
          builder: (context, isReader, _) =>
              isReader ? const SizedBox.shrink() : _fab(context),
        ),
      );
      _entry = entry;
      overlay.insert(entry);
    });
  }

  @override
  void initState() {
    super.initState();
    _insert();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _insert();
  }

  @override
  void dispose() {
    _entry?.remove();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
