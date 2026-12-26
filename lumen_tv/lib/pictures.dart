import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'models.dart';
import 'server_api.dart';

class TeamArt {
  final String name;
  final String logo;

  /// 0xRRGGBB, or null when it isn't known.
  final int? color;
  const TeamArt(this.name, this.logo, this.color);
}

/// What to draw for a show: a picture, the two teams playing, or a league's logo.
class ShowArt {
  final String? picture;

  /// [picture] is an upright poster.
  final bool tall;
  final List<TeamArt> teams;
  final String? league;
  const ShowArt({this.picture, this.tall = false, this.teams = const [], this.league});

  static ShowArt? parse(dynamic j) {
    if (j is! Map) return null;
    // The server's own copy, or (without a server) where the picture is.
    String? url(dynamic t) => t is! String
        ? null
        : t.startsWith('http')
            ? t
            : ServerApi.url('/api/vod/img/$t').toString();
    final teams = [
      for (final t in j['v'] as List? ?? const [])
        TeamArt('${t['n']}', url(t['l']) ?? '', int.tryParse('${t['c']}', radix: 16)),
    ];
    return ShowArt(
        picture: url(j['p']),
        tall: j['tall'] == 1,
        teams: teams.length == 2 ? teams : const [],
        league: url(j['g']));
  }
}

class _Entry {
  ShowArt? art;
  bool done = false;
  int tries = 0;
}

/// Pictures for what's on, from the server (or [LocalNow] without one). Asking for one that isn't known
/// yet fetches it (many at a time) and tells listeners when it's there.
class PictureStore extends ChangeNotifier {
  final Map<String, _Entry> _all = {};
  final Set<String> _want = {};
  Timer? _flush;
  int _token = 0;

  /// A server from before there were pictures.
  bool _none = false;

  /// Who's asked: {items, shows} -> {items, shows}.
  Future<Map<String, dynamic>?> Function(Map<String, dynamic> body) ask = post;

  static Future<Map<String, dynamic>?> post(Map<String, dynamic> body) async {
    final r = await http
        .post(ServerApi.url('/api/pictures'),
            headers: {...ServerApi.headers, 'content-type': 'application/json'},
            body: jsonEncode(body))
        .timeout(const Duration(seconds: 20));
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200) throw Exception('pictures ${r.statusCode}');
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  ShowArt? of(Channel c, Programme p) => _get('c${p.start.millisecondsSinceEpoch} ${c.id}');

  /// By name, for what isn't in the guide.
  ShowArt? ofShow(String name) => _get('s$name');

  ShowArt? _get(String key) {
    if (_none) return null;
    final e = _all[key];
    if (e != null) return e.art;
    if (_all.length > 5000) _all.clear();
    _all[key] = _Entry();
    _queue(key);
    return null;
  }

  void _queue(String key) {
    _want.add(key);
    _flush ??= Timer(const Duration(milliseconds: 60), _send);
  }

  void clear() {
    _token++;
    _all.clear();
    _want.clear();
    _none = false;
  }

  Future<void> _send() async {
    _flush = null;
    final token = _token;
    final keys = _want.take(80).toList();
    _want.removeAll(keys);
    if (_want.isNotEmpty) _flush = Timer(const Duration(milliseconds: 60), _send);
    if (keys.isEmpty) return;
    final items = [
      for (final k in keys)
        if (k[0] == 'c') k
    ];
    final shows = [
      for (final k in keys)
        if (k[0] == 's') k
    ];
    Map<String, dynamic>? j;
    try {
      j = await ask({
        'items': [
          for (final k in items)
            [k.substring(k.indexOf(' ') + 1), int.parse(k.substring(1, k.indexOf(' ')))],
        ],
        'shows': [for (final k in shows) k.substring(1)],
      });
      if (token != _token) return;
      if (j == null) {
        _none = true;
        return;
      }
    } catch (_) {
      if (token != _token) return;
    }
    final later = <String>[];
    var news = false;
    void take(List<String> keys, dynamic answers) {
      for (final (i, k) in keys.indexed) {
        final e = _all[k];
        if (e == null) continue;
        final a = answers is List && i < answers.length ? answers[i] : null;
        if (a == null) {
          // Still being looked up.
          if (++e.tries < 5) later.add(k);
          continue;
        }
        e
          ..done = true
          ..art = ShowArt.parse(a);
        news = news || e.art != null;
      }
    }

    take(items, j?['items']);
    take(shows, j?['shows']);
    if (later.isNotEmpty) {
      Timer(const Duration(seconds: 5), () {
        if (token == _token) later.where(_all.containsKey).forEach(_queue);
      });
    }
    if (news) notifyListeners();
  }
}
