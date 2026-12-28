import '../database/app_database.dart';
import '../database/dao/book_dao.dart';
import '../database/dao/bookmark_dao.dart';
import '../database/dao/ai_find_dao.dart';
import '../database/dao/chapter_trace_dao.dart';
import '../database/dao/highlight_dao.dart';
import '../database/dao/book_source_dao.dart';
import '../database/dao/chapter_dao.dart';
import '../database/dao/book_group_dao.dart';
import '../database/dao/cache_dao.dart';
import '../database/dao/cookie_dao.dart';
import '../database/dao/download_dao.dart';
import '../database/dao/read_book_print_dao.dart';
import '../database/dao/read_record_dao.dart';
import '../database/dao/replace_rule_dao.dart';
import '../database/dao/search_book_dao.dart';
import '../database/dao/search_history_dao.dart';
import '../database/dao/search_keyword_dao.dart';
import '../database/dao/reader_chapter_content_dao.dart';
import 'get_it.dart';

export 'get_it.dart';

/// 註冊資料庫與所有 DAO。主 isolate 與書源 isolate（連到同一個資料庫）共用。
void registerDatabase(AppDatabase database) {
  getIt.registerSingleton<AppDatabase>(database);
  getIt.registerLazySingleton<BookDao>(() => BookDao(getIt<AppDatabase>()));
  getIt.registerLazySingleton<BookSourceDao>(
    () => BookSourceDao(getIt<AppDatabase>()),
  );
  getIt.registerLazySingleton<ChapterDao>(
    () => ChapterDao(getIt<AppDatabase>()),
  );
  getIt.registerLazySingleton<BookGroupDao>(
    () => BookGroupDao(getIt<AppDatabase>()),
  );
  getIt.registerLazySingleton<BookmarkDao>(
    () => BookmarkDao(getIt<AppDatabase>()),
  );
  getIt.registerLazySingleton<HighlightDao>(
    () => HighlightDao(getIt<AppDatabase>()),
  );
  getIt.registerLazySingleton<ChapterTraceDao>(
    () => ChapterTraceDao(getIt<AppDatabase>()),
  );
  getIt.registerLazySingleton<AiFindDao>(() => AiFindDao(getIt<AppDatabase>()));
  getIt.registerLazySingleton<CacheDao>(() => CacheDao(getIt<AppDatabase>()));
  getIt.registerLazySingleton<CookieDao>(() => CookieDao(getIt<AppDatabase>()));
  getIt.registerLazySingleton<DownloadDao>(
    () => DownloadDao(getIt<AppDatabase>()),
  );
  getIt.registerLazySingleton<ReadRecordDao>(
    () => ReadRecordDao(getIt<AppDatabase>()),
  );
  getIt.registerLazySingleton<ReadBookPrintDao>(
    () => ReadBookPrintDao(getIt<AppDatabase>()),
  );
  getIt.registerLazySingleton<ReplaceRuleDao>(
    () => ReplaceRuleDao(getIt<AppDatabase>()),
  );
  getIt.registerLazySingleton<SearchBookDao>(
    () => SearchBookDao(getIt<AppDatabase>()),
  );
  getIt.registerLazySingleton<SearchHistoryDao>(
    () => SearchHistoryDao(getIt<AppDatabase>()),
  );
  getIt.registerLazySingleton<SearchKeywordDao>(
    () => SearchKeywordDao(getIt<AppDatabase>()),
  );
  getIt.registerLazySingleton<ReaderChapterContentDao>(
    () => ReaderChapterContentDao(getIt<AppDatabase>()),
  );
}
