import 'package:flutter/material.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';

/// 「加入書架？」的選擇；按取消、點框外是 null，留在閱讀器。這個框是按返回
/// 跳出來的，框開著時再按一次返回就是不加入直接離開。
enum ReaderExitChoice { addToBookshelf, leave }

abstract class ReaderExitFlowDelegate {
  Book get book;

  bool shouldPromptAddToBookshelfOnExit();

  Future<void> persistExitProgress();

  Future<void> addCurrentBookToBookshelf();

  Future<void> discardUnkeptBookStorage();
}

class ReaderPageExitCoordinator {
  static const progressWarning = '閱讀進度沒有存好，下次可能從先前的位置開始。';

  bool _isHandlingExit = false;

  /// 這次閱讀已經回過一次「不加入」（按取消或點框外）：之後再按返回不再
  /// 問，直接不加入離開。iPhone 沒有系統返回鍵，靠這個離得開。
  bool _declinedPrompt = false;

  Future<void> handleExitIntent({
    required BuildContext context,
    required ReaderExitFlowDelegate provider,
    required VoidCallback popNavigator,
  }) async {
    if (_isHandlingExit || !context.mounted) return;

    _isHandlingExit = true;
    try {
      final shouldPrompt =
          !_declinedPrompt && provider.shouldPromptAddToBookshelfOnExit();
      final choice = shouldPrompt
          ? await _showAddToBookshelfDialog(context, provider.book)
          : ReaderExitChoice.leave;
      if (choice == null) _declinedPrompt = true;
      if (choice == null || !context.mounted) return;
      final saved = await _persistProgress(provider);
      if (!context.mounted) return;
      switch (choice) {
        case ReaderExitChoice.addToBookshelf:
          try {
            await provider.addCurrentBookToBookshelf();
          } catch (error, stackTrace) {
            final message = failureMessage('加入書架', error, stackTrace);
            if (context.mounted) AppNotice.maybeOf(context)?.show(message);
            return;
          }
        case ReaderExitChoice.leave:
          if (!provider.book.isInBookshelf) await _discardStorage(provider);
      }
      if (!context.mounted) return;
      // 加入書架會另存一次位置，不留在書架上的書則原本就不記進度。
      // 先取回共用的提示位置，等下面那一頁接手才顯示。
      final warning =
          !saved &&
              choice == ReaderExitChoice.leave &&
              provider.book.isInBookshelf
          ? AppNotice.maybeOf(context)
          : null;
      popNavigator();
      if (warning != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          warning.show(progressWarning);
        });
      }
    } finally {
      _isHandlingExit = false;
    }
  }

  /// 存不進去（磁碟滿、讀寫錯誤）也照樣離開：留在閱讀器一樣存不了，
  /// 退不出去更糟。失敗記進 App 日誌。
  static Future<bool> _persistProgress(ReaderExitFlowDelegate provider) async {
    try {
      await provider.persistExitProgress();
      return true;
    } catch (error, stackTrace) {
      AppLog.e('離開閱讀器時存進度失敗', error: error, stackTrace: stackTrace);
      return false;
    }
  }

  /// 清不掉不留的書也照樣離開：留下的目錄與暫存下次開 App 還會再清。
  static Future<void> _discardStorage(ReaderExitFlowDelegate provider) async {
    try {
      await provider.discardUnkeptBookStorage();
    } catch (error, stackTrace) {
      AppLog.e('離開閱讀器時清掉不留的書失敗', error: error, stackTrace: stackTrace);
    }
  }

  /// 取消（留在閱讀器）、加入書架；框開著時再按一次返回是不加入直接離開。
  static Future<ReaderExitChoice?> _showAddToBookshelfDialog(
    BuildContext context,
    Book book,
  ) {
    return showAppAlert<ReaderExitChoice?>(
      context: context,
      title: '把《${book.name}》加入書架？',
      message: '加入書架才會留下這次的閱讀進度。',
      backValue: ReaderExitChoice.leave,
      actions: const [
        AppAlertAction(label: '取消', value: null),
        AppAlertAction(label: '加入書架', value: ReaderExitChoice.addToBookshelf),
      ],
    );
  }
}
