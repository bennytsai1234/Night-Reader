import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

/// 文件、支援、暫存與快取各是 [root] 底下的一個資料夾。
class RootPaths extends PathProviderPlatform {
  RootPaths(this.root);

  final String root;

  @override
  Future<String?> getApplicationDocumentsPath() async => p.join(root, 'docs');

  @override
  Future<String?> getApplicationSupportPath() async => p.join(root, 'support');

  @override
  Future<String?> getTemporaryPath() async => p.join(root, 'temp');

  @override
  Future<String?> getApplicationCachePath() async => p.join(root, 'cache');
}

/// 文件、支援、暫存與快取都是 [path]。
class SinglePath extends PathProviderPlatform {
  SinglePath(this.path);

  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;

  @override
  Future<String?> getApplicationCachePath() async => path;
}
