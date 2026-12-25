import 'package:night_reader/core/source/source_interaction.dart';

/// 記下書源送到登入頁的訊息；不開網頁、不問驗證碼。
class RecordedSourceMessages implements SourceInteractionHandler {
  final List<SourceMessage> messages = [];

  @override
  Future<String?> browse(SourceBrowseRequest request) async => null;

  @override
  Future<String?> verificationCode(SourceCodeRequest request) async => null;

  @override
  void message(SourceMessage message) => messages.add(message);
}
