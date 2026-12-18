import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../../test/support/screenshot.dart';

String _environment = '';
String get stressEnvironment => _environment;

String recordFonts(File manifest, Map<String, List<String>> fonts) {
  final data = jsonDecode(manifest.readAsStringSync()) as Map<String, dynamic>;
  final base = data['base'];
  if (base is! String || base.isEmpty || fonts.isEmpty) {
    throw StateError('缺少環境或字型資料');
  }
  final fingerprint = sha256
      .convert(utf8.encode(jsonEncode([base, fonts])))
      .toString();
  if (data.containsKey('fingerprint')) {
    if (data['fingerprint'] != fingerprint) {
      throw StateError('同一輪載入的字型不同');
    }
  } else {
    data['fonts'] = fonts;
    data['fingerprint'] = fingerprint;
    manifest.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(data),
    );
  }
  return fingerprint;
}

Future<void> loadStressFonts() async {
  const path = String.fromEnvironment('STRESS_MANIFEST');
  if (path.isEmpty) return loadScreenshotFonts();
  // 同一份 TTC 在介面與正文的轉換不同，按字族與載入順序記下實際內容。
  final fonts = <String, List<String>>{};
  await loadScreenshotFonts(
    onFont: (family, bytes) {
      (fonts[family] ??= []).add(sha256.convert(bytes).toString());
    },
  );
  _environment = recordFonts(File(path), fonts);
}
