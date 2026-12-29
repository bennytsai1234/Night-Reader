import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:path_provider/path_provider.dart';
import 'package:synchronized/synchronized.dart';

import 'assistant_action.dart';

typedef AssistantTurn = ({String request, String answer, String receipt});

/// 檔案只在本機，不進偏好、同步與夜讀備份。重開後保留對話，不重播寫入。
final class AssistantHistory extends ChangeNotifier {
  AssistantHistory(this._file);

  /// 前文只用來理解「再大一點」這類指代，不必每次重送整段對話。
  static const sentTurns = 20;

  final File _file;
  // 復原提示和下一輪會同時在場，避免兩次存檔或清除交錯。
  final _writes = Lock();
  int _generation = 0;
  bool _loaded = false;

  // 上一頁的請求、提示列和重開的頁面可能短暫並存。共用同一份紀錄與寫入
  // 佇列，清除也能一次使舊請求失效。離開後不特意保留整段對話。
  static WeakReference<AssistantHistory>? _live;
  final turns = <AssistantTurn>[];
  String? serviceStamp;

  // 離開頁面後仍在寫入的要求。重開的頁面照樣顯示處理中，不誤說已經中斷。
  final _running = <int>{};
  bool isRunning(int index) => _running.contains(index);

  static Future<AssistantHistory> open() async {
    final dir = await getApplicationSupportDirectory();
    final file = File('${dir.path}/assistant.json');
    final current = _live?.target;
    if (current != null && current._file.path == file.path) return current;
    final created = AssistantHistory(file);
    _live = WeakReference(created);
    return created;
  }

  List<AiMessage> get messages => [
    for (final turn in turns.skip(max(0, turns.length - sentTurns))) ...[
      AiMessage.user(turn.request),
      AiMessage.assistant(turn.receipt),
    ],
  ];

  Future<void> load() => _writes.synchronized(() async {
    if (_loaded || !await _file.exists()) return;
    final raw = await _file.readAsString();
    final saved = await _read(raw);
    serviceStamp = saved.stamp;
    turns
      ..clear()
      ..addAll(saved.turns);
    _loaded = true;
  });

  static Future<({String? stamp, List<AssistantTurn> turns})> _read(
    String raw,
  ) => Isolate.run(() => _decode(raw));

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

  Future<({int generation, int index})> begin(String request, String stamp) =>
      _writes.synchronized(() async {
        final previous = serviceStamp;
        serviceStamp = stamp;
        turns.add((request: request, answer: '上次操作中斷，請核對結果', receipt: '操作中斷'));
        // 先標成處理中再存檔：存檔途中畫面重畫，才不會先閃一下「上次操作中斷」。
        final index = turns.length - 1;
        _running.add(index);
        try {
          await _save();
          _loaded = true;
        } catch (_) {
          // 還沒送到服務。不能在下一次對話裡帶入這個草稿，或當作已換過服務。
          turns.removeLast();
          serviceStamp = previous;
          _running.remove(index);
          notifyListeners();
          rethrow;
        }
        return (generation: _generation, index: index);
      });

  Future<AssistantResult> finish(
    ({int generation, int index}) turn,
    AssistantResult result,
  ) => _writes.synchronized(() async {
    final (:generation, :index) = turn;
    if (generation != _generation) return result;
    _running.remove(index);
    final request = turns[index].request;
    turns[index] = (
      request: request,
      answer: result.message,
      receipt: result.receipt,
    );
    notifyListeners();
    await _save();
    final undo = result.undo;
    if (undo == null) return result;
    return AssistantResult(
      result.message,
      receipt: result.receipt,
      undo: () async {
        await undo();
        await _writes.synchronized(() async {
          if (generation != _generation) return;
          turns[index] = (
            request: request,
            answer: '${result.message}（已復原）',
            receipt: '已復原',
          );
          notifyListeners();
          await _save();
        });
      },
    );
  });

  // 只把文字交給背景處理。排隊中的寫入會持有尚未完成的工作，不能一起傳。
  static Future<String> _encode(String? stamp, List<AssistantTurn> entries) =>
      Isolate.run(
        () => jsonEncode({
          'stamp': stamp,
          'turns': [
            for (final t in entries) [t.request, t.answer, t.receipt],
          ],
        }),
      );

  Future<void> _save() async {
    final text = await _encode(serviceStamp, turns);
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(_file.path);
  }

  Future<void> clear() => _writes.synchronized(() async {
    for (final file in [_file, File('${_file.path}.tmp')]) {
      if (await file.exists()) await file.delete();
    }
    _generation++;
    _loaded = true;
    _running.clear();
    turns.clear();
    serviceStamp = null;
    notifyListeners();
  });
}
