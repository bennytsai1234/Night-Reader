// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'read_book_print_dao.dart';

// ignore_for_file: type=lint
mixin _$ReadBookPrintDaoMixin on DatabaseAccessor<AppDatabase> {
  $ReadBookPrintsTable get readBookPrints => attachedDatabase.readBookPrints;
  ReadBookPrintDaoManager get managers => ReadBookPrintDaoManager(this);
}

class ReadBookPrintDaoManager {
  final _$ReadBookPrintDaoMixin _db;
  ReadBookPrintDaoManager(this._db);
  $$ReadBookPrintsTableTableManager get readBookPrints =>
      $$ReadBookPrintsTableTableManager(
        _db.attachedDatabase,
        _db.readBookPrints,
      );
}
