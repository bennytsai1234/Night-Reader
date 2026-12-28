import 'dart:async';

import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';

typedef AssistantArgs = Map<String, String>;
typedef AssistantUndo = Future<void> Function();
typedef AssistantConfirm = Future<bool> Function(AssistantImpact impact);

/// 確認的文字與對象都由本機查出，不採用模型自述的影響範圍。
final class AssistantImpact {
  const AssistantImpact({
    required this.action,
    required this.message,
    this.irreversible = false,
    this.items = const [],
  });
  final String action;
  final String message;
  final bool irreversible;

  /// 逐項的對象，排在說明和「無法復原」下面。整個書架上千本時，影響也不會
  /// 被書名擠到畫面外。
  final List<String> items;
}

enum AssistantTask {
  find('找書'),
  repair('修書源'),
  create('建立書源'),
  removeAds('去廣告');

  const AssistantTask(this.label);
  final String label;
}

typedef AssistantHandoff = ({
  AssistantTask task,
  String description,
  String? source,
  String? url,
  String? sample,
});

/// 訊息可以含本機的書名；對話接續時只給模型看安全的收據。
final class AssistantResult {
  const AssistantResult(
    this.message, {
    this.undo,
    this.book,
    this.readerAction,
    this.handoff,
    this.receipt = '已處理',
  }) : retry = false;
  const AssistantResult.stopped(this.message, {this.retry = false})
    : undo = null,
      book = null,
      readerAction = null,
      handoff = null,
      receipt = '未執行';

  final String message;
  final String receipt;
  final AssistantUndo? undo;
  final Book? book;
  final ReaderStartAction? readerAction;
  final AssistantHandoff? handoff;

  /// 讀者自己停下、服務或模型出錯：要求沒有處理到，原文還給輸入框。
  final bool retry;
}

/// 只有完成驗收的單一交件能執行，重送或一輪交出多次不會重複寫入。
final class AssistantPlan {
  AssistantPlan(this.apply, {this.impact, this.cancelRead, this.stop});
  final void Function()? cancelRead;

  /// 逐本處理的批次：做到一半按停止，做完手上這本就停，做過的照樣算數。
  final void Function()? stop;
  AssistantPlan.answer(AssistantResult result) : this(() async => result);

  final AssistantImpact? impact;
  final Future<AssistantResult> Function() apply;
}

final class AssistantAction {
  const AssistantAction(
    this.name,
    this.description,
    this.fields,
    this.prepare, {
    this.optional = const {},
    this.inspect = false,
    this.preferenceKey,
  });

  final String name;
  final String description;
  final Map<String, String> fields;
  final Set<String> optional;
  final FutureOr<AssistantPlan> Function(AssistantArgs args) prepare;
  // 唯一可在決定操作前讀取的是有限選項和數值，禁止傳回自由文字。
  final bool inspect;
  final String? preferenceKey;

  AiTool get tool => (
    name: name,
    description: description,
    parameters: {
      'type': 'object',
      'properties': {
        for (final field in fields.entries)
          field.key: {'type': 'string', 'description': field.value},
      },
      'required': fields.keys.where((key) => !optional.contains(key)).toList(),
      'additionalProperties': false,
    },
  );

  AssistantArgs validate(Map<String, dynamic> json) {
    final args = <String, String>{};
    for (final entry in json.entries) {
      final value = entry.value;
      if (!fields.containsKey(entry.key) ||
          value is! String ||
          value.trim().isEmpty) {
        throw FormatException('只收這些非空字串欄位：${fields.keys.join('、')}');
      }
      args[entry.key] = value.trim();
    }
    for (final key in fields.keys) {
      if (!optional.contains(key) && !args.containsKey(key)) {
        throw FormatException('缺少 $key（${fields[key]}）');
      }
    }
    return args;
  }
}

List<AssistantAction> assistantHandoffs(Set<AssistantTask> available) => [
  for (final task in available)
    AssistantAction(
      'handoff_${task.name}',
      '交給 AI ${task.label}，帶入讀者的描述',
      {
        'description': '這次的要求，保留讀者給的條件',
        if (task == AssistantTask.repair) 'source': '指定的書源全名',
        if (task == AssistantTask.create) ...{
          'url': '讀者提供的網站網址',
          'sample': '讀者提供的樣本書名（選填）',
        },
      },
      (args) => AssistantPlan.answer(
        AssistantResult(
          switch (task) {
            AssistantTask.find => '已填入「AI 找書」，按「開始找書」才會開始',
            AssistantTask.create => '已填入「AI 建立書源」，按「開始建立」才會開始',
            AssistantTask.removeAds => '已填入「AI 找廣告」，按「開始找」才會開始',
            AssistantTask.repair => '已交給 AI ${task.label}',
          },
          receipt: '已交接${task.label}',
          handoff: (
            task: task,
            description: args['description']!,
            source: args['source'],
            url: args['url'],
            sample: args['sample'],
          ),
        ),
      ),
      optional: const {'sample'},
    ),
];
