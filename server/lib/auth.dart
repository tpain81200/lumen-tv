import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart';

const sessionCookie = 'lumen_session';
const sessionLength = Duration(days: 30);

/// Single-user login with a signed session cookie and brute-force limits:
/// 5 wrong passwords per IP per 15 minutes, and 20 wrong passwords in an hour
/// from internet addresses locks internet logins for an hour (home network
/// addresses are never locked out, same idea as term-gate).
class Auth {
  final String user;
  final String password;
  final List<int> _key;
  final DateTime Function() now;

  final Map<String, List<DateTime>> _failsByIp = {};
  final List<DateTime> _publicFails = [];
  DateTime? _publicLockedUntil;

  Auth({
    required this.user,
    required this.password,
    required String secret,
    DateTime Function()? clock,
  })  : _key = utf8.encode(secret),
        now = clock ?? DateTime.now;

  String _sign(String payload) =>
      base64Url.encode(Hmac(sha256, _key).convert(utf8.encode(payload)).bytes).replaceAll('=', '');

  static bool _equal(String a, String b) {
    final x = utf8.encode(a), y = utf8.encode(b);
    var diff = x.length ^ y.length;
    for (var i = 0; i < x.length && i < y.length; i++) {
      diff |= x[i] ^ y[i];
    }
    return diff == 0;
  }

  String issue() {
    final exp = now().add(sessionLength).millisecondsSinceEpoch ~/ 1000;
    final payload = '${base64Url.encode(utf8.encode(user)).replaceAll('=', '')}.$exp';
    return '$payload.${_sign(payload)}';
  }

  bool verify(String? token) {
    if (token == null) return false;
    final parts = token.split('.');
    if (parts.length != 3) return false;
    final payload = '${parts[0]}.${parts[1]}';
    if (!_equal(_sign(payload), parts[2])) return false;
    final exp = int.tryParse(parts[1]);
    return exp != null && exp * 1000 > now().millisecondsSinceEpoch;
  }

  bool isAuthed(Request r) => verify(readCookie(r, sessionCookie));

  /// Returns null on success, or a reason the login was refused.
  String? attempt(String ip, String u, String p) {
    final t = now();
    final private = isPrivateIp(ip);
    if (!private && _publicLockedUntil != null && t.isBefore(_publicLockedUntil!)) {
      return 'locked';
    }
    final fails = (_failsByIp[ip] ??= [])
      ..removeWhere((f) => t.difference(f) > const Duration(minutes: 15));
    if (fails.length >= 5) return 'too-many';

    final ok = _equal(u, user) & _equal(p, password);
    if (ok) {
      _failsByIp.remove(ip);
      return null;
    }
    fails.add(t);
    if (!private) {
      _publicFails
        ..add(t)
        ..removeWhere((f) => t.difference(f) > const Duration(hours: 1));
      if (_publicFails.length >= 20) {
        _publicLockedUntil = t.add(const Duration(hours: 1));
        _publicFails.clear();
      }
    }
    return 'wrong';
  }

  static String cookieHeader(String value, {required bool secure, Duration? maxAge}) {
    final parts = [
      '$sessionCookie=$value',
      'Path=/',
      'HttpOnly',
      'SameSite=Lax',
      'Max-Age=${(maxAge ?? sessionLength).inSeconds}',
      if (secure) 'Secure',
    ];
    return parts.join('; ');
  }
}

String? readCookie(Request r, String name) {
  final header = r.headers['cookie'];
  if (header == null) return null;
  for (final part in header.split(';')) {
    final i = part.indexOf('=');
    if (i > 0 && part.substring(0, i).trim() == name) return part.substring(i + 1).trim();
  }
  return null;
}

bool isPrivateIp(String ip) {
  final a = InternetAddress.tryParse(ip);
  if (a == null) return false;
  if (a.isLoopback || a.isLinkLocal) return true;
  final b = a.rawAddress;
  if (a.type == InternetAddressType.IPv4) {
    return b[0] == 10 ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168) ||
        (b[0] == 100 && b[1] >= 64 && b[1] <= 127);
  }
  return (b[0] & 0xfe) == 0xfc; // IPv6 ULA
}

/// The client's address. Forwarded headers are trusted only from a private
/// peer (your reverse proxy), so internet clients can't fake their address.
String clientIp(Request r) {
  final info = r.context['shelf.io.connection_info'];
  final peer = info is HttpConnectionInfo ? info.remoteAddress.address : '0.0.0.0';
  if (!isPrivateIp(peer)) return peer;
  final real = r.headers['x-real-ip']?.trim();
  if (real != null && InternetAddress.tryParse(real) != null) return real;
  final fwd = r.headers['x-forwarded-for']?.split(',').first.trim();
  if (fwd != null && InternetAddress.tryParse(fwd) != null) return fwd;
  return peer;
}
