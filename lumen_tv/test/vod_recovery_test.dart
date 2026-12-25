import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_tv/vod/vod_recovery.dart';

void main() {
  Duration s(int n) => Duration(seconds: n);

  test('gives up after three tries in a row, waiting longer each time', () {
    final r = VodRecovery();
    expect([for (var i = 0; i < 4; i++) r.next(s(100))], [s(0), s(2), s(4), null]);
    r.reset();
    expect(r.next(s(100)), s(0));
  });

  test('playing on for a while makes room for new tries', () {
    final r = VodRecovery();
    for (var i = 0; i < 3; i++) {
      r.next(s(100));
    }
    r.playedTo(s(110));
    expect(r.next(s(110)), isNull);
    r.playedTo(s(140));
    expect(r.next(s(140)), s(0));
  });

  test('an end far from the end is a lost connection', () {
    expect(VodRecovery.endedEarly(s(1200), s(7200)), isTrue);
    expect(VodRecovery.endedEarly(s(7190), s(7200)), isFalse);
    expect(VodRecovery.endedEarly(s(7000), s(7200)), isFalse); // credits, wrong length
    expect(VodRecovery.endedEarly(s(100), Duration.zero), isFalse); // length unknown
  });
}
