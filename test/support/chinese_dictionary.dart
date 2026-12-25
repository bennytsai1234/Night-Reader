import 'dart:io';

import 'package:night_reader/core/chinese/chinese_utils.dart';

/// 直接從資產檔載入簡繁字典；給 `setUpAll` 用。
void loadChineseDictionary() => ChineseUtils.initializeFromDictionaryData([
  for (final path in ChineseUtils.dictionaryAssetPaths)
    File(path).readAsStringSync(),
]);
