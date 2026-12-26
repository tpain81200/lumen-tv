import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;

import 'models.dart';
import 'search.dart';
import 'sources/net.dart';
import 'sources/source.dart';

/// Thrown when the Lumen TV server says the session has ended.
class NeedsLogin implements Exception {}

/// The app's link to the Lumen TV server. Every build goes through it, so
/// all provider traffic leaves through the server's VPN. In the browser it is
/// the page's own origin and the browser keeps the session cookie; the TV and
/// desktop apps remember the server address and the cookie themselves.
class ServerApi {
  static Uri? _base;

  /// Native builds: the session cookie's value (null when signed out).
  static String? cookie;

  static Uri get base => kIsWeb ? Uri.base : (_base ?? Uri.parse('https://localhost/'));
  static bool get configured => kIsWeb || _base != null;

  static void configure(Uri? base, String? sessionCookie) {
    _base = base;
    cookie = sessionCookie;
  }

  /// Headers every native request carries (the session); the browser adds
  /// its own cookie.
  static Map<String, String> get headers =>
      kIsWeb || cookie == null ? const {} : {'cookie': 'lumen_session=$cookie'};

  static Uri url(String path, [Map<String, String>? query]) {
    final u = base.resolve(path);
    return query == null ? u : u.replace(queryParameters: query);
  }

  static Uri _u(String path, [Map<String, String>? query]) => url(path, query);

