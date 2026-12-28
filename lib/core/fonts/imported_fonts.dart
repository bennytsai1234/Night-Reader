import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'app_font.dart';
import 'font_data.dart';

typedef ChooseFontFace = Future<int?> Function(List<String> names);
typedef _ImportedFile = ({File file, String label});

/// 只保存在本機的字型。檔名裡的內容指紋決定字族，顯示名稱只取自本機。
/// 換一個同名檔也會重新排版；同一套字型再匯入不多存一份。
class ImportedFonts {
  ImportedFonts(this._directoryLoader, this._register);

  final Future<Directory> Function() _directoryLoader;
  final Future<void> Function(String family, Uint8List bytes) _register;
  final _files = <AppFont, _ImportedFile>{};
  // Flutter 會保留已註冊的字族直到 App 結束。移除後再匯入也只註冊一次。
  final _registered = <AppFont, Future<void>>{};
  Future<Directory>? _opening;

  List<AppFont> get fonts =>
      _files.keys.toList()..sort((a, b) => nameOf(a).compareTo(nameOf(b)));

  String nameOf(AppFont font) => _files[font]?.label ?? font.label;

  static String familyOf(AppFont font) => 'NightReader-${font.id}';

  Future<void> _registerOnce(AppFont font, Uint8List bytes) =>
      _registered.putIfAbsent(
        font,
        () => _register(familyOf(font), bytes).onError((Object error, stack) {
          _registered.remove(font);
          Error.throwWithStackTrace(error, stack);
        }),
      );

  Future<Directory> open() =>
      _opening ??= _scan().onError((Object error, stack) {
        _opening = null;
        Error.throwWithStackTrace(error, stack);
      });

  Future<Directory> _scan() async {
    final root = await _directoryLoader();
    final dir = Directory(p.join(root.path, 'imported'));
    final found = <AppFont, _ImportedFile>{};
    if (await dir.exists()) {
      await for (final file in dir.list(followLinks: false)) {
        if (file is! File) continue;
        final name = p.basename(file.path);
        final split = name.indexOf('_');
        if (split <= 0 || split == name.length - 1) continue;
        final font = AppFont.fromStorage(name.substring(0, split));
        if (font.isImported) {
          found[font] = (file: file, label: name.substring(split + 1));
        }
      }
    }
    _files.addAll(found);
    // 舊版匯入的名稱可能與新版新增的下載選項相同。保留原檔與選擇，
    // 讀齊所有名稱後再編號，避開已經存在的「(2)」。
    for (final MapEntry(key: font, value: entry) in found.entries) {
      if (AppFont.values.any((option) => option.label == entry.label)) {
        _files[font] = (
          file: entry.file,
          label: _availableName(entry.label, font),
        );
      }
    }
    return dir;
  }

  Future<void> load(AppFont font) async {
    await open();
    final file = _files[font]?.file;
    if (file == null) throw const FormatException('這台手機還沒匯入這套字型');
    final data = await FontData.read(file);
    if (AppFont.imported(data.digest) != font) {
      throw const FormatException('字型檔已損壞');
    }
    await _registerOnce(font, data.bytes);
  }

  Future<AppFont?> add(String path, ChooseFontFace? chooseFace) async {
    final dir = await open();
    var data = await FontData.read(File(path));
    var name = p.basenameWithoutExtension(path);
    if (data.faces.length > 1) {
      final index = await chooseFace?.call(data.faces);
      if (index == null) return null;
      name = data.faces[index];
      data = await data.withFace(index);
    }
    final font = AppFont.imported(data.digest);
    final existing = _files[font];
    final registered = _registered[font];
    if (existing != null &&
        registered != null &&
        await existing.file.exists()) {
      await registered;
      return font;
    }
    final label = existing?.label ?? _availableName(name, font);
    final file = existing?.file ?? File(p.join(dir.path, '${font.id}_$label'));
    await dir.create(recursive: true);
    // 暫存到上一層，開 App 清理未完成的 .part 時會一起收掉。
    final part = File(p.join(dir.parent.path, '${font.id}.part'));
    try {
      await part.writeAsBytes(data.bytes, flush: true);
      await _registerOnce(font, data.bytes);
      await part.rename(file.path);
    } finally {
      if (await part.exists()) await part.delete();
    }
    _files[font] = (file: file, label: label);
    return font;
  }

  String _availableName(String name, AppFont font) {
    final label = String.fromCharCodes(name.runes.take(40))
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f\x7f]'), '')
        .trim();
    final base = label.isEmpty ? font.label : label;
    final names = {
      for (final font in [AppFont.followApp, ...AppFont.values, ..._files.keys])
        nameOf(font),
    };
    var next = base;
    for (var i = 2; names.contains(next); i++) {
      next = '$base ($i)';
    }
    return next;
  }

  Future<void> remove(AppFont font) async {
    final file = _files[font]?.file;
    if (file == null) return;
    if (await file.exists()) await file.delete();
    _files.remove(font);
  }
}
