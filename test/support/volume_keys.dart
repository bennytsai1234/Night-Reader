import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('night_reader/reader_device');

TestDefaultBinaryMessenger _messenger() =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

/// 代替原生端記下閱讀器說的「現在攔不攔」音量鍵，這項測試結束就停。
List<bool> watchVolumeKeyPaging([List<bool>? paging]) {
  final heard = paging ?? <bool>[];
  _messenger().setMockMethodCallHandler(_channel, (call) async {
    if (call.method == 'setVolumeKeyPaging') heard.add(call.arguments as bool);
    return null;
  });
  addTearDown(() => _messenger().setMockMethodCallHandler(_channel, null));
  return heard;
}

/// 同 [watchVolumeKeyPaging]，這個群組的每項測試都重新記。
List<bool> recordVolumeKeyPaging() {
  final paging = <bool>[];
  setUp(() => watchVolumeKeyPaging(paging..clear()));
  return paging;
}

/// 代替原生端送來攔下的音量鍵。
Future<void> sendVolumeKey({required bool down}) =>
    sendFromReaderDevice(MethodCall('volumeKey', down));

/// 代替原生端呼叫閱讀器。
Future<void> sendFromReaderDevice(MethodCall call) =>
    _messenger().handlePlatformMessage(
      _channel.name,
      _channel.codec.encodeMethodCall(call),
      (_) {},
    );
