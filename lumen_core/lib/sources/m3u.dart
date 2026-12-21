import 'dart:convert';

import 'dart:isolate';

import '../models.dart';
import 'adult_filter.dart';
import 'net.dart';
import 'source.dart';

/// A plain M3U / M3U Plus playlist URL, with optional XMLTV guide.
class M3uSource implements PlaylistSource {
  final String url;
  final String? epgUrl;

  M3uSource(this.url, {this.epgUrl});

  @override
  String get label => Uri.tryParse(url)?.host ?? url;

  @override
  Map<String, dynamic> toJson() => {'type': 'm3u', 'url': url, 'epg': epgUrl};

  @override
  Future<Library> load() async {
    final text = await fetchText(Uri.parse(url), timeout: const Duration(minutes: 3));
    if (!text.trimLeft().startsWith('#EXTM3U') && !text.contains('#EXTINF')) {
      throw FetchException('That URL did not return an M3U playlist.');
    }
    return Isolate.run(() => parseM3u(text));
  }

  @override
  String? guideUrl(Library lib) => (epgUrl != null && epgUrl!.isNotEmpty) ? epgUrl : lib.epgUrl;

  /// Plain M3U has no per-channel guide API; the full XMLTV guide is used.
  @override
  Future<List<Programme>> guideFor(Channel channel) async => const [];
}

final _attrRe = RegExp(r'([A-Za-z0-9_-]+)="([^"]*)"');

Map<String, String> _attrs(String line) =>
    {for (final m in _attrRe.allMatches(line)) m.group(1)!.toLowerCase(): m.group(2)!.trim()};

String _title(String extinf) {
  final q = extinf.lastIndexOf('"');
  final comma = extinf.indexOf(',', q < 0 ? 0 : q);
  return comma < 0 ? '' : extinf.substring(comma + 1).trim();
}

String? _nonEmpty(String? s) => (s == null || s.isEmpty) ? null : s;

/// Runs in an isolate.
Library parseM3u(String text) {
  String? epg;
  final cats = <String, Category>{};
  final channels = <Channel>[];
  final seen = <String>{};

  Map<String, String>? attrs;
  String? name;
  String? group;

  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXTM3U')) {
      final a = _attrs(line);
      epg = _nonEmpty(a['url-tvg'] ?? a['x-tvg-url'])?.split(',').first.trim();
      continue;
    }
    if (line.startsWith('#EXTINF')) {
      attrs = _attrs(line);
      name = _title(line);
      // iptv-org lists some channels in several groups ("Movies;Series"): use the first.
      group = _nonEmpty(attrs['group-title']?.split(';').first.trim());
      continue;
    }
    if (line.startsWith('#EXTGRP:')) {
      group ??= _nonEmpty(line.substring(8).trim());
      continue;
    }
    if (line.startsWith('#')) continue;

    // A stream URL.
    final url = line;
    final lower = url.toLowerCase();
    final isVod = lower.contains('/movie/') || lower.contains('/series/');
    final a = attrs ?? const <String, String>{};
    final adult = looksAdult(group) || looksAdult(name) || looksAdult(a['tvg-name']);
    if (!isVod && !adult && seen.add(url)) {
      final g = group ?? 'Uncategorised';
      final cat = cats.putIfAbsent(g, () => Category('g${cats.length}', g));
      final title = _nonEmpty(name) ?? _nonEmpty(a['tvg-name']) ?? url;
      channels.add(Channel(
        id: url,
        number: channels.length + 1,
        name: title,
        url: url,
        logo: _nonEmpty(a['tvg-logo']),
        categoryId: cat.id,
        epgId: _nonEmpty(a['tvg-id']),
      ));
    }
    attrs = null;
    name = null;
    group = null;
  }

  return Library(cats.values.toList(), channels, epgUrl: epg);
}
