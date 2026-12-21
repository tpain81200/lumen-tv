import 'dart:convert';

import 'package:test/test.dart';
import 'package:lumen_core/sources/m3u.dart';
import 'package:lumen_core/sources/source.dart';
import 'package:lumen_core/sources/xmltv.dart';
import 'package:lumen_core/sources/xtream.dart';

void main() {
  group('Xtream URL detection', () {
    test('get.php m3u_plus link becomes an Xtream source', () {
      final s = PlaylistSource.fromUrl(
          'http://iptv.example.com:8080/get.php?username=alice&password=secret&type=m3u_plus&output=ts');
      expect(s, isA<XtreamSource>());
      final x = s as XtreamSource;
      expect(x.server, 'http://iptv.example.com:8080/');
      expect(x.username, 'alice');
      expect(x.password, 'secret');
      expect(x.ext, 'ts');
    });

    test('no port, m3u8 output', () {
      final x = XtreamSource.tryParse('http://example.org/get.php?username=u&password=p&output=m3u8')!;
      expect(x.server, 'http://example.org/');
      expect(x.ext, 'm3u8');
    });

    test('plain m3u link stays M3U', () {
      expect(PlaylistSource.fromUrl('https://example.org/list.m3u'), isA<M3uSource>());
    });

    test('server normalisation', () {
      expect(XtreamSource.normalizeServer('example.org:25461'), 'http://example.org:25461/');
    });
  });

  test('parseXtreamLive builds stream URLs and drops empty categories', () {
    final cats = jsonEncode([
      {'category_id': '1', 'category_name': 'News'},
      {'category_id': '2', 'category_name': 'Empty'},
    ]);
    final streams = jsonEncode([
      {'num': 2, 'name': 'B', 'stream_id': 202, 'stream_icon': '', 'epg_channel_id': null, 'category_id': '1'},
      {'num': 1, 'name': 'A', 'stream_id': 101, 'stream_icon': 'http://x/a.png', 'epg_channel_id': 'a.uk', 'category_id': '1'},
    ]);
    final lib = parseXtreamLive([cats, streams, 'http://h:80/', 'u s', 'p', 'ts']);
    expect(lib.categories.map((c) => c.name), ['News']);
    expect(lib.channels.map((c) => c.name), ['A', 'B']);
    expect(lib.channels.first.url, 'http://h:80/live/u%20s/p/101.ts');
    expect(lib.channels.first.epgId, 'a.uk');
    expect(lib.channels.last.logo, isNull);
    expect(lib.channels.last.epgId, isNull);
  });

  test('parseM3u reads attributes, groups, epg url and skips VOD', () {
    const text = '''#EXTM3U url-tvg="http://epg/guide.xml.gz"
#EXTINF:-1 tvg-id="bbc1.uk" tvg-name="BBC One" tvg-logo="http://l/bbc.png" group-title="UK: News",BBC One, HD
http://h/live/u/p/1.ts
#EXTINF:-1,No Attrs
#EXTGRP:Misc
http://h/live/u/p/2.ts
#EXTINF:-1 group-title="Movies",Some Film
http://h/movie/u/p/9.mkv
''';
    final lib = parseM3u(text);
    expect(lib.epgUrl, 'http://epg/guide.xml.gz');
    expect(lib.channels.length, 2);
    expect(lib.channels[0].name, 'BBC One, HD');
    expect(lib.channels[0].epgId, 'bbc1.uk');
    expect(lib.channels[0].logo, 'http://l/bbc.png');
    expect(lib.categories.map((c) => c.name), ['UK: News', 'Misc']);
    expect(lib.channels[1].name, 'No Attrs');
  });

  test('parseXmltv windows programmes and handles offsets/entities', () {
    final now = DateTime.utc(2026, 12, 4, 12).toLocal();
    const xml = '''<tv>
<programme start="20261204110000 +0000" stop="20261204130000 +0000" channel="bbc1.uk">
  <title lang="en">News &amp; Weather</title><desc>Today&#39;s headlines</desc>
</programme>
<programme start="20261204140000 +0100" stop="20261204150000 +0100" channel="bbc1.uk"><title>Next</title></programme>
<programme start="20261101000000 +0000" stop="20261101010000 +0000" channel="bbc1.uk"><title>Old</title></programme>
</tv>''';
    final g = parseXmltv(xml, now);
    final list = g['bbc1.uk']!;
    expect(list.map((p) => p.title), ['News & Weather', 'Next']);
    expect(list.first.description, "Today's headlines");
    expect(list.first.isLiveAt(now), isTrue);
    expect(list[1].start.toUtc(), DateTime.utc(2026, 12, 4, 13));
  });
}
