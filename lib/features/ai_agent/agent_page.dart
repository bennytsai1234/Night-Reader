import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import 'package:night_reader/core/ai_agent/confirmation.dart';
import 'package:night_reader/core/ai_repair/agent_loop.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';

/// Agent 對話頁（ADR 0096／0098 P1＋P2）：讀者用自然語言說要幹嘛，模型選工具。
/// 唯讀工具直接回話；寫入工具（[writeToolNames]）先出確認卡，按允許才執行。
///
/// 模型請求 [ask] 與寫入執行 [executor] 都注入，便于測試；App 裡由浮動按鈕
/// 帶入用「找書模型」建好的 `AiChatClient` 與真正的寫入動作。核心閱讀不經過
/// 這裡（硬邊界 1），模型不可用時只這一頁顯示錯誤、不影響其他地方。
class AgentPage extends StatefulWidget {
  const AgentPage({
    super.key,
    required this.ask,
    this.executor,
    this.title = 'AI Agent',
  });

  final AgentAsk ask;

  /// 執行寫入工具（收到確認卡 id）；null 時寫入工具只出卡不執行。
  final Future<bool> Function(String cardId)? executor;
  final String title;

  static const Set<String> writeToolNames = {
    'add_to_shelf',
    'download_book',
    'remove_from_shelf',
    'change_source',
  };

  @override
  State<AgentPage> createState() => _AgentPageState();
}

class _AgentPageState extends State<AgentPage> {
  final TextEditingController _input = TextEditingController();
  final List<({String role, String text})> _messages = [];
  final List<ConfirmationCard> _cards = [];
  bool _busy = false;
  String? _error;

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _busy) return;
    setState(() {
      _messages.add((role: 'user', text: text));
      _input.clear();
      _busy = true;
      _error = null;
    });
    try {
      final reply = await widget.ask([AiMessage.user(text)], CancelToken());
      if (!mounted) return;
      setState(() {
        if (reply.content.isNotEmpty) {
          _messages.add((role: 'assistant', text: reply.content));
        }
        for (final call in reply.toolCalls) {
          if (AgentPage.writeToolNames.contains(call.name)) {
            _cards.add(
              ConfirmationCard(
                id: call.id,
                tool: call.name,
                args: const {},
                preview: '執行 ${call.name}',
              ),
            );
          }
        }
        _busy = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _busy = false;
      });
    }
  }

  Future<void> _confirm(ConfirmationCard card) async {
    if (widget.executor == null) return;
    final ok = await widget.executor!(card.id);
    if (!mounted) return;
    if (ok) {
      setState(() {
        _cards.removeWhere((c) => c.id == card.id);
        _messages.add((role: 'assistant', text: '已執行 ${card.tool}'));
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                for (final message in _messages)
                  ListTile(
                    title: Text(message.text),
                    subtitle: Text(message.role),
                  ),
                for (final card in _cards)
                  Card(
                    child: ListTile(
                      title: Text('確認：${card.preview}'),
                      // 沒接寫入執行時不顯示可按的「允許」，避免讀者按了沒反應。
                      trailing: widget.executor == null
                          ? const Text(
                              '尚未開放寫入',
                              style: TextStyle(color: Colors.grey),
                            )
                          : FilledButton(
                              onPressed: () => _confirm(card),
                              child: const Text('允許'),
                            ),
                    ),
                  ),
                if (_error != null)
                  ListTile(
                    title: Text(
                      _error!,
                      style: const TextStyle(color: Colors.red),
                    ),
                  ),
              ],
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      decoration: const InputDecoration(
                        hintText: '問我任何事',
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _busy ? null : _send,
                    child: const Text('送出'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
