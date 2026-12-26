import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import '../models.dart';
import 'net.dart';

final _progRe = RegExp(r'<programme\b([^>]*)>(.*?)</programme>', dotAll: true);
final _attrRe = RegExp(r'''([a-zA-Z_-]+)=["']([^"']*)["']''');
final _titleRe = RegExp(r'<title\b[^>]*>(.*?)</title>', dotAll: true);
final _descRe = RegExp(r'<desc\b[^>]*>(.*?)</desc>', dotAll: true);
final _timeRe = RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?\s*([+-]\d{4})?');
final _numEntity = RegExp(r'&#(x?[0-9a-fA-F]+);');

const _closeTag = '</programme>';

/// Downloads and parses an XMLTV guide (plain or gzipped) in a background
/// isolate, streaming it so the whole file is never held in memory.
/// Keys are lower-cased channel ids. If [onlyIds] is given (lower-case),
/// other channels are skipped. Keeps programmes from 3 h ago to 36 h ahead.
Future<Map<String, List<Programme>>> loadXmltv(String url, Set<String>? onlyIds) =>
    Isolate.run(() => loadXmltvHere(url, onlyIds, const Duration(hours: 3)));

/// The same without an isolate of its own, from [past] ago.

Future<Map<String, List<Programme>>> loadXmltvHere(
    String url, Set<String>? onlyIds, Duration past) async {
  final client = HttpClient()
    ..userAgent = userAgent
    ..connectionTimeout = const Duration(seconds: 30);
  try {
    final req = await client.getUrl(Uri.parse(url));
    final res = await req.close();
    if (res.statusCode != 200) {
      throw FetchException('Guide server answered HTTP ${res.statusCode}.');
    }
    final now = DateTime.now();
    final from = now.subtract(past);
    final to = now.add(const Duration(hours: 36));
    final out = <String, List<Programme>>{};

    final text = StringBuffer();
    final utf8Sink = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(StringConversionSink.fromStringSink(text));
    Sink<List<int>>? input;

    await for (final chunk in res.timeout(const Duration(seconds: 60))) {
      if (input == null) {
        final gz = chunk.length > 1 && chunk[0] == 0x1f && chunk[1] == 0x8b;
        input = gz ? gzip.decoder.startChunkedConversion(utf8Sink) : utf8Sink;
      }
      input.add(chunk);
      if (text.length > 1 << 20) _drain(text, out, from, to, onlyIds);
    }
    input?.close();
    _drain(text, out, from, to, onlyIds);
    out.updateAll((_, l) => tidyProgrammes(l));
    return out;
  } finally {
    client.close(force: true);
  }
}

/// Parses every complete <programme> in [buf] and keeps the unparsed tail.
void _drain(StringBuffer buf, Map<String, List<Programme>> out, DateTime from, DateTime to,
    Set<String>? onlyIds) {
  final s = buf.toString();
  final cut = s.lastIndexOf(_closeTag);
  if (cut < 0) return;
  final end = cut + _closeTag.length;
  collectProgrammes(s.substring(0, end), out, from, to, onlyIds);
  buf.clear();
  buf.write(s.substring(end));
}

void collectProgrammes(String text, Map<String, List<Programme>> out, DateTime from, DateTime to,
    Set<String>? onlyIds) {
  for (final m in _progRe.allMatches(text)) {
    final a = {for (final x in _attrRe.allMatches(m.group(1)!)) x.group(1)!: x.group(2)!};
    final ch = a['channel']?.toLowerCase();
    if (ch == null || (onlyIds != null && !onlyIds.contains(ch))) continue;
    final start = parseXmltvTime(a['start']);
    final end = parseXmltvTime(a['stop']);
    if (start == null || end == null) continue;
    if (end.isBefore(from) || start.isAfter(to)) continue;
    final body = m.group(2)!;
    (out[ch] ??= []).add(Programme(
      title: _unescape(_titleRe.firstMatch(body)?.group(1) ?? ''),
      description: _unescape(_descRe.firstMatch(body)?.group(1) ?? ''),
      start: start,
      end: end,
    ));
  }
}

/// Parses a whole XMLTV document (used in tests).
Map<String, List<Programme>> parseXmltv(String text, DateTime now) {
  final out = <String, List<Programme>>{};
  collectProgrammes(
      text, out, now.subtract(const Duration(hours: 3)), now.add(const Duration(hours: 36)), null);
  out.updateAll((_, l) => tidyProgrammes(l));
  return out;
}

/// Sorts a channel's shows by start time and drops any that overlap one
/// already kept. Guides merged from several sources often list the same
/// slot twice, which would draw two boxes on top of each other.
List<Programme> tidyProgrammes(List<Programme> l) {
  final sorted = [...l]..sort((a, b) => a.start.compareTo(b.start));
  final kept = <Programme>[];
  for (final p in sorted) {
    if (!p.end.isAfter(p.start)) continue;
    if (kept.isNotEmpty && p.start.isBefore(kept.last.end)) continue;
    kept.add(p);
  }
  return kept;
}

/// `20241204120000 +0100` → local DateTime.
DateTime? parseXmltvTime(String? s) {
  if (s == null) return null;
  final m = _timeRe.firstMatch(s.trim());
  if (m == null) return null;
  var t = DateTime.utc(
    int.parse(m[1]!),
    int.parse(m[2]!),
    int.parse(m[3]!),
    int.parse(m[4]!),
    int.parse(m[5]!),
    int.parse(m[6] ?? '0'),
  );
  final off = m[7];
  if (off != null) {
    final sign = off[0] == '-' ? -1 : 1;
    final mins = int.parse(off.substring(1, 3)) * 60 + int.parse(off.substring(3, 5));
    t = t.subtract(Duration(minutes: sign * mins));
  }
  return t.toLocal();
}

String _unescape(String s) {
  var t = s.trim();
  if (t.startsWith('<![CDATA[') && t.endsWith(']]>')) {
    return t.substring(9, t.length - 3).trim();
  }
  t = t.replaceAllMapped(_numEntity, (m) {
    final v = m[1]!;
    final code = v.startsWith('x') ? int.tryParse(v.substring(1), radix: 16) : int.tryParse(v);
    return code == null ? m[0]! : String.fromCharCode(code);
  });
  return t
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
}
