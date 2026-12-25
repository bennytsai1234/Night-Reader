import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('night_reader/reader_device');

TestDefaultBinaryMessenger _messenger() =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

/// 代替原生端記下閱讀器說的「現在攔不攔」音量鍵；每項測試重新記。
List<bool> recordVolumeKeyPaging() {
  final paging = <bool>[];
  setUp(() {
    paging.clear();
    _messenger().setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'setVolumeKeyPaging') {
        paging.add(call.arguments as bool);
      }
      return null;
    });
  });
  tearDown(() => _messenger().setMockMethodCallHandler(_channel, null));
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
