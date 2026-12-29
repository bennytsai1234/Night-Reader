import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/sync/sync_store.dart';

import '../../support/settle_io.dart';

void main() {
  late Directory dir;
  late String path;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('sync_store_transfer');
    path = (File(
      '${dir.path}/book.txt',
    )..writeAsBytesSync(List.filled(300000, 65))).path;
  });
  tearDown(() => dir.delete(recursive: true));

  group('上傳的原檔', () {
    const idle = Duration(milliseconds: 50);

    test('送不出去（停住不收）超過閒置上限就算逾時；關掉後原檔不再開著', () async {
      var idled = false;
      final upload = SyncUploadFile(path, idle: idle).open(() => idled = true);
      final first = Completer<void>();
      late final StreamSubscription<List<int>> reading;
      reading = upload.stream.listen((_) {
        reading.pause();
        if (!first.isCompleted) first.complete();
      });
      await first.future;
      await Future<void>.delayed(idle * 3);

      expect(idled, isTrue);
      await upload.close();
      await File(path).delete();
    });

    test('一直有在送就不算逾時，送完後也不會再逾時', () async {
      // 倒數由測試接手、不看真的時間：讀檔多慢都不會變成逾時，只看有沒有
      // 每收到一段就重新倒數。
      final countdowns = HeldTimers(only: idle);
      final upload = SyncUploadFile(path, idle: idle).open(() {});
      var received = 0;
      var chunks = 0;
      await countdowns.run(() async {
        await for (final chunk in upload.stream) {
          received += chunk.length;
          chunks++;
          // 開始時一次，之後每收到一段再一次，舊的都停掉。
          expect(countdowns.all.length, greaterThan(chunks));
          expect(countdowns.active, [countdowns.all.last]);
        }
      });

      expect(received, 300000);
      expect(chunks, greaterThan(1));
      expect(countdowns.active, isEmpty, reason: '送完後不再逾時');
      await upload.close();
    });
  });

  group('下載寫進檔案', () {
    Never tooLarge() => throw const SyncStoreException.file('太大了');

    test('收完才留下檔案', () async {
      final target = '${dir.path}/got';
      await saveSyncDownload(
        Stream.fromIterable([
          [1, 2],
          [3],
        ]),
        target,
        maxBytes: 3,
        tooLarge: tooLarge,
      );
      expect(File(target).readAsBytesSync(), [1, 2, 3]);
    });

    test('超過上限、中途斷線都不留半個檔', () async {
      final target = '${dir.path}/got';
      await expectLater(
        saveSyncDownload(
          Stream.fromIterable([
            [1, 2],
            [3, 4],
          ]),
          target,
          maxBytes: 3,
          tooLarge: tooLarge,
        ),
        throwsA(isA<SyncStoreException>()),
      );
      expect(File(target).existsSync(), isFalse);

      final broken = StreamController<List<int>>();
      final saving = saveSyncDownload(
        broken.stream,
        target,
        maxBytes: 100,
        tooLarge: tooLarge,
      );
      broken
        ..add([1, 2])
        ..addError(const SocketException('斷了'));
      await expectLater(saving, throwsA(isA<SocketException>()));
      expect(File(target).existsSync(), isFalse);
    });
  });
}
