import 'package:night_reader/core/exception/app_exception.dart';

/// 換源尚未開始。換源面板會顯示原因，讓讀者保留原書並重試。
final class ReadTraceSaveException extends AppException {
  ReadTraceSaveException() : super('閱讀地圖還沒存好，請稍後再試');
}
