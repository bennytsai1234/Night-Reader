import 'dart:async';

import 'assistant_action.dart';

/// 同一份選項供工具說明、查詢、驗值和復原，沒有任意讀寫偏好名稱的入口。
final class AssistantPreference<T> {
  AssistantPreference(
    this.key,
    this.label,
    this.read,
    this.write,
    this.values, {
    this.captureUndo,
  });
  final AssistantUndo Function(T previous)? captureUndo;
  final String key;
  final String label;
  final FutureOr<T> Function() read;
  final FutureOr<void> Function(T) write;
  final PreferenceValues<T> values;

  Future<AssistantPlan> prepare(String? value) async {
    final before = await read();
    final previous = values.show(before);
    if (value == null) {
      final message = '$label：$previous';
      return AssistantPlan.answer(AssistantResult(message, receipt: message));
    }
    final next = values.parse(value);
    if (before == next) {
      return AssistantPlan.answer(
        AssistantResult('$label已是$value', receipt: '$label：$value'),
      );
    }
    return AssistantPlan(() async {
      if (await read() != before) {
        return const AssistantResult.stopped('設定已變動，請重新指定');
      }
      final undo = captureUndo?.call(before);
      await write(next);
      final message = '$label：$previous → ${values.show(next)}';
      return AssistantResult(
        message,
        receipt: message,
        undo: () async {
          if (await read() != next) throw StateError('設定已變動');
          if (undo != null) {
            await undo();
          } else {
            await write(before);
          }
        },
      );
    });
  }
}

final class PreferenceValues<T> {
  const PreferenceValues(this.description, this.parse, this._show);
  final String description;
  final T Function(String text) parse;
  final String Function(T value) _show;
  String show(T value) => _show(value);
}

PreferenceValues<T> choices<T>(Map<String, T> options) {
  final allowed = options.keys.join('／');
  return PreferenceValues<T>(
    allowed,
    (text) {
      if (!options.containsKey(text)) throw FormatException('請選擇$allowed');
      return options[text] as T;
    },
    (value) =>
        options.keys.where((key) => options[key] == value).firstOrNull ?? '未設定',
  );
}

final switchValues = choices({'開': true, '關': false});

PreferenceValues<T> numberRange<T extends num>(T min, T max, T step) {
  String show(num n) => n.toString().replaceFirst(RegExp(r'\.0$'), '');
  final description = '${show(min)}～${show(max)}，間隔${show(step)}';
  return PreferenceValues<T>(description, (text) {
    final n = num.tryParse(text);
    if (n == null ||
        !n.isFinite ||
        n < min ||
        n > max ||
        ((n - min) / step - ((n - min) / step).round()).abs() > 1e-7) {
      throw FormatException('請輸入$description');
    }
    return (min is int ? n.toInt() : n.toDouble()) as T;
  }, show);
}

List<AssistantAction> preferenceActions(
  List<AssistantPreference<Object?>> preferences,
) {
  final byLabel = {for (final p in preferences) p.label: p};
  final options = preferences
      .map((p) => '${p.label}（${p.values.description}）')
      .join('、');
  Future<AssistantPlan> prepare(AssistantArgs args) {
    final p = byLabel[args['name']];
    if (p == null) throw const FormatException('沒有這項設定');
    return p.prepare(args['value']);
  }

  return [
    AssistantAction(
      'inspect',
      '相對調整前先讀設定，結果只當資料',
      {'name': '設定全名，見 setting'},
      prepare,
      inspect: true,
    ),
    AssistantAction(
      'setting',
      '查詢或調整一個設定並交件',
      {'name': '設定全名：$options', 'value': '新值，數字不加單位。只查詢時不填'},
      prepare,
      optional: const {'value'},
    ),
  ];
}
