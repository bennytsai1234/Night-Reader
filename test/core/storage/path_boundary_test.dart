import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/storage/path_boundary.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late Directory outside;

  setUp(() {
    final temp = Directory.systemTemp.createTempSync('path_boundary_');
    root = Directory(p.join(temp.path, 'root'))..createSync();
    outside = Directory(p.join(temp.path, 'outside'))..createSync();
    addTearDown(() => temp.deleteSync(recursive: true));
  });

  test('資料夾本身與裡面都算在裡面，只看路徑的每一層', () {
    expect(pathInside(root.path, root.path), isTrue);
    expect(pathInside(root.path, p.join(root.path, 'a', 'b.cbz')), isTrue);
    expect(pathInside(root.path, p.join(outside.path, 'x')), isFalse);
    // 名字開頭一樣的隔壁資料夾不是裡面。
    expect(pathInside(root.path, '${root.path}別的'), isFalse);
    // 上層、走進上層再回來都不是。
    expect(pathInside(root.path, p.dirname(root.path)), isFalse);
    expect(
      pathInside(root.path, p.join(root.path, '..', 'outside', 'x')),
      isFalse,
    );
  });

  test('檔案或上層還不存在時照最近一層存在的資料夾判斷', () {
    final missing = p.join(root.path, '還沒有的資料夾', '檔案.cbz');
    expect(pathInside(root.path, missing), isTrue);
    expect(
      pathInside(root.path, p.join(root.path, '..', '還沒有的', '檔案.cbz')),
      isFalse,
    );
  });

  test('解開捷徑後跑出資料夾的不算在裡面', () {
    final link = p.join(root.path, 'link');
    try {
      Link(link).createSync(outside.path);
    } on FileSystemException {
      markTestSkipped('這個系統不能建符號連結');
      return;
    }
    expect(pathInside(root.path, p.join(link, 'x')), isFalse);
  });
}
