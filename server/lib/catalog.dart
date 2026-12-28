import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:lumen_core/models.dart';
import 'package:lumen_core/now/games.dart';
import 'package:lumen_core/now/guide.dart';
import 'package:lumen_core/now/on_now.dart';
import 'package:lumen_core/now/scores.dart';
import 'package:lumen_core/now/teams.dart';
import 'package:lumen_core/vod.dart';
import 'package:lumen_core/search.dart';
import 'package:lumen_core/sources/net.dart';
import 'package:lumen_core/sources/source.dart';
import 'package:lumen_core/sources/xtream.dart';

import 'config.dart';
import 'streams.dart' show redactUrls;

void log(String msg) => stdout.writeln('${DateTime.now().toUtc().toIso8601String()} $msg');

PlaylistSource sourceFromConfig(SourceConfig c) {
  if (c.playlistUrl != null) return PlaylistSource.fromUrl(c.playlistUrl!, epgUrl: c.epgUrl);
  return XtreamSource(server: c.xtreamServer!, username: c.xtreamUser!, password: c.xtreamPass!);
}

class _Cached {
  final DateTime at;
  final List<Programme> items;
  _Cached(this.at, this.items);
}

/// Channels, groups, guide and logos, loaded on the server (through the VPN)
/// and handed to the browser without any provider URLs or logins.
class Catalog {
  final PlaylistSource source;
  final String cacheDir;

  Library? library;
  Map<String, Channel> byId = const {};
  List<SearchableChannel> _index = const [];
  Map<String, List<Programme>> _guide = const {};
  final Map<String, _Cached> _short = {};
  bool loading = false;
  bool guideLoading = false;
  String? error;
  String? guideError;
  DateTime? loadedAt;

