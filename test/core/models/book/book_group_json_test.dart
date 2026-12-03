import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book_group.dart';

/// 分組的識別碼在備份 JSON 裡的樣子（ADR 0039 的多台同步用）。
void main() {
  test('fromJson 只收非空字串，型別不對或空白都當成沒有', () {
    expect(
      BookGroup.fromJson({'groupId': 1, 'syncId': 'group-1'}).syncId,
      'group-1',
    );
    expect(
      BookGroup.fromJson({'groupId': 1, 'syncId': '  group-1  '}).syncId,
      'group-1',
      reason: '前後空白拿掉',
    );
    expect(BookGroup.fromJson({'groupId': 1, 'syncId': ''}).syncId, isNull);
    expect(BookGroup.fromJson({'groupId': 1, 'syncId': '   '}).syncId, isNull);
    expect(BookGroup.fromJson({'groupId': 1, 'syncId': 7}).syncId, isNull);
    expect(BookGroup.fromJson({'groupId': 1}).syncId, isNull);
  });

  test('toJson 沒有識別碼時不寫這個鍵', () {
    expect(BookGroup(groupId: 1).toJson().containsKey('syncId'), isFalse);
    expect(
      BookGroup(groupId: 1, syncId: 'group-1').toJson()['syncId'],
      'group-1',
    );
  });
}
