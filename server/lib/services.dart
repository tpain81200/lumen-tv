import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:lumen_core/now/pictures.dart';
import 'package:lumen_core/now/tmdb.dart';
import 'package:lumen_core/sources/net.dart';
import 'package:lumen_core/sources/xtream.dart';

import 'catalog.dart';
import 'config.dart';
import 'prefs.dart';
import 'streams.dart';
import 'vod.dart';

/// The IPTV services set up on this server, and which one everyone is watching.
/// Each service has its own channel list, guide, favourites and pinned groups.
/// The choice is shared by every device and survives restarts.
///
/// Services come from .env (fixed) and from the app ("Add a service"); the
/// added ones, logins included, are kept in the data folder, which only the
/// server can read.
class Services {
  static const maxCustom = 20;

  final List<SourceConfig> _env;
  final List<SourceConfig> _custom = [];
  final String cacheDir;
  final String dataDir;
  final StreamManager streams;
  final Map<String, Catalog> _catalogs = {};
  final Map<String, PrefsStore> _prefs = {};
  final Map<String, VodCatalog> _vod = {};
  final Map<String, ProgressStore> _progress = {};

  /// Popularity from TMDB, shared by every service (null: no key set).
  final Tmdb? tmdb;

  /// Posters and pictures for movies and series (all services).
  late final ImageStore images = ImageStore('$cacheDir/vodimg');

  /// Pictures for what's on live TV (all services).
  late final Pictures pictures = Pictures.inFile(
      tmdb: tmdb,
      teams: Catalog.teams,
      cache: File('$cacheDir/pictures.json'));
  late String activeId;

  Services(List<SourceConfig> configs,
      {required this.cacheDir, required this.dataDir, required this.streams, String? tmdbKey})
      : _env = List.of(configs),
        tmdb = tmdbKey == null ? null : Tmdb(tmdbKey) {
    activeId = _env.first.id;
  }

  List<SourceConfig> get configs => [..._env, ..._custom];

  File get _activeFile => File('$dataDir/active-service.json');
  File get _customFile => File('$dataDir/services.json');

  SourceConfig get activeConfig => configs.firstWhere((c) => c.id == activeId);

  Catalog get catalog {
    final id = activeId;
    return _catalogs.putIfAbsent(
        id,
        () => Catalog(sourceFromConfig(activeConfig),
            cacheDir: cacheDir, retryWhile: () => activeId == id));
  }

  PrefsStore get prefs => _prefs[activeId]!;

  /// Movies and series of the active service (Xtream logins only).
  VodCatalog? get vod {
    final src = catalog.source;
    if (src is! XtreamSource) return null;
    return _vod.putIfAbsent(activeId, () => VodCatalog(src, images, tmdb: tmdb));
  }

  /// Writes any unsaved watch progress (on shutdown).
  Future<void> flush() async {
    for (final p in _progress.values) {
      await p.flush();
    }
  }

  /// Where each movie and episode was left off, for the active service.
  Future<ProgressStore> progress() async {
    final id = activeId;
    final hit = _progress[id];
    if (hit != null) return hit;
    final p = ProgressStore(dataDir, id);
    await p.load();
    return _progress[id] ??= p;
  }

  Future<void> load() async {
    try {
      final j = jsonDecode(await _customFile.readAsString());
      if (j is List) {
        for (final e in j) {
          final c = SourceConfig.fromJson(e);
          if (c != null && !configs.any((x) => x.id == c.id)) _custom.add(c);
        }
      }
    } catch (_) {}
    try {
      final j = jsonDecode(await _activeFile.readAsString());
      final id = j is Map ? '${j['id']}' : '';
      if (configs.any((c) => c.id == id)) activeId = id;
    } catch (_) {}
    await _loadPrefs();
  }

  Future<void> _loadPrefs() async {
    if (_prefs.containsKey(activeId)) return;
    // The first service set up before switching existed keeps the old file.
    final name = activeId == 'main' ? 'prefs.json' : 'prefs-$activeId.json';
    final p = PrefsStore(dataDir, fileName: name);
    await p.load();
    _prefs[activeId] = p;
  }

  List<Map<String, Object>> get list => [
        for (final c in configs) {'id': c.id, 'name': c.name, if (c.custom) 'custom': true},
      ];

  /// Switches everyone to service [id]: stops the current stream and loads
  /// that service's channels (if not loaded yet). Returns false for an unknown id.
  Future<bool> switchTo(String id) async {
    if (!configs.any((c) => c.id == id)) return false;
    if (id == activeId) return true;
    await streams.stopAll();
    activeId = id;
    await _loadPrefs();
    log('service switched to ${activeConfig.name}');
    await _writeJson(_activeFile, {'id': id});
    final c = catalog;
    // Retries stop while another service is watched, so pick up a failed load here.
    if ((c.library == null || c.error != null || c.guideError != null) && !c.loading) {
      unawaited(c.refresh());
    }
    return true;
  }

