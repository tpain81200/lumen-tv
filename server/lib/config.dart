import 'dart:io';

/// One IPTV service: an M3U playlist (+ optional guide) or an Xtream login.
class SourceConfig {
  final String id;
  final String name;
  final String? playlistUrl;
  final String? epgUrl;
  final String? xtreamServer;
  final String? xtreamUser;
  final String? xtreamPass;

  /// Added from the app (saved in the data folder) rather than in .env;
  /// only these can be removed from the app.
  final bool custom;

  const SourceConfig({
    required this.id,
    required this.name,
    this.playlistUrl,
    this.epgUrl,
    this.xtreamServer,
    this.xtreamUser,
    this.xtreamPass,
    this.custom = false,
  });

  bool get valid =>
      playlistUrl != null || (xtreamServer != null && xtreamUser != null && xtreamPass != null);

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (playlistUrl != null) 'playlistUrl': playlistUrl,
        if (epgUrl != null) 'epgUrl': epgUrl,
        if (xtreamServer != null) 'xtreamServer': xtreamServer,
        if (xtreamUser != null) 'xtreamUser': xtreamUser,
        if (xtreamPass != null) 'xtreamPass': xtreamPass,
      };

  static SourceConfig? fromJson(Object? j) {
    if (j is! Map) return null;
    String? s(String k) {
      final v = j[k];
      return v is String && v.trim().isNotEmpty ? v.trim() : null;
    }

    final id = s('id'), name = s('name');
    if (id == null || name == null) return null;
    final c = SourceConfig(
      id: id,
      name: name,
      playlistUrl: s('playlistUrl'),
      epgUrl: s('epgUrl'),
      xtreamServer: s('xtreamServer'),
      xtreamUser: s('xtreamUser'),
      xtreamPass: s('xtreamPass'),
      custom: true,
    );
    return c.valid ? c : null;
  }
}

/// Settings from environment variables (see .env.example).
class Config {
  /// The services to choose between. LUMEN_SOURCE_<n>_NAME plus
  /// LUMEN_SOURCE_<n>_PLAYLIST_URL (and optional _EPG_URL), or
  /// LUMEN_SOURCE_<n>_XTREAM_SERVER/_USERNAME/_PASSWORD, for n = 1..20.
  /// The older single-service LUMEN_PLAYLIST_URL / LUMEN_XTREAM_* still work.
  final List<SourceConfig> sources;
  final String? playlistUrl;
  final String? epgUrl;
  final String? xtreamServer;
  final String? xtreamUser;
  final String? xtreamPass;
  final String appUser;
  final String appPassword;
  final String sessionSecret;
  final int port;
  final String webDir;
  final String hlsDir;
  final String cacheDir;
  final String dataDir;
  final Duration refreshEvery;
  final bool requireMullvad;
  final String ffmpeg;

  /// TMDB key for popularity (optional): see tmdb.dart.
  final String? tmdbKey;

  Config({
    this.sources = const [],
    this.playlistUrl,
    this.epgUrl,
    this.xtreamServer,
    this.xtreamUser,
    this.xtreamPass,
    required this.appUser,
    required this.appPassword,
    required this.sessionSecret,
    this.port = 8097,
    this.webDir = '/app/web',
    this.hlsDir = '/tmp/lumen-hls',
    this.cacheDir = '/tmp/lumen-cache',
    this.dataDir = '/data',
    this.refreshEvery = const Duration(hours: 6),
    this.requireMullvad = true,
    this.ffmpeg = 'ffmpeg',
    this.tmdbKey,
  });

  factory Config.fromEnvironment([Map<String, String>? env]) {
    final e = env ?? Platform.environment;
    String? opt(String k) {
      final v = e[k]?.trim();
      return (v == null || v.isEmpty) ? null : v;
    }

    String req(String k) =>
        opt(k) ?? (throw StateError('Missing required setting $k (see .env.example)'));

    final sources = <SourceConfig>[];
    for (var n = 1; n <= 20; n++) {
      String? o(String k) => opt('LUMEN_SOURCE_${n}_$k');
      final sc = SourceConfig(
        id: 's$n',
        name: o('NAME') ?? 'Service $n',
        playlistUrl: o('PLAYLIST_URL'),
        epgUrl: o('EPG_URL'),
        xtreamServer: o('XTREAM_SERVER'),
        xtreamUser: o('XTREAM_USERNAME'),
        xtreamPass: o('XTREAM_PASSWORD'),
      );
      if (sc.valid) sources.add(sc);
    }
    final legacy = SourceConfig(
      id: 'main',
      name: opt('LUMEN_SOURCE_NAME') ?? 'Main',
      playlistUrl: opt('LUMEN_PLAYLIST_URL'),
      epgUrl: opt('LUMEN_EPG_URL'),
      xtreamServer: opt('LUMEN_XTREAM_SERVER'),
      xtreamUser: opt('LUMEN_XTREAM_USERNAME'),
      xtreamPass: opt('LUMEN_XTREAM_PASSWORD'),
    );
    if (legacy.valid) sources.insert(0, legacy);

    final cfg = Config(
      sources: sources,
      playlistUrl: opt('LUMEN_PLAYLIST_URL'),
      epgUrl: opt('LUMEN_EPG_URL'),
      xtreamServer: opt('LUMEN_XTREAM_SERVER'),
      xtreamUser: opt('LUMEN_XTREAM_USERNAME'),
      xtreamPass: opt('LUMEN_XTREAM_PASSWORD'),
      appUser: req('LUMEN_APP_USER'),
      appPassword: req('LUMEN_APP_PASSWORD'),
      sessionSecret: req('LUMEN_SESSION_SECRET'),
      port: int.tryParse(opt('LUMEN_PORT') ?? '') ?? 8097,
      webDir: opt('LUMEN_WEB_DIR') ?? '/app/web',
      hlsDir: opt('LUMEN_HLS_DIR') ?? '/tmp/lumen-hls',
      cacheDir: opt('LUMEN_CACHE_DIR') ?? '/tmp/lumen-cache',
      dataDir: opt('LUMEN_DATA_DIR') ?? '/data',
      refreshEvery: Duration(hours: int.tryParse(opt('LUMEN_REFRESH_HOURS') ?? '') ?? 6),
      requireMullvad: (opt('LUMEN_REQUIRE_MULLVAD') ?? 'true').toLowerCase() != 'false',
      ffmpeg: opt('LUMEN_FFMPEG') ?? 'ffmpeg',
      tmdbKey: opt('LUMEN_TMDB_KEY'),
    );
    if (cfg.sources.isEmpty) {
      throw StateError('Set LUMEN_SOURCE_1_PLAYLIST_URL, or all of LUMEN_SOURCE_1_XTREAM_SERVER, '
          '_XTREAM_USERNAME and _XTREAM_PASSWORD (see .env.example)');
    }
    if (cfg.appPassword.length < 8) {
      throw StateError('LUMEN_APP_PASSWORD must be at least 8 characters');
    }
    if (cfg.sessionSecret.length < 32) {
      throw StateError('LUMEN_SESSION_SECRET must be at least 32 characters');
    }
    return cfg;
  }
}
