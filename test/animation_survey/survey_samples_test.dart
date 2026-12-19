import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'survey_samples.dart';

void main() {
  testWidgets('同源圖片共用識別，換圖仍可偵測', (tester) async {
    final first = (await tester.runAsync(() => createTestImage(cache: false)))!;
    final copy = first.clone();
    final other = (await tester.runAsync(() => createTestImage(cache: false)))!;
    addTearDown(() {
      first.dispose();
      copy.dispose();
      other.dispose();
    });
    await tester.pumpWidget(
      Row(
        textDirection: TextDirection.ltr,
        children: [
          for (final image in [first, copy, other])
            RawImage(image: image, width: 60, height: 60),
        ],
      ),
    );
    final records = sample(tester).where((r) => r[0] == 'image').toList();
    expect(records, hasLength(3));
    expect(records[0][1], records[1][1]);
    expect(records[0][1], isNot(records[2][1]));
  });
  testWidgets('巡檢只記實際顯示的內容，保留尺寸的隱藏項不遮住底下的元件', (tester) async {
    const base = Color(0xff234567);
    const hidden = Color(0xffabcdef);
    const replacement = Color(0xfffedcba);
    await tester.pumpWidget(
      const Stack(
        textDirection: TextDirection.ltr,
        fit: StackFit.expand,
        children: [
          ColoredBox(color: base),
          Visibility.maintain(visible: false, child: ColoredBox(color: hidden)),
          Visibility(
            visible: false,
            replacement: Center(
              child: SizedBox.square(
                dimension: 24,
                child: ColoredBox(color: replacement),
              ),
            ),
            child: SizedBox(),
          ),
        ],
      ),
    );
    final records = sample(tester);
    expect(records.map((r) => r[11]), isNot(contains(hidden.toARGB32())));
    expect(
      records.where((r) => r[13] == false).map((r) => r[11]),
      containsAll([base.toARGB32(), replacement.toARGB32()]),
    );
  });
}

Iterable<dynamic> sample(WidgetTester tester) {
  final dir = Directory.systemTemp.createTempSync('survey-visibility-');
  addTearDown(() => dir.deleteSync(recursive: true));
  final file = File('${dir.path}/samples.json');
  final sampler = SurveySampler(tester);
  addTearDown(sampler.dispose);
  sampler.sample(-1);
  sampler.write(file, phases: []);
  final data = jsonDecode(file.readAsStringSync()) as Map;
  return (data['frames'][0]['set'] as Map).values;
}