  /// Turns what someone typed ("tv.example.com", "192.168.1.20:8097") into a
  /// server address: https for names, http for a bare IP address and port.
  static Uri? parseAddress(String text) {
    var t = text.trim();
    if (t.isEmpty) return null;
    if (!t.contains('://')) {
      final host = t.split('/').first.split(':').first;
      final isIp = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host) || host == 'localhost';
      t = '${isIp ? 'http' : 'https'}://$t';
    }
    final u = Uri.tryParse(t);
    if (u == null || u.host.isEmpty || !(u.scheme == 'http' || u.scheme == 'https')) return null;
    return Uri(scheme: u.scheme, host: u.host, port: u.hasPort ? u.port : null, path: '/');
  }

  static Future<dynamic> get(String path, [Map<String, String>? query]) async {
    final r =
        await http.get(_u(path, query), headers: headers).timeout(const Duration(seconds: 60));
    if (r.statusCode == 401) throw NeedsLogin();
    if (r.statusCode != 200) throw FetchException('Server error ${r.statusCode}');
    return jsonDecode(r.body);
  }

  /// False only when the server says the session is over; if it can't be
  /// reached, carry on (the channel list shows the error and a retry).
  static Future<bool> isSignedIn() async {
    if (!configured || (!kIsWeb && cookie == null)) return false;
    try {
      final r =
          await http.get(_u('/api/me'), headers: headers).timeout(const Duration(seconds: 15));
      return r.statusCode != 401;
    } catch (_) {
      return true;
    }
  }

  /// Returns null on success, or a message to show.
  static Future<String?> signIn(String user, String password) async {
    try {
      final r = await http.post(_u('/api/login'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({'user': user, 'password': password}));
      if (r.statusCode == 200) {
        if (!kIsWeb) {
          final m = RegExp(r'lumen_session=([^;]+)').firstMatch(r.headers['set-cookie'] ?? '');
          if (m == null) return 'The server did not start a session.';
          cookie = m.group(1);
        }
        return null;
      }
      final j = jsonDecode(r.body);
      return j is Map && j['error'] != null ? '${j['error']}' : 'Sign-in failed (${r.statusCode}).';
    } catch (_) {
      return 'Could not reach the Lumen TV server at ${base.host}.';
    }
  }

  /// Shared favourites / pinned groups: {favorites: [...], pinnedGroups: [...]}.
  static Future<Map<String, dynamic>> prefs() async =>
      await get('/api/prefs') as Map<String, dynamic>;

  /// Adds or removes ids in a shared list; returns the updated lists.
  static Future<Map<String, dynamic>> changePrefs(String kind, List<String> ids, bool on) async {
    final r = await http
        .post(_u('/api/prefs'),
            headers: {...headers, 'content-type': 'application/json'},
            body: jsonEncode({'kind': kind, 'ids': ids, 'on': on}))
        .timeout(const Duration(seconds: 20));
    if (r.statusCode == 401) throw NeedsLogin();
    if (r.statusCode != 200) throw FetchException('Server error ${r.statusCode}');
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  /// Makes a shared list exactly [ids]; returns the updated lists.
  static Future<Map<String, dynamic>> replacePrefs(String kind, List<String> ids) async {
    final r = await http
        .post(_u('/api/prefs'),
            headers: {...headers, 'content-type': 'application/json'},
            body: jsonEncode({'kind': kind, 'all': ids}))
        .timeout(const Duration(seconds: 20));
    if (r.statusCode == 401) throw NeedsLogin();
    if (r.statusCode != 200) throw FetchException('Server error ${r.statusCode}');
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  /// Moves items in a shared list into [ids]' order; returns the updated lists.
  static Future<Map<String, dynamic>> reorderPrefs(String kind, List<String> ids) async {
    final r = await http
        .post(_u('/api/prefs'),
            headers: {...headers, 'content-type': 'application/json'},
            body: jsonEncode({'kind': kind, 'order': ids}))
        .timeout(const Duration(seconds: 20));
    if (r.statusCode == 401) throw NeedsLogin();
    if (r.statusCode != 200) throw FetchException('Server error ${r.statusCode}');
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  /// Switches every device to another IPTV service; returns the new status.
  static Future<Map<String, dynamic>> switchSource(String id) async {
    final r = await http
        .post(_u('/api/source'),
            headers: {...headers, 'content-type': 'application/json'}, body: jsonEncode({'id': id}))
        .timeout(const Duration(seconds: 30));
    if (r.statusCode == 401) throw NeedsLogin();
    if (r.statusCode != 200) throw FetchException('Server error ${r.statusCode}');
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  /// Adds an IPTV service on the server (which checks it loads first).
  /// Returns the server's answer: {id, ...status} or {error}.
  static Future<Map<String, dynamic>> addSource(Map<String, String> fields) =>
      _postJson('/api/sources/add', fields, const Duration(seconds: 120));

  /// Removes a service added from the app. Returns status or {error}.
  static Future<Map<String, dynamic>> removeSource(String id) =>
      _postJson('/api/sources/remove', {'id': id}, const Duration(seconds: 30));

  static Future<Map<String, dynamic>> _postJson(
      String path, Map<String, String> body, Duration timeout) async {
    final r = await http
        .post(_u(path),
            headers: {...headers, 'content-type': 'application/json'}, body: jsonEncode(body))
        .timeout(timeout);
    if (r.statusCode == 401) throw NeedsLogin();
    final j = r.body.isEmpty ? null : jsonDecode(r.body);
    if (j is Map<String, dynamic> && (r.statusCode == 200 || j['error'] != null)) return j;
    throw FetchException('Server error ${r.statusCode}');
  }

  static Future<void> signOut() async {
    try {
      await http.post(_u('/api/logout'), headers: headers);
    } catch (_) {}
    cookie = null;
  }
}

class _Pending {
  final Completer<List<Programme>> done = Completer();
}

/// Channels and guide from the server. The app never sees provider URLs:
/// channels carry only an id, and logos come from /api/logo/<id>.
class ServerSource implements PlaylistSource {
  /// Last /api/library or /api/status answer (VPN, loading state, stream).
  Map<String, dynamic> status = const {};

  final Map<String, _Pending> _pending = {};
  Timer? _flush;

  @override
  String get label => ServerApi.base.host;

  @override
  Map<String, dynamic> toJson() => {'type': 'server'};

  @override
  String? guideUrl(Library lib) => null;

  @override
  Future<Library> load() async {
    final j = await ServerApi.get('/api/library') as Map<String, dynamic>;
    status = j;
    final categories = [
      for (final c in (j['categories'] as List? ?? const []))
        Category('${(c as Map)['i']}', '${c['n']}'),
    ];
    final channels = [
      for (final c in (j['channels'] as List? ?? const []))
        Channel(
          id: '${(c as Map)['i']}',
          number: (c['n'] as num?)?.toInt() ?? 0,
          name: '${c['t']}',
          url: '',
          categoryId: '${c['c']}',
          logo: c['l'] == 1 ? ServerApi.url('/api/logo/${c['i']}').toString() : null,
          epgId: c['e'] == 1 ? '${c['i']}' : null,
        ),
    ];
    if (channels.isEmpty && j['error'] != null) throw FetchException('${j['error']}');
    return Library(categories, channels);
  }

  Future<Map<String, dynamic>> refreshStatus() async {
    status = await ServerApi.get('/api/status') as Map<String, dynamic>;
    return status;
  }

  /// Guide requests made within ~40 ms are sent as one call.
  @override
  Future<List<Programme>> guideFor(Channel channel) {
    final p = _pending.putIfAbsent(channel.id, _Pending.new);
    _flush ??= Timer(const Duration(milliseconds: 40), _send);
    return p.done.future;
  }

  Future<void> _send() async {
    _flush = null;
    final batch = Map.of(_pending);
    _pending.clear();
    final ids = batch.keys.toList();
    for (var i = 0; i < ids.length; i += 150) {
      final chunk = ids.sublist(i, i + 150 > ids.length ? ids.length : i + 150);
      try {
        final j =
            await ServerApi.get('/api/guide', {'ids': chunk.join(',')}) as Map<String, dynamic>;
        for (final id in chunk) {
          batch[id]!.done.complete(_progs(j[id]));
        }
      } catch (e) {
        for (final id in chunk) {
          if (!batch[id]!.done.isCompleted) batch[id]!.done.complete(const []);
        }
      }
    }
  }

  static List<Programme> _progs(dynamic list) => [
        for (final p in (list as List? ?? const []))
          Programme(
            title: '${(p as Map)['t'] ?? ''}',
            description: '${p['d'] ?? ''}',
            start: DateTime.fromMillisecondsSinceEpoch((p['s'] as num).toInt()),
            end: DateTime.fromMillisecondsSinceEpoch((p['e'] as num).toInt()),
          ),
      ];

  /// Server-side search over every channel and the full guide.
  Future<(List<String>, List<(String, Programme)>)> search(String q) async {
    final j = await ServerApi.get('/api/search', {'q': q}) as Map<String, dynamic>;
    return (
      [for (final id in (j['channels'] as List? ?? const [])) '$id'],
      [
        for (final p in (j['programmes'] as List? ?? const []))
          ('${(p as Map)['i']}', _progs([p]).first),
      ],
    );
  }
}

/// Matches search results to channels (used by AppState).
List<ProgrammeHit> programmeHits(List<(String, Programme)> raw, Map<String, Channel> byId) => [
      for (final (id, p) in raw)
        if (byId[id] != null) ProgrammeHit(byId[id]!, p, 0),
    ];
