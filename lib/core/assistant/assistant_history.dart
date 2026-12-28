import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:path_provider/path_provider.dart';

import 'assistant_action.dart';

typedef AssistantTurn = ({String request, String answer, String receipt});

/// 檔案只在本機，不進偏好、同步與夜讀備份。重開後保留對話，不重播寫入。
final class AssistantHistory {
  AssistantHistory(this._file);
  final File _file;
  final turns = <AssistantTurn>[];
  String? serviceStamp;

  static Future<AssistantHistory> open() async {
    final dir = await getApplicationSupportDirectory();
    return AssistantHistory(File('${dir.path}/assistant.json'));
  }

  List<AiMessage> get messages => [
    for (final turn in turns) ...[
      AiMessage.user(turn.request),
      AiMessage.assistant(turn.receipt),
    ],
  ];

  Future<void> load() async {
    if (!await _file.exists()) return;
    final raw = await _file.readAsString();
    final saved = await Isolate.run(() => _decode(raw));
    serviceStamp = saved.stamp;
    turns
      ..clear()
      ..addAll(saved.turns);
  }

  static ({String? stamp, List<AssistantTurn> turns}) _decode(String raw) {
    if (jsonDecode(raw) case {
      'stamp': final String stamp,
      'turns': final List list,
    }) {
      return (
        stamp: stamp,
        turns: [
          for (final item in list)
            if (item case [
              final String request,
              final String answer,
              final String receipt,
            ])
              (request: request, answer: answer, receipt: receipt),
        ],
      );
    }
    throw const FormatException('讀不出對話');
  }

  Future<void> begin(String request, String stamp) async {
    serviceStamp = stamp;
    turns.add((request: request, answer: '上次操作中斷，請核對結果', receipt: '操作中斷'));
    await _save();
  }

  Future<AssistantResult> finish(AssistantResult result) async {
    final index = turns.length - 1;
    final request = turns.last.request;
    turns[index] = (
      request: request,
      answer: result.message,
      receipt: result.receipt,
    );
    await _save();
    final undo = result.undo;
    if (undo == null) return result;
    return AssistantResult(
      result.message,
      receipt: result.receipt,
      undo: () async {
        await undo();
        if (turns.length <= index || turns[index].request != request) return;
        turns[index] = (
          request: request,
          answer: '${result.message}（已復原）',
          receipt: '已復原',
        );
        await _save();
      },
    );
  }

  Future<void> _save() async {
    final data = {
      'stamp': serviceStamp,
      'turns': [
        for (final t in turns) [t.request, t.answer, t.receipt],
      ],
    };
    final text = await Isolate.run(() => jsonEncode(data));
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(_file.path);
  }

  Future<void> clear() async {
    for (final file in [_file, File('${_file.path}.tmp')]) {
      if (await file.exists()) await file.delete();
    }
    turns.clear();
    serviceStamp = null;
  }
}