  // Automatic retries: after a restart the first load can run before the VPN
  // is up, and the error used to stay until someone pressed reload. A failed
  // load is tried again after each of these waits (the last one repeats).
  static const defaultRetryDelays = [
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 5),
  ];

  /// The guide is a big download, so a guide that keeps failing slows down more.
  static const defaultGuideRetryDelays = [...defaultRetryDelays, Duration(minutes: 30)];

  final List<Duration> retryDelays;
  final List<Duration> guideRetryDelays;

  /// Whether failed loads should be retried, asked again before each retry
  /// (true only for the service being watched). Null: never retry.
  bool Function()? retryWhile;
  Timer? _retry;
  Timer? _guideRetry;
  int _fails = 0;
  int _guideFails = 0;

  Catalog(
    this.source, {
    required this.cacheDir,
    this.retryWhile,
    this.retryDelays = defaultRetryDelays,
    this.guideRetryDelays = defaultGuideRetryDelays,
  });

  Timer? _retryLater(String what, List<Duration> delays, int fails, void Function() run) {
    if (!(retryWhile?.call() ?? false)) return null;
    final wait = delays[fails < delays.length ? fails : delays.length - 1];
    log('$what: trying again in ${wait.inSeconds}s');
    return Timer(wait, () {
      if (retryWhile?.call() ?? false) run();
    });
  }

  /// Error text for the log, without the provider's host name.
  static String _forLog(String e) => e.replaceFirst(RegExp(r'^Server \S+ answered'), 'Server answered');

  Future<void> refresh({bool isRetry = false}) async {
    if (loading) return;
    _retry?.cancel();
    if (!isRetry) _fails = 0;
    loading = true;
    error = null;
    try {
      final lib = _opaqueIds(await source.load());
      library = lib;
      byId = {for (final c in lib.channels) c.id: c};
      final names = {for (final c in lib.categories) c.id: c.name};
      _index = [for (final c in lib.channels) SearchableChannel(c, names[c.categoryId] ?? '')];
      _short.clear();
      loadedAt = DateTime.now();
      _fails = 0;
      log('playlist loaded: ${lib.channels.length} channels, ${lib.categories.length} groups');
    } catch (e) {
      error = redactUrls(describeError(e), '');
      log('playlist failed: ${_forLog(error!)}');
      _retry = _retryLater('playlist', retryDelays, _fails++, () => refresh(isRetry: true));
    } finally {
      loading = false;
    }
    // A failed retry doesn't download the guide for the old list again.
    if (error == null || !isRetry) unawaited(_loadGuide());
  }

  static final _safeId = RegExp(r'^[A-Za-z0-9_-]{1,40}$');

  /// M3U channel ids are stream URLs, which can contain the provider login.
  /// Replace any id that isn't a short plain token with a stable hash, so the
  /// browser never sees a provider URL (and favourites keep working).
  static Library _opaqueIds(Library lib) {
    if (lib.channels.every((c) => _safeId.hasMatch(c.id))) return lib;
    return Library(
      lib.categories,
      [
        for (final c in lib.channels)
          _safeId.hasMatch(c.id)
              ? c
              : Channel(
                  id: 'h${sha1.convert(utf8.encode(c.id)).toString().substring(0, 20)}',
                  number: c.number,
                  name: c.name,
                  url: c.url,
                  logo: c.logo,
                  categoryId: c.categoryId,
                  epgId: c.epgId,
                ),
      ],
      epgUrl: lib.epgUrl,
    );
  }

  Future<void> _loadGuide({bool isRetry = false}) async {
    final lib = library;
    if (lib == null || guideLoading) return;
    _guideRetry?.cancel();
    if (!isRetry) _guideFails = 0;
    final url = source.guideUrl(lib);
    final ids = {for (final c in lib.channels) if (c.epgId != null) c.epgId!.toLowerCase()};
    if (url == null || ids.isEmpty) return;
    guideLoading = true;
    guideError = null;
    try {
      final (guide, first) =
          await loadGuideAndGames(url, ids).timeout(const Duration(minutes: 10));
      games.remember(first, DateTime.now());
      _guide = guide;
      _onNow = null;
      _guideFails = 0;
      log('guide loaded: ${_guide.length} channels with programmes');
    } catch (e) {
      guideError = redactUrls(describeError(e), '');
      log('guide failed: ${_forLog(guideError!)}');
      _guideRetry = _retryLater(
          'guide', guideRetryDelays, _guideFails++, () => _loadGuide(isRetry: true));
    } finally {
      guideLoading = false;
    }
  }

  List<Programme> cachedProgrammes(Channel c) {
    final full = c.epgId == null ? null : _guide[c.epgId!.toLowerCase()];
    if (full != null && full.isNotEmpty) return full;
    return _short[c.id]?.items ?? const [];
  }

  /// Full-guide data, or the provider's per-channel listing (cached 10 min).
  Future<List<Programme>> programmes(Channel c) async {
    final cached = cachedProgrammes(c);
    if (cached.isNotEmpty) return cached;
    final hit = _short[c.id];
    if (hit != null && DateTime.now().difference(hit.at) < const Duration(minutes: 10)) {
      return hit.items;
    }
    try {
      final items = await source.guideFor(c);
      _short[c.id] = _Cached(DateTime.now(), items);
      return items;
    } catch (_) {
      _short[c.id] = _Cached(DateTime.now(), const []);
      return const [];
    }
  }

  static final teams = Teams();
  final LiveGames games = LiveGames(teams, scores: Scores());
  final OnNow _picker = OnNow();
  (DateTime, bool, OnNowRows)? _onNow;
  Future<void>? _checking;

  /// Games, films and shows on now, most popular first (worked out once a
  /// minute). [vod] tells how popular films and shows are.
  Future<OnNowRows> onNow(VodLibrary? vod) async {
    OnNowRows? kept() {
      final had = _onNow;
      return had != null && had.$2 == (vod != null) && DateTime.now().difference(had.$1).inSeconds < 60
          ? had.$3
          : null;
    }

    if (kept() case final rows?) return rows;
    List<(Channel, Programme)> on(DateTime now) => [
          for (final c in library?.channels ?? const <Channel>[])
            if (c.epgId != null)
              if (_guide[c.epgId!.toLowerCase()]?.where((p) => p.isLiveAt(now)).firstOrNull
                  case final p?)
                (c, p),
        ];
    final asked = DateTime.now();
    await (_checking ??= games.check(on(asked), asked).whenComplete(() => _checking = null));
    // Someone else's question may have been answered meanwhile.
    if (kept() case final rows?) return rows;
    final now = DateTime.now();
    final rows = _picker.pick(on(now), games, vod, now);
    _onNow = (now, vod != null, rows);
    return rows;
  }

  List<ChannelHit> searchChannelsFor(String q) => searchChannels(q, _index);

  List<ProgrammeHit> searchProgrammesFor(String q) => searchProgrammes(
        q,
        [
          for (final e in _index)
            if (cachedProgrammes(e.channel).isNotEmpty) (e.channel, cachedProgrammes(e.channel)),
        ],
        DateTime.now(),
      );

  // ---------------------------------------------------------------- logos

  final Map<String, Future<(List<int>, String)?>> _logoFetches = {};
  final Map<String, DateTime> _logoMisses = {};

  /// Channel logo bytes + content type, fetched through the VPN and cached on disk.
  Future<(List<int>, String)?> logo(Channel c) async {
    final url = c.logo;
    if (url == null) return null;
    final key = sha1.convert(utf8.encode(url)).toString();
    final miss = _logoMisses[key];
    if (miss != null && DateTime.now().difference(miss) < const Duration(hours: 1)) return null;
    final file = File('$cacheDir/logos/$key');
    final typeFile = File('$cacheDir/logos/$key.type');
    if (await file.exists() && await typeFile.exists()) {
      return (await file.readAsBytes(), await typeFile.readAsString());
    }
    return _logoFetches[key] ??= () async {
      try {
        final res = await http
            .get(Uri.parse(url), headers: {'User-Agent': userAgent})
            .timeout(const Duration(seconds: 10));
        final type = res.headers['content-type'] ?? '';
        if (res.statusCode != 200 ||
            !type.startsWith('image/') ||
            res.bodyBytes.isEmpty ||
            res.bodyBytes.length > 2 * 1024 * 1024) {
          _logoMisses[key] = DateTime.now();
          return null;
        }
        await file.parent.create(recursive: true);
        await file.writeAsBytes(res.bodyBytes);
        await typeFile.writeAsString(type);
        return (res.bodyBytes as List<int>, type);
      } catch (_) {
        _logoMisses[key] = DateTime.now();
        return null;
      } finally {
        _logoFetches.remove(key);
      }
    }();
  }
}

/// Confirms traffic leaves through Mullvad (am.i.mullvad.net), every 5 minutes.
class VpnCheck {
  bool ok = false;
  String? exit;
  DateTime? checkedAt;
  String? error;

  Future<void> run() async {
    try {
      final res = await http
          .get(Uri.parse('https://am.i.mullvad.net/json'), headers: {'User-Agent': userAgent})
          .timeout(const Duration(seconds: 15));
      final j = jsonDecode(res.body);
      ok = j is Map && j['mullvad_exit_ip'] == true;
      exit = j is Map ? '${j['mullvad_exit_ip_hostname'] ?? ''}' : null;
      error = ok ? null : 'Traffic is not leaving through Mullvad';
    } catch (e) {
      ok = false;
      exit = null;
      error = 'VPN check failed: ${describeError(e)}';
    }
    checkedAt = DateTime.now();
    log('vpn check: ${ok ? 'mullvad ($exit)' : error}');
  }

  Map<String, dynamic> toJson() => {
        'ok': ok,
        'exit': exit,
        'error': error,
        'checkedAt': checkedAt?.millisecondsSinceEpoch,
      };
}
