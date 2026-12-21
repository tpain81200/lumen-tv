import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_tv/models.dart';
import 'package:lumen_tv/sources/xmltv.dart';

void main() {
  test('a show listed twice is kept once, so the guide draws one box', () {
    final t = DateTime(2026, 12, 16);
    Programme p(String title, int startH, int endH) => Programme(
        title: title,
        description: '',
        start: t.add(Duration(hours: startH)),
        end: t.add(Duration(hours: endH)));
    final l = tidyProgrammes([
      p('Next', 1, 2),
      p('Real America', 0, 1),
      p('Real America', 0, 1), // duplicate from a second guide source
      p('Overlap', 0, 2), // overlaps the kept show
      p('Broken', 3, 3), // zero length
    ]);
    expect(l.map((e) => e.title), ['Real America', 'Next']);
  });
}
