// 照步驟檔在模擬器上操作夜讀 profile 版一次，同時開 Dart CPU 取樣，列出主 isolate
// 連續忙超過一拍（8.3ms）的每一段：在第幾次觸控之後多久、忙多久、最花時間的函式。
// 用來對 emu_report.py 列出的卡一下：同一個場景、同一次觸控之後差不多的時刻。
//
// 步驟檔和 scene.sh 的一樣（adb shell 指令或 `sleep 秒數`，PKG 換成套件名）。步驟裡有
// `am start` 時，啟動後等 logcat 印出 VM service 位址再連上、開取樣，冷啟動也量得到。
//
// 用法（在 repo 根目錄）：
//   dart --packages=.dart_tool/package_config.json tool/phone_trace/cpu_scene.dart 步驟檔 [套件名] [取樣 JSON]
// 給了取樣 JSON 就把每個取樣（時刻是 CLOCK_MONOTONIC 微秒、呼叫堆疊由內往外）寫進去，
// scene.sh 設 NR_CPU=1 時用它和 Perfetto 追蹤對齊，看卡住那一幀在跑哪些函式（cpu_frames.py）。
// 要先設 ANDROID_SERIAL；App 要是 profile 版（docs/agents/emulator.md「找卡頓」）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';

const _beatMs = 1000 / 120;

Future<ProcessResult> _adb(List<String> args) => Process.run('adb', args);

