import 'package:lumen_server/auth.dart';
import 'package:test/test.dart';

void main() {
  late DateTime t;
  Auth make() => Auth(user: 'admin', password: 'correct horse', secret: 'x' * 40, clock: () => t);
  setUp(() => t = DateTime(2026, 12, 5, 12));

  test('issued session verifies, expires after 30 days, and rejects tampering', () {
    final a = make();
    final tok = a.issue();
    expect(a.verify(tok), isTrue);
    expect(a.verify('${tok}x'), isFalse);
    final parts = tok.split('.');
    expect(a.verify('${parts[0]}.${int.parse(parts[1]) + 999}.${parts[2]}'), isFalse);
    expect(Auth(user: 'admin', password: 'p' * 10, secret: 'y' * 40, clock: () => t).verify(tok), isFalse);
    t = t.add(const Duration(days: 31));
    expect(a.verify(tok), isFalse);
  });

  test('right password works; 5 wrong per IP blocks that IP for 15 minutes', () {
    final a = make();
    expect(a.attempt('8.8.8.8', 'admin', 'correct horse'), isNull);
    for (var i = 0; i < 5; i++) {
      expect(a.attempt('8.8.8.8', 'admin', 'nope'), 'wrong');
    }
    expect(a.attempt('8.8.8.8', 'admin', 'correct horse'), 'too-many');
    expect(a.attempt('1.1.1.1', 'admin', 'correct horse'), isNull);
    t = t.add(const Duration(minutes: 16));
    expect(a.attempt('8.8.8.8', 'admin', 'correct horse'), isNull);
  });

  test('20 wrong from internet IPs locks internet logins for an hour; home network still works', () {
    final a = make();
    for (var i = 0; i < 20; i++) {
      a.attempt('9.9.${i ~/ 4}.${i % 4}', 'admin', 'nope');
    }
    expect(a.attempt('4.4.4.4', 'admin', 'correct horse'), 'locked');
    expect(a.attempt('192.168.1.50', 'admin', 'correct horse'), isNull);
    t = t.add(const Duration(minutes: 61));
    expect(a.attempt('4.4.4.4', 'admin', 'correct horse'), isNull);
  });

  test('private address detection', () {
    for (final ip in ['10.0.0.1', '172.20.0.5', '192.168.1.1', '127.0.0.1', '100.64.0.1', 'fd00::1']) {
      expect(isPrivateIp(ip), isTrue, reason: ip);
    }
    for (final ip in ['8.8.8.8', '172.32.0.1', '108.242.218.14', '2001:4860::1']) {
      expect(isPrivateIp(ip), isFalse, reason: ip);
    }
  });
}