  /// Checks that a new service's channel list loads, then saves it.
  /// Returns (the new id, null) or (null, a message to show).
  Future<(String?, String?)> add({
    required String name,
    String? playlistUrl,
    String? epgUrl,
    String? xtreamServer,
    String? xtreamUser,
    String? xtreamPass,
  }) async {
    String? clean(String? s) => (s == null || s.trim().isEmpty) ? null : s.trim();
    name = name.trim();
    playlistUrl = clean(playlistUrl);
    epgUrl = clean(epgUrl);
    xtreamServer = clean(xtreamServer);
    xtreamUser = clean(xtreamUser);
    xtreamPass = clean(xtreamPass);

    if (name.isEmpty || name.length > 40) return (null, 'Give the service a name (up to 40 letters).');
    if (configs.any((c) => c.name.toLowerCase() == name.toLowerCase())) {
      return (null, 'There is already a service called $name.');
    }
    if (_custom.length >= maxCustom) return (null, 'You can add up to $maxCustom services.');
    bool webAddress(String s) {
      final u = Uri.tryParse(s.contains('://') ? s : 'http://$s');
      return u != null && (u.scheme == 'http' || u.scheme == 'https') && u.host.isNotEmpty;
    }

    for (final v in [playlistUrl, epgUrl, xtreamServer, xtreamUser, xtreamPass]) {
      if (v != null && v.length > 2000) return (null, 'One of the fields is too long.');
    }
    if (playlistUrl != null) {
      if (!webAddress(playlistUrl) || !playlistUrl.contains('://')) {
        return (null, 'The playlist link should start with http:// or https://.');
      }
      xtreamServer = xtreamUser = xtreamPass = null;
    } else {
      if (xtreamServer == null || xtreamUser == null || xtreamPass == null) {
        return (null, 'Fill in the server address, username and password.');
      }
      if (!webAddress(xtreamServer)) return (null, 'The server address doesn\'t look right.');
    }
    if (epgUrl != null && (!webAddress(epgUrl) || !epgUrl.contains('://'))) {
      return (null, 'The guide link should start with http:// or https://.');
    }

    final r = Random.secure();
    final id = 'u${List.generate(4, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
    final c = SourceConfig(
      id: id,
      name: name,
      playlistUrl: playlistUrl,
      epgUrl: epgUrl,
      xtreamServer: xtreamServer,
      xtreamUser: xtreamUser,
      xtreamPass: xtreamPass,
      custom: true,
    );

    // Try it (through the VPN, like everything else) before saving.
    final cat = Catalog(sourceFromConfig(c), cacheDir: cacheDir);
    try {
      await cat.refresh().timeout(const Duration(seconds: 90));
    } on TimeoutException {
      return (null, 'The service took too long to answer.');
    }
    if (cat.library == null || cat.library!.channels.isEmpty) {
      final why = cat.error ?? 'It has no live channels.';
      log('adding service $name failed: $why');
      return (null, 'Could not load that service: $why');
    }
    _custom.add(c);
    _catalogs[id] = cat..retryWhile = () => activeId == id;
    await _saveCustom();
    log('service added: $name (${cat.library!.channels.length} channels)');
    return (id, null);
  }

  /// Removes a service added from the app (not one from .env).
  Future<String?> remove(String id) async {
    final i = _custom.indexWhere((c) => c.id == id);
    if (i < 0) {
      return configs.any((c) => c.id == id)
          ? 'That service is set up on the server itself and can\'t be removed here.'
          : 'Unknown service.';
    }
    if (activeId == id) await switchTo(_env.first.id);
    final c = _custom.removeAt(i);
    _catalogs.remove(id);
    _prefs.remove(id);
    _vod.remove(id);
    _progress.remove(id);
    await _saveCustom();
    for (final f in ['prefs-$id.json', 'progress-$id.json']) {
      try {
        await File('$dataDir/$f').delete();
      } catch (_) {}
    }
    log('service removed: ${c.name}');
    return null;
  }

  Future<void> _saveCustom() =>
      _writeJson(_customFile, [for (final c in _custom) c.toJson()], private: true);

  static Future<void> _writeJson(File f, Object data, {bool private = false}) async {
    try {
      await f.parent.create(recursive: true);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(data), flush: true);
      if (private) {
        try {
          await Process.run('chmod', ['600', tmp.path]);
        } catch (_) {} // the data folder itself is private already
      }
      await tmp.rename(f.path);
    } catch (e) {
      log('could not save ${f.path}: ${describeError(e)}');
    }
  }
}
