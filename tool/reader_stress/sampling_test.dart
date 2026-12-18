import 'package:flutter_test/flutter_test.dart';

import 'sampling.dart';

void main() {
  test('最後一個種子可達整數上限，不多跑也不少跑', () {
    const max = 0x7fffffffffffffff;
    expect(seedRange('$max', '1').values, [max]);
    expect(seedRange('${max - 1}', '2').values, [max - 1, max]);
    expect(() => seedRange('$max', '2'), throwsArgumentError);
    expect(() => seedRange('0', '0'), throwsArgumentError);
  });

  test('無效的步距、幀數與種子不能退回預設值', () {
    for (final raw in ['', 'abc', '-1', '1.5', '9223372036854775808']) {
      expect(() => stressInteger('QUALITY_STEP', raw), throwsArgumentError);
    }
    expect(stressInteger('QUALITY_FAST', '0'), 0);
    expect(
      () => stressInteger('QUALITY_FAST', '0', minimum: 1),
      throwsArgumentError,
    );
  });
}
