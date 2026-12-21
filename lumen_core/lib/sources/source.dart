import '../models.dart';
import 'm3u.dart';
import 'xtream.dart';

abstract class PlaylistSource {
  /// Short human label, e.g. the server host.
  String get label;

  Map<String, dynamic> toJson();

  Future<Library> load();

  /// Full XMLTV guide for the whole playlist, if there is one.
  String? guideUrl(Library lib);

  /// Programmes for one channel straight from the provider (fallback when the
  /// full guide has nothing for it), sorted by start time. May be empty.
  Future<List<Programme>> guideFor(Channel channel);

  static PlaylistSource fromJson(Map<String, dynamic> j) {
    switch (j['type']) {
      case 'xtream':
        return XtreamSource(
          server: j['server'] as String,
          username: j['username'] as String,
          password: j['password'] as String,
          ext: (j['ext'] as String?) ?? 'ts',
        );
      case 'm3u':
        return M3uSource(j['url'] as String, epgUrl: j['epg'] as String?);
    }
    throw ArgumentError('Unknown source type ${j['type']}');
  }

  /// A playlist URL. Xtream-style `get.php?username=..&password=..` links are
  /// recognised and loaded through the Xtream API, which is much faster than
  /// downloading the full M3U and gives per-channel EPG.
  static PlaylistSource fromUrl(String url, {String? epgUrl}) =>
      XtreamSource.tryParse(url) ?? M3uSource(url.trim(), epgUrl: epgUrl);
}
