import 'package:flutter_test/flutter_test.dart';
import 'package:vm_service/vm_service.dart';

import 'cpu_scene.dart' show CpuSampling;

class _Service extends Fake implements VmService {
  _Service(this.flags, {this.failOn});

  final Map<String, String> flags;
  final String? failOn;
  bool closed = false;

  @override
  Future<FlagList> getFlagList() async => FlagList(
    flags: [
      for (final entry in flags.entries)
        Flag(name: entry.key, valueAsString: entry.value),
    ],
  );

  @override
  Future<Response> setFlag(String name, String value) async {
    if (value == failOn) throw StateError('取樣器無法設定');
    flags[name] = value;
    return Success();
  }

  @override
  Future<void> dispose() async {
    closed = true;
  }
}

void main() {
  test('函式取樣後保留原本就啟用的取樣器與頻率', () async {
    final service = _Service({'profiler': 'true', 'profile_period': '2000'});
    final sampling = CpuSampling(service);
    await sampling.start();
    expect(service.flags['profile_period'], '250');
    await sampling.close();
    expect(service.flags, {'profiler': 'true', 'profile_period': '2000'});
    expect(service.closed, isTrue);
  });

  test('設定途中失敗仍復原已啟用的取樣器和連線', () async {
    final service = _Service({
      'profiler': 'false',
      'profile_period': '1000',
    }, failOn: '250');
    final sampling = CpuSampling(service);
    try {
      await expectLater(sampling.start(), throwsStateError);
    } finally {
      await sampling.close();
    }
    expect(service.flags, {'profiler': 'false', 'profile_period': '1000'});
    expect(service.closed, isTrue);
  });
}
