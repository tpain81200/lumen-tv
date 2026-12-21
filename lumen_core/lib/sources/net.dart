import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Some IPTV panels reject the default `Dart/x.y` user agent.
const userAgent = 'LumenTV/0.1 (Linux; Android TV)';

class FetchException implements Exception {
  final String message;
  FetchException(this.message);
  @override
  String toString() => message;
}

final _client = http.Client();

Future<Uint8List> fetchBytes(Uri uri, {Duration timeout = const Duration(seconds: 90)}) async {
  final res = await _client.get(uri, headers: {'User-Agent': userAgent}).timeout(timeout);
  if (res.statusCode != 200) {
    throw FetchException('Server ${uri.host} answered HTTP ${res.statusCode}.');
  }
  return res.bodyBytes;
}

Future<String> fetchText(Uri uri, {Duration timeout = const Duration(seconds: 90)}) async =>
    utf8.decode(await fetchBytes(uri, timeout: timeout), allowMalformed: true);

String describeError(Object e) {
  if (e is FetchException) return e.message;
  if (e is TimeoutException) return 'The server took too long to respond.';
  if (e is SocketException)
    return 'Could not reach the server. Check the address and your connection.';
  if (e is HandshakeException) return 'Secure connection failed (TLS).';
  if (e is FormatException) return 'The server sent data this app could not read.';
  return e.toString();
}
