// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'chapter_trace_dao.dart';

// ignore_for_file: type=lint
mixin _$ChapterTraceDaoMixin on DatabaseAccessor<AppDatabase> {
  $ChapterTracesTable get chapterTraces => attachedDatabase.chapterTraces;
  $ReturnPlacesTable get returnPlaces => attachedDatabase.returnPlaces;
  ChapterTraceDaoManager get managers => ChapterTraceDaoManager(this);
}

class ChapterTraceDaoManager {
  final _$ChapterTraceDaoMixin _db;
  ChapterTraceDaoManager(this._db);
  $$ChapterTracesTableTableManager get chapterTraces =>
      $$ChapterTracesTableTableManager(_db.attachedDatabase, _db.chapterTraces);
  $$ReturnPlacesTableTableManager get returnPlaces =>
      $$ReturnPlacesTableTableManager(_db.attachedDatabase, _db.returnPlaces);
}