Future<String> _waitForService({required int since}) async {
  for (var i = 0; i < 100; i++) {
    final log =
        (await _adb(['logcat', '-d', '-s', 'flutter'])).stdout as String;
    final hits = RegExp(r'Dart VM service is listening on (http://\S+)')
        .allMatches(log)
        .toList();
    if (hits.length > since) return hits.last.group(1)!;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError('等不到 VM service 位址');
}

Future<int> _serviceCount() async {
  final log = (await _adb(['logcat', '-d', '-s', 'flutter'])).stdout as String;
  return RegExp('Dart VM service is listening').allMatches(log).length;
}

Future<VmService> _connect(String http, List<int> ports) async {
  final uri = Uri.parse(http);
  final result = await _adb(['forward', 'tcp:0', 'tcp:${uri.port}']);
  final port = int.tryParse(result.stdout.toString().trim());
  if (result.exitCode != 0 || port == null || port <= 0) {
    throw StateError('無法連到模擬器的效能取樣服務：${result.stderr}');
  }
  ports.add(port);
  final ws = uri.replace(scheme: 'ws', port: port, path: '${uri.path}ws');
  return vmServiceConnectUri(ws.toString());
}

Future<String> _mainIsolate(VmService svc) async {
  for (var i = 0; i < 50; i++) {
    final vm = await svc.getVM();
    final iso = vm.isolates!.where((i) => i.name == 'main');
    if (iso.isNotEmpty) return iso.first.id!;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError('找不到 main isolate');
}

Future<void> main(List<String> args) async {
  final ports = <int>[];
  try {
    await _run(args, ports);
  } finally {
    for (final port in ports) {
      await _adb(['forward', '--remove', 'tcp:$port']);
    }
  }
}

/// 取樣只在本次追蹤期間生效。關閉連線本身不會停止 VM 的取樣器。
final class CpuSampling {
  CpuSampling(this.service);

  final VmService service;
  final _previous = <String, String>{};

  Future<void> start() async {
    const requested = {'profiler': 'true', 'profile_period': '250'};
    final flags = (await service.getFlagList()).flags!;
    for (final entry in requested.entries) {
      final original = flags
          .firstWhere((f) => f.name == entry.key)
          .valueAsString!;
      if (original == entry.value) continue;
      _previous[entry.key] = original;
      await service.setFlag(entry.key, entry.value);
    }
  }

  Future<void> close() async {
    try {
      await Future.wait([
        for (final name in _previous.keys.toList().reversed)
          service.setFlag(name, _previous[name]!),
      ]);
    } finally {
      await service.dispose();
    }
  }
}

Future<void> _run(List<String> args, List<int> ports) async {
  final pkg = args.length > 1 ? args[1] : 'com.inkpage.reader.debug';
  final steps = File(args[0])
      .readAsLinesSync()
      .map((l) => l.trim().replaceAll('PKG', pkg))
      .where((l) => l.isNotEmpty)
      .toList();
  final clock = Stopwatch()..start();
  final touches = <double>[];
  CpuSampling? sampling;
  String? iso;
  // VM 的時鐘（微秒）對到這支程式的時鐘（毫秒）。
  var vmAt = 0;
  var wallAt = 0.0;

  Future<void> attach(String http) async {
    final svc = await _connect(http, ports);
    sampling = CpuSampling(svc);
    iso = await _mainIsolate(svc);
    await sampling!.start();
    await svc.clearCpuSamples(iso!);
    vmAt = (await svc.getVMTimelineMicros()).timestamp!;
    wallAt = clock.elapsedMicroseconds / 1000;
  }

  late final CpuSamples s;
  try {
    // 沒有冷啟動的場景：先連上正在跑的那一個程序，再開始操作。
    if (!steps.any((l) => l.startsWith('am start'))) {
      await attach(await _waitForService(since: 0));
      clock.reset();
      wallAt = 0;
    }
    var planned = 0.0; // 步驟檔排定的時刻（毫秒），sleep 照這個走，不累積延遲。
    for (final line in steps) {
      if (line.startsWith('sleep')) {
        planned += double.parse(line.split(RegExp(r'\s+'))[1]) * 1000;
        final wait = planned - clock.elapsedMicroseconds / 1000;
        if (wait > 0) {
          await Future<void>.delayed(
            Duration(microseconds: (wait * 1000).round()),
          );
        }
        continue;
      }
      if (line.startsWith('input')) {
        touches.add(clock.elapsedMicroseconds / 1000);
      }
      if (line.startsWith('am force-stop') || line.startsWith('am start')) {
        final previous = sampling;
        sampling = null;
        await previous?.close();
      }
      if (line.startsWith('am start')) {
        final before = await _serviceCount();
        await _adb(['shell', line]);
        await attach(await _waitForService(since: before));
        continue;
      }
      await _adb(['shell', line]);
    }
    final svc = sampling!.service;
    final end = (await svc.getVMTimelineMicros()).timestamp!;
    s = await svc.getCpuSamples(iso!, vmAt, end - vmAt);
  } finally {
    await sampling?.close();
  }
  final fns = s.functions!;
  final period = s.samplePeriod! / 1000.0;

  String name(int i) {
    final f = fns[i].function;
    var n = '$f';
    var owner = '';
    if (f is FuncRef) {
      n = f.name ?? '?';
      final o = f.owner;
      if (o is ClassRef) owner = '${o.name}.';
      if (o is FuncRef) owner = '${o.name}.';
    } else if (f is NativeFunction) {
      n = f.name ?? '?';
    }
    final url = fns[i].resolvedUrl ?? '';
    final app =
        url.contains('/lib/') &&
        !url.contains('flutter') &&
        !url.contains('pub-cache');
    return '$owner$n${app ? ' [app]' : ''}';
  }

  final samples = [...s.samples!]
    ..sort((a, b) => a.timestamp!.compareTo(b.timestamp!));
  if (args.length > 2) {
    File(args[2]).writeAsStringSync(
      jsonEncode({
        'period_us': s.samplePeriod,
        'samples': [
          for (final x in samples)
            {'t': x.timestamp, 's': x.stack!.map(name).toList()},
        ],
      }),
    );
  }
  double wall(int vmMicros) => (vmMicros - vmAt) / 1000 + wallAt;
  stdout.writeln(
    '觸控（ms）：${touches.map((t) => t.round()).toList()}  取樣 ${samples.length} 個',
  );
  var i = 0;
  while (i < samples.length) {
    var j = i;
    while (j + 1 < samples.length &&
        samples[j + 1].timestamp! - samples[j].timestamp! <= 1000) {
      j++;
    }
    final burst = samples.sublist(i, j + 1);
    i = j + 1;
    final ms = burst.length * period;
    if (ms < _beatMs) continue;
    final at = wall(burst.first.timestamp!);
    final k = touches.where((t) => t <= at).length;
    final off = k == 0 ? at : at - touches[k - 1];
    final self = <String, int>{};
    final incl = <String, int>{};
    for (final x in burst) {
      final names = x.stack!.map(name).toList();
      if (names.isEmpty) continue;
      self.update(names.first, (v) => v + 1, ifAbsent: () => 1);
      for (final n in names.where((n) => n.endsWith('[app]')).toSet()) {
        incl.update(n, (v) => v + 1, ifAbsent: () => 1);
      }
    }
    String top(Map<String, int> m, int k) {
      final e = m.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
      return e
          .take(k)
          .map((e) => '${e.key} ${(e.value * period).toStringAsFixed(1)}')
          .join(' | ');
    }

    stdout.writeln('== 第$k下後 ${off.round()}ms 忙 ${ms.toStringAsFixed(1)}ms');
    stdout.writeln('  自己：${top(self, 5)}');
    stdout.writeln('  App：${top(incl, 8)}');
  }
}
