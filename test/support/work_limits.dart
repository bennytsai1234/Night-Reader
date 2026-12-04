// 幀預算的工作量上限（ADR 0037「CI 怎麼擋」）：每段量測摘要裡動畫中
// （`moving && index > 0`）單幀最多重建、重畫、排版幾個，和
// `test/frame_budget/work_limits.json` 的上限比。數的是工作量，不看毫秒，
// 不受機器負載影響；會動的是資料回覆落在動畫中哪一幀，所以上限加餘裕、照
// 連跑三次的最大值定。字型不同（Windows 與 Linux）版面會差一點，排版數
// 也可能跟著差。
//
// 上限檔：測試名稱（`testWidgets` 的描述）→ 摘要名稱（`describeFrames` 的
// label）→ 各項上限；`{"static": "理由"}`（這段沒有動畫，動畫中出現幀就
// 失敗）；或 `{"unguarded": "理由"}`（這段不擋）。上限 = 量到的
// 值加餘裕（[withMargin]）。
//
//   FRAME_GATE=1       和上限檔比，不寫檔（CI）
//   FRAME_GATE=update  照這次量到的重寫這個測試的上限（變多變少都照新的）
//   FRAME_GATE=widen   和上限檔裡的取大的（連跑三次取最大時，第二、三次用）
//
// 不擋的摘要保留原樣，update、widen 不覆寫；沒有動畫的摘要這次也沒有動畫時
// 照舊。
import 'dart:convert';
import 'dart:io';

/// 上限檔的位置（`flutter test` 在專案根目錄跑）。
const workLimitsPath = 'test/frame_budget/work_limits.json';

/// 上限檔與失敗訊息用的項目名稱。
const workItemNames = {'rebuilt': '重建', 'painted': '重畫', 'laidOut': '排版'};

/// 一段量測裡動畫中每一項工作量的單幀最大值與落在第幾幀；[frames] 是動畫中
/// 的幀數。
class FrameWork {
  const FrameWork({
    required this.frames,
    required this.peaks,
    this.totals = const {},
  });

  final int frames;

  /// 項目 → 整段（含點下去後的第 0 幀與靜止時）合計；一個測試裡每一段都是
  /// 0 代表勾子沒接上（[hookFailures]）。
  final Map<String, int> totals;

  /// 項目（[workItemNames] 的 key）→（單幀最大值，第幾幀）。
  final Map<String, (int, int)> peaks;

  String describe() => frames == 0
      ? '動畫中 0 幀'
      : '動畫中 $frames 幀，單幀最多 '
            '${peaks.entries.map((e) => '${workItemNames[e.key]} ${e.value.$1}（第 ${e.value.$2} 幀）').join('、')}';
}

/// 量到 [observed] 時的上限：多 25%，至少多 10。重建、重畫每幀的數字在同一台
/// 電腦上多半固定，會動的是資料回覆落在動畫中哪一幀（發現補資料那段連跑三次
/// 都是 26，第四次 30）；動畫中整頁重建是多上百個，照樣擋得到。
int withMargin(int observed) =>
    observed + (observed * 0.25).ceil().clamp(10, 1 << 30);

/// 不擋的那一段在上限檔裡的寫法：`{"unguarded": "理由"}`。
const unguardedKey = 'unguarded';

/// 沒有動畫的那一段（畫面只在點下去後換一次）在上限檔裡的寫法：
/// `{"static": "理由"}`。照樣檢查：哪天動畫中有幀了就失敗，改成照上限比。
const staticKey = 'static';

/// 一段摘要和上限比的失敗訊息；空的是通過。[entry] 是上限檔裡這一段（沒有
/// 是 null）。
List<String> workFailures(
  String where,
  FrameWork work,
  Map<String, Object?>? entry,
) {
  if (entry == null) {
    return ['$where：上限檔沒有這一段，跑 FRAME_GATE=update 加上（$workLimitsPath）'];
  }
  if (entry[unguardedKey] != null) return const [];
  if (entry[staticKey] != null) {
    return [
      if (work.frames > 0)
        '$where：上限檔寫這段沒有動畫，這次動畫中有 ${work.frames} 幀，'
            '拿掉「$staticKey」後跑 FRAME_GATE=update',
    ];
  }
  final failures = unmeasuredFailures(where, work);
  for (final MapEntry(key: item, value: (count, frame)) in work.peaks.entries) {
    final limit = entry[item];
    if (limit is! int) {
      failures.add(
        '$where：上限檔沒有「${workItemNames[item]}」，跑 FRAME_GATE=update 加上',
      );
    } else if (count > limit) {
      failures.add(
        '$where：動畫中第 $frame 幀${workItemNames[item]} $count 個，'
        '上限 $limit（$workLimitsPath）',
      );
    }
  }
  for (final item in entry.keys) {
    if (!work.peaks.containsKey(item)) {
      failures.add('$where：上限檔多出「$item」，跑 FRAME_GATE=update 拿掉');
    }
  }
  return failures;
}

