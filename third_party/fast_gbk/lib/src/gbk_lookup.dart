import 'dart:typed_data';

import 'gbk_table.dart';

const int _firstLead = 0x81;
const int _lastLead = 0xFE;
const int _firstTrail = 0x40;
const int _lastTrail = 0xFE;
const int _noTrail = 0x7F;
const int _trailsPerLead = _lastTrail - _firstTrail;

/// GBK 兩個位元組（開頭在高位）對到的字；沒有這個字時是 null。
int? utf16OfGbk(int code) {
  final lead = code >> 8;
  final trail = code & 0xFF;
  if (lead < _firstLead ||
      lead > _lastLead ||
      trail < _firstTrail ||
      trail > _lastTrail ||
      trail == _noTrail) {
    return null;
  }
  final column = trail - _firstTrail - (trail > _noTrail ? 1 : 0);
  return gbkCharacters.codeUnitAt(
    (lead - _firstLead) * _trailsPerLead + column,
  );
}

/// [codeUnit] 的 GBK 兩個位元組（開頭在高位）；GBK 沒有這個字時是 null。
int? gbkOfUtf16(int codeUnit) {
  final code = _encodings[codeUnit];
  return code == 0 ? null : code;
}

/// 每個 UTF-16 碼元的 GBK 位元組，0 是沒有；第一次編碼時由
/// [gbkCharacters] 反過來排一次。
final Uint16List _encodings = _buildEncodings();

Uint16List _buildEncodings() {
  final table = Uint16List(0x10000);
  var index = 0;
  for (var lead = _firstLead; lead <= _lastLead; lead++) {
    for (var trail = _firstTrail; trail <= _lastTrail; trail++) {
      if (trail == _noTrail) continue;
      table[gbkCharacters.codeUnitAt(index++)] = lead << 8 | trail;
    }
  }
  for (var i = 0; i < gbkEncodeOnly.length; i += 2) {
    table[gbkEncodeOnly[i]] = gbkEncodeOnly[i + 1];
  }
  return table;
}
