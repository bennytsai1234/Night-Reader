import 'package:flutter/widgets.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';

/// 移出會一併刪掉夜讀保存的內容。單本、書架多選與詳情用同一個確認框。
Future<bool> confirmRemoveFromShelf(BuildContext context, List<Book> books) {
  if (books.isEmpty) return Future.value(false);
  final local = books.where((book) => book.isLocal).length;
  return showAppConfirm(
    context: context,
    title: books.length == 1
        ? "${context.ui('把')}《${books.single.name}》${context.ui('移出書架？')}"
        : context.ui('把 ${books.length} 本書移出書架？'),
    translateTitle: false,
    message: local == 0
        ? '下載的正文與封面一起刪除。'
        : books.length == 1
        ? '夜讀裡的這份原檔與封面一起刪除。'
        : local == books.length
        ? '夜讀裡的原檔與封面一起刪除。'
        : '下載的正文、封面與本地書在夜讀裡的原檔一起刪除。',
    confirmLabel: '移出',
    destructive: true,
    irreversible: true,
  );
}
