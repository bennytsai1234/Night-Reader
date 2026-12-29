import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/background_work/paused_work_file.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('paused-work'));
  tearDown(() => dir.deleteSync(recursive: true));

  PausedWorkFile file() => PausedWorkFile('job', directory: () async => dir);

  test('the last save is what a fresh start reads back', () async {
    final first = file()
      ..save('第 1 輪')
      ..save('第 2 輪')
      ..save('第 3 輪');
    await first.flush();
    expect(await file().read(), '第 3 輪');
    expect(dir.listSync().map((e) => e.uri.pathSegments.last), [
      'job.json',
    ], reason: '暫存檔改名後不留');
  });

  test('nothing saved reads as null', () async {
    expect(await file().read(), isNull);
  });

  test('after close the save is gone and a late save does not bring it '
      'back', () async {
    final job = file()..save('第 1 輪');
    await job.flush();
    job.save('第 2 輪');
    await job.close();
    job.save('第 3 輪');
    await job.flush();
    expect(job.isClosed, isTrue);
    expect(await file().read(), isNull);
    expect(dir.listSync(), isEmpty);
  });

  test('ending the previous job does not delete the save the next job of the '
      'same kind just wrote', () async {
    final previous = file()..save('上一件');
    await previous.flush();
    final closing = previous.close();
    final next = file()..save('下一件');
    await next.flush();
    await closing;
    expect(await file().read(), '下一件');

    // 反過來：下一件還沒寫，上一件的刪掉；下一件之後照寫。
    final old = file()..save('舊的');
    await old.flush();
    final fresh = file();
    await old.close();
    expect(await file().read(), isNull);
    fresh.save('新的');
    await fresh.flush();
    expect(await file().read(), '新的');
  });

  test('存到一半被系統收掉留下的暫存檔，下次開 App 就清掉，不會越積越多', () async {
    // 每次被收掉都可能剛好在寫：以前的版本每次留一個不同名字的。
    for (final left in ['job.json.111.tmp', 'job.json.222.tmp']) {
      File('${dir.path}/$left').writeAsStringSync('寫到一半');
    }
    final other = File('${dir.path}/other.json.333.tmp')
      ..writeAsStringSync('別件工作的');
    File('${dir.path}/job.json').writeAsStringSync('第 1 輪');

    expect(await file().read(), '第 1 輪');
    expect(
      dir.listSync().map((e) => e.uri.pathSegments.last),
      unorderedEquals(['job.json', other.uri.pathSegments.last]),
    );
  });

  test('空間不夠、存不進去時，寫到一半的暫存檔不留著佔空間', () async {
    await IOOverrides.runZoned(() async {
      final job = file()..save('第 1 輪');
      await job.flush();
    }, createFile: (path) => _FullDisk(path));
    expect(dir.listSync(), isEmpty);
  });
}

/// 寫了一半就沒有空間的檔案。
class _FullDisk extends Fake implements File {
  _FullDisk(this.path);

  @override
  final String path;

  File get _real => Zone.root.run(() => File(path));

  @override
  Directory get parent => _real.parent;

  @override
  Future<bool> exists() => _real.exists();

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) => _real.delete();

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    await _real.writeAsString(contents.substring(0, 1));
    throw FileSystemException('No space left on device', path);
  }
}
