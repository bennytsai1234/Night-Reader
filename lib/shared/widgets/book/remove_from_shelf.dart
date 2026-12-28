import 'package:flutter/widgets.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';

/// 移出會一併刪掉夜讀保存的內容。單本、書架多選與詳情用同一個確認框。
Future<bool> confirmRemoveFromShelf(BuildContext context, List<Book> books) {
  final local = books.any((book) => book.isLocal);
  final online = {
    for (final book in books)
      if (!book.isLocal) book.bookKind,
  };
  final downloads = [
    if (online.contains(BookSourceKind.novel)) '正文與插圖',
    if (online.contains(BookSourceKind.comic)) '漫畫圖片',
    if (online.contains(BookSourceKind.audio)) '音訊',
    if (online.contains(BookSourceKind.unsupported)) '離線檔案',
  ];
  final items = [
    if (downloads.isNotEmpty) '下載的${downloads.join('、')}',
    if (local) '夜讀內的本地書副本',
  ];
  return showAppConfirm(
    context: context,
    title: books.length == 1
        ? "${context.ui('把')}《${books.single.name}》${context.ui('移出書架？')}"
        : context.ui('把 ${books.length} 本書移出書架？'),
    translateTitle: false,
    message:
        '會刪除${items.join('、')}和封面。'
        "${local ? '匯入時選的原檔會保留。' : ''}"
        '未同步的進度可能遺失。',
    confirmLabel: '移出',
    irreversible: true,
  );
}
