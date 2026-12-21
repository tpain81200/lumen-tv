import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:lumen_core/models.dart';
import 'package:lumen_core/sources/xmltv.dart';
import 'package:lumen_core/sources/xtream.dart';

String _ts(DateTime t) {
  final u = t.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${u.year}${two(u.month)}${two(u.day)}${two(u.hour)}${two(u.minute)}00 +0000';
}

/// Big enough (> 1 MB) to exercise the incremental drain across chunk boundaries.
String _bigGuide(DateTime now) {
  final b = StringBuffer('<?xml version="1.0"?><tv>');
  for (var c = 0; c < 400; c++) {
    for (var h = -2; h < 30; h++) {
      final s = now.add(Duration(hours: h));
      b.write('<programme start="${_ts(s)}" stop="${_ts(s.add(const Duration(hours: 1)))}" '
          'channel="Ch$c.uk"><title>Show $c/$h</title><desc>${'x' * 60}</desc></programme>\n');
    }
  }
  b.write('</tv>');
  return b.toString();
}

void main() {
  late HttpServer server;
  late String body;

  setUpAll(() async {
    body = _bigGuide(DateTime.now());
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {
      final bytes = utf8.encode(body);
      req.response.add(req.uri.path.endsWith('.gz') ? gzip.encode(bytes) : bytes);
      req.response.close();
    });
  });
  tearDownAll(() => server.close(force: true));

  for (final path in ['/guide.xml', '/guide.xml.gz']) {
    test('streams $path and keeps only requested channels', () async {
      expect(body.length, greaterThan(1 << 20));
      final g = await loadXmltv('http://127.0.0.1:${server.port}$path', {'ch1.uk', 'ch399.uk'});
      expect(g.keys.toSet(), {'ch1.uk', 'ch399.uk'});
      expect(g['ch1.uk']!.length, 32);
      expect(g['ch399.uk']!.first.title, 'Show 399/-2');
      final starts = g['ch1.uk']!.map((p) => p.start).toList();
      expect(starts, [...starts]..sort());
    });
  }

  test('xtream guide url points at xmltv.php', () {
    final x = XtreamSource(server: 'http://h:8080', username: 'a', password: 'p');
    expect(Uri.parse(x.guideUrl(const Library([], []))!).toString(), 'http://h:8080/xmltv.php?username=a&password=p');
  });
}
