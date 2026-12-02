import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/features/reader/chapter/reader_content.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';

typedef ReaderContentLoader = Future<ReaderContent> Function(int index);

final class ChapterTextWindow {
  /// 測試用：累計的 [_prefetch] 次數。跳章失敗後視窗中心如果留在目標章，
  /// 對舊章一次預取整段會讓這個數跟著章距變大。
  @visibleForTesting
  static int debugPrefetchCallCount = 0;

  ChapterTextWindow({
    ReaderChapterRepository? repository,
    ReaderContentLoader? loadContent,
    this.windowRadius = 2,
  }) : assert(repository != null || loadContent != null),
       _repository = repository,
       _loadContent = loadContent ?? repository!.loadContent;

  final ReaderChapterRepository? _repository;
  final ReaderContentLoader _loadContent;

  /// Minimum prefetch radius. The screen may widen the resident range from
  /// admitted viewport and lead geometry.
  final int windowRadius;
  final StreamController<ChapterEvent> _events =
      StreamController<ChapterEvent>.broadcast();
  final LinkedHashMap<int, ChapterText> _window =
      LinkedHashMap<int, ChapterText>();
  final Map<int, Future<ChapterText>> _inFlight = <int, Future<ChapterText>>{};

  /// 取不到的章節。之後的 [load] 直接回報同一個失敗，不再對書源發請求；
  /// 使用者的動作（開書、跳章、捲到或翻到這一章的邊緣）才透過
  /// [forgetFailure]／[forgetFailures] 重試。
  final Map<int, ReaderContentUnavailableException> _failures =
      <int, ReaderContentUnavailableException>{};
  int? _residentFirst;
  int? _residentLast;
  int _generation = 0;
  bool _disposed = false;

  Stream<ChapterEvent> get events => _events.stream;

  int? get residentFirst => _residentFirst;
  int? get residentLast => _residentLast;

  bool isResident(ChapterId id) {
    final first = _residentFirst;
    final last = _residentLast;
    return first != null && last != null && id >= first && id <= last;
  }

  Future<ChapterText> load(ChapterId id) {
    if (_disposed) {
      return Future<ChapterText>.error(
        StateError('ChapterTextWindow has been disposed.'),
      );
    }
    final cached = _window.remove(id);
    if (cached != null) {
      _window[id] = cached;
      return Future<ChapterText>.value(cached);
    }
    final inFlight = _inFlight[id];
    if (inFlight != null) return inFlight;
    final failure = _failures[id];
    if (failure != null) return Future<ChapterText>.error(failure);
    final generation = _generation;
    late final Future<ChapterText> task;
    task = () async {
      final ReaderContent content;
      try {
        content = await _loadContent(id);
      } on ReaderContentUnavailableException catch (error) {
        if (!_disposed && generation == _generation) _failures[id] = error;
        rethrow;
      }
      final text = _adapt(content);
      if (_disposed || generation != _generation) return text;
      // A late semantic read is still returned to its caller, but cannot
      // reacquire raw-cache residency after demand has moved elsewhere.
      if (_residentFirst == null || isResident(id)) _window[id] = text;
      _events.add(
        ChapterEvent.loaded(chapterId: id, contentHash: text.contentHash),
      );
      // A semantic load is not a residency transfer. In particular a far jump
      // must be able to acquire its target while the old viewport still owns
      // the prefetch range. Eviction happens only in setResidentRange.
      return text;
    }();
    _inFlight[id] = task;
    void cleanUp() {
      if (identical(_inFlight[id], task)) _inFlight.remove(id);
    }

    unawaited(task.then<void>((_) => cleanUp(), onError: (_, _) => cleanUp()));
    return task;
  }

  /// Transfers raw-chapter residency ownership to an explicit contiguous
  /// range. The caller chooses the range from viewport/lead geometry; this
  /// repository only caches exactly that ownership set.
  void setResidentRange(int first, int last) {
    if (_disposed) return;
    var safeFirst = first < 0 ? 0 : first;
    var safeLast = last < safeFirst ? safeFirst : last;
    final count = _repository?.chapterCount;
    if (count != null && count > 0) {
      safeFirst = safeFirst.clamp(0, count - 1).toInt();
      safeLast = safeLast.clamp(safeFirst, count - 1).toInt();
    }
    _residentFirst = safeFirst;
    _residentLast = safeLast;
    _evictOutsideWindow();
    for (var index = safeFirst; index <= safeLast; index += 1) {
      unawaited(_prefetch(index));
    }
  }

  Future<void> _prefetch(int index) async {
    debugPrefetchCallCount++;
    try {
      await load(index);
    } on ReaderContentUnavailableException {
      // Residency warming is speculative. External unavailability is allowed
      // to stop this prefetch without pretending the operation was cancelled.
    } catch (error, stackTrace) {
      AppLog.e(
        'Text view chapter prefetch failed unexpectedly for chapter $index',
        error: error,
        stackTrace: stackTrace,
      );
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  ReaderContentUnavailableException? failureOf(ChapterId id) => _failures[id];

  void forgetFailure(ChapterId id) => _failures.remove(id);

  void forgetFailures() => _failures.clear();

  void invalidateLoaded({bool emitEvents = true}) {
    _generation += 1;
    final ids = _window.keys.toList(growable: false);
    _window.clear();
    _inFlight.clear();
    _failures.clear();
    if (!emitEvents || _disposed) return;
    for (final id in ids) {
      _events.add(ChapterEvent.invalidated(chapterId: id));
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _generation += 1;
    _window.clear();
    _inFlight.clear();
    await _events.close();
  }

  ChapterText _adapt(ReaderContent content) {
    return ChapterText(
      id: content.chapterIndex,
      title: content.title,
      paragraphs: content.paragraphs,
      displayText: content.displayText,
      contentHash: content.contentHash,
      illustrations: content.illustrations,
    );
  }

  void _evictOutsideWindow() {
    final first = _residentFirst;
    final last = _residentLast;
    if (first == null || last == null) return;
    final evicted = <int>[];
    _window.removeWhere((id, _) {
      final shouldEvict = id < first || id > last;
      if (shouldEvict) evicted.add(id);
      return shouldEvict;
    });
    for (final id in evicted) {
      _events.add(ChapterEvent.evicted(chapterId: id));
    }
  }
}