/// 量不到時失敗，不當成 0 通過：動畫中一幀都沒有。這段本來就沒有動畫的
/// （畫面只在點下去後換一次），在上限檔寫成 [staticKey] 並寫明。動畫中某一項是 0
/// 是動畫只改圖層、沒排版或沒重畫，照常比（上限照餘裕給 2）。
List<String> unmeasuredFailures(String where, FrameWork work) => [
  if (work.frames == 0)
    '$where：動畫中 0 幀，量不到工作量；這段沒有動畫的話，上限檔這一段寫 '
        '{"$staticKey": "理由"}',
];

/// 一個測試裡每一段合計後某一項還是 0：計數的勾子沒接上，不當成通過。
List<String> hookFailures(String test, Iterable<FrameWork> works) => [
  for (final item in {for (final work in works) ...work.totals.keys})
    if (works.every((work) => (work.totals[item] ?? 0) == 0))
      '「$test」：每一段${workItemNames[item]}都是 0，計數沒接上',
];

/// 一個測試量完時，上限檔裡這個測試的段落和這次量到的比：缺的、多出的。
List<String> keyFailures(
  String test,
  List<String> labels,
  Map<String, Object?>? section,
) {
  if (section == null) {
    return ['「$test」：上限檔沒有這個測試，跑 FRAME_GATE=update 加上（$workLimitsPath）'];
  }
  return [
    for (final label in section.keys)
      if (!labels.contains(label))
        '「$test／$label」：上限檔多出這一段（這次沒量到），跑 FRAME_GATE=update 拿掉',
  ];
}

/// 照這次量到的 [observed]（摘要名稱 → 各項單幀最大值）算出新的段落。
/// [widen] 時和 [old] 取大的；不擋的段落照舊，沒有動畫的段落這次也沒有
/// 動畫時照舊。
Map<String, Map<String, Object?>> updatedSection(
  Map<String, Object?>? old,
  Map<String, Map<String, int>> observed, {
  required bool widen,
}) => {
  for (final MapEntry(key: label, value: counts) in observed.entries)
    label: switch (old?[label]) {
      final Map<String, Object?> kept when kept[unguardedKey] != null => kept,
      final Map<String, Object?> kept
          when kept[staticKey] != null && counts.isEmpty =>
        kept,
      final previous => {
        for (final MapEntry(key: item, value: count) in counts.entries)
          item: widen && previous is Map && previous[item] is int
              ? (previous[item] as int) > withMargin(count)
                    ? previous[item] as int
                    : withMargin(count)
              : withMargin(count),
      },
    },
};

/// 讀上限檔；沒有檔是空的。
Map<String, Map<String, Object?>> readWorkLimits([
  String path = workLimitsPath,
]) {
  final file = File(path);
  if (!file.existsSync()) return {};
  return _parse(file.readAsStringSync());
}

Map<String, Map<String, Object?>> _parse(String text) {
  if (text.trim().isEmpty) return {};
  final json = jsonDecode(text) as Map<String, Object?>;
  return {
    for (final MapEntry(:key, :value) in json.entries)
      key: (value as Map).cast<String, Object?>(),
  };
}

/// 把 [test] 的段落換成 [section] 寫回上限檔。同時跑好幾個測試檔時各自是
/// 一個程序，讀改寫之間鎖住檔案。
void writeWorkSection(
  String test,
  Map<String, Map<String, Object?>> section, [
  String path = workLimitsPath,
]) {
  final file = File(path)..createSync(recursive: true);
  final handle = file.openSync(mode: FileMode.append);
  try {
    handle.lockSync(FileLock.blockingExclusive);
    handle.setPositionSync(0);
    final text = utf8.decode(handle.readSync(handle.lengthSync()));
    final limits = _parse(text)..[test] = section;
    final bytes = utf8.encode(formatWorkLimits(limits));
    handle
      ..truncateSync(0)
      ..setPositionSync(0)
      ..writeFromSync(bytes)
      ..flushSync();
  } finally {
    handle.unlockSync();
    handle.closeSync();
  }
}

/// 上限檔的寫法：測試照名稱排序，每一段一行，改了哪一段 diff 一眼看得出。
String formatWorkLimits(Map<String, Map<String, Object?>> limits) {
  final tests = limits.keys.toList()..sort();
  final buffer = StringBuffer('{\n');
  for (final (i, test) in tests.indexed) {
    buffer.write('  ${jsonEncode(test)}: {\n');
    final section = limits[test]!;
    for (final (j, label) in section.keys.indexed) {
      buffer.write(
        '    ${jsonEncode(label)}: ${_entry(section[label])}'
        '${j == section.length - 1 ? '' : ','}\n',
      );
    }
    buffer.write('  }${i == tests.length - 1 ? '' : ','}\n');
  }
  buffer.write('}\n');
  return buffer.toString();
}

String _entry(Object? entry) => entry is Map
    ? '{${entry.entries.map((e) => '${jsonEncode(e.key)}: ${jsonEncode(e.value)}').join(', ')}}'
    : jsonEncode(entry);
