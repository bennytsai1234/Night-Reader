/// BookGroup - 書籍分組模型
/// (原 Android data/entities/BookGroup.kt)
class BookGroup {
  final int groupId;
  String groupName;
  String? coverPath;
  int order;
  bool enableRefresh;
  bool show;
  int bookSort;

  /// 分組的識別碼：多台手機同步時認同一組用（ADR 0039），和資料庫的
  /// `groupId` 無關。舊備份與 Legado 沒有這個欄位。
  String? syncId;

  int get id => groupId;
  String get name => groupName;
  set name(String v) => groupName = v;

  static const int idRoot = -100;
  static const int idAll = -1;
  static const int idLocal = -2;
  static const int idAudio = -3;
  static const int idNetNone = -4;
  static const int idLocalNone = -5;
  static const int idError = -11;

  /// 第 64 個分組的編號：最高位那個位元，是負數（同 Legado 的
  /// `Long.MIN_VALUE`）。其他負數編號是 Legado 的固定分組。
  static const int idHighestBit = -0x8000000000000000;

  /// [id] 是不是讀者自己建的分組（佔一個位元），不是固定分組。
  static bool isUserGroupId(int id) => id > 0 || id == idHighestBit;

  BookGroup({
    this.groupId = 1,
    this.groupName = '',
    this.coverPath,
    this.order = 0,
    this.enableRefresh = true,
    this.show = true,
    this.bookSort = -1,
    this.syncId,
  });

  Map<String, dynamic> toJson() {
    return {
      'groupId': groupId,
      'groupName': groupName,
      'coverPath': coverPath,
      'order': order,
      'enableRefresh': enableRefresh,
      'show': show,
      'bookSort': bookSort,
      // 舊版夜讀與 Legado 沒有這個欄位；沒有的分組不寫空值。
      if (syncId != null) 'syncId': syncId,
    };
  }

  factory BookGroup.fromJson(Map<String, dynamic> json) {
    final rawSyncId = json['syncId'];
    return BookGroup(
      groupId: json['groupId'] ?? 1,
      groupName: json['groupName'] ?? '',
      coverPath: json['coverPath'],
      order: json['order'] ?? 0,
      enableRefresh:
          json['enableRefresh'] == null ||
          json['enableRefresh'] == 1 ||
          json['enableRefresh'] == true,
      show: json['show'] == null || json['show'] == 1 || json['show'] == true,
      bookSort: json['bookSort'] ?? -1,
      // 只收非空字串：型別不對或只有空白都當成沒有。
      syncId: rawSyncId is String && rawSyncId.trim().isNotEmpty
          ? rawSyncId.trim()
          : null,
    );
  }
}
