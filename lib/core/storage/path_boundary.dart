import 'dart:io';

import 'package:path/path.dart' as p;

/// [path] 解開捷徑（符號連結）後的實際位置，同 Java 的 canonicalPath：
/// 還不存在的部分接在最近一層存在的資料夾後面。
String canonicalPath(String path) {
  var existing = path;
  final rest = <String>[];
  while (FileSystemEntity.typeSync(existing, followLinks: false) ==
      FileSystemEntityType.notFound) {
    final parent = p.dirname(existing);
    if (parent == existing) return path;
    rest.insert(0, p.basename(existing));
    existing = parent;
  }
  return p.joinAll([File(existing).resolveSymbolicLinksSync(), ...rest]);
}

/// [path] 解開捷徑後在 [root]（也解開捷徑）裡，[root] 本身算在裡面；檔案或
/// 上層還不存在時照最近一層存在的資料夾判斷。只看路徑的每一層，不是字串
/// 前綴：`/cache` 和 `/cache_other` 是兩個地方。
bool pathInside(String root, String path) {
  final canonicalRoot = canonicalPath(p.normalize(root));
  final resolved = canonicalPath(p.normalize(path));
  return resolved == canonicalRoot || p.isWithin(canonicalRoot, resolved);
}
