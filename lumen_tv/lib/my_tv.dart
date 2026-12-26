import 'dart:convert';

import 'models.dart';
import 'search.dart';
import 'vod/vod_data.dart' show VodTitle;

/// Topics that gather channels from every group they're in.
enum Topic {
  sports('Sports'),
  news('News'),
  movies('Movies'),
  kids('Kids');

  final String name_;
  const Topic(this.name_);

  String get id => '__$name';
}

RegExp _words(String s) => RegExp('\\b(?:$s)\\b', caseSensitive: false);

final _groupWords = {
  Topic.sports: _words(r'sports?|nfl|nba|mlb|nhl|mls|ncaa[a-z]*|soccer|football|futbol|deportes|'
      r'ufc|mma|boxing|wrestling|wwe|racing|motorsports?|golf|tennis|cricket|rugby|ppv|espn\+?'),
  Topic.news: _words(r'news|noticias|weather'),
  Topic.movies: _words(r'movies?|cinema|films?|peliculas'),
  Topic.kids: _words(r'kids?|children|cartoons?|family|infantil'),
};

final _channelWords = {
  Topic.sports: _words(r'sports?|espn[a-z0-9]*|fs[12]|nfl|nba|mlb|nhl|golf channel|tennis channel|'
      r'(?:sec|acc|big ten|btn) ?network|bein|tnt sports|dazn|tudn'),
  Topic.news:
      _words(r'news|cnn|hln|msnbc|cnbc|newsmax|c-?span\d?|weather channel|bloomberg|newsnation'),
  Topic.movies: _words(r'movies?|hbo\w*|showtime|starz\w*|cinemax|tcm|amc|fxm|epix|mgm\+?|cinema'),
  Topic.kids:
      _words(r'disney\w*|nick\w*|cartoon network|boomerang|pbs kids|kids|baby ?tv|universal kids'),
};

final _divider = RegExp(r'^\s*[#=*\-_|~•▬]{2,}');

/// The region in front of a group's name ("US| SPORTS" -> "us"), or ''.
String regionOf(String group) =>
    RegExp(r'^\W*([A-Za-z]{2,4})\s*[|:\-\])•]').firstMatch(group)?.group(1)?.toLowerCase() ?? '';

/// Sorts a library's channels into topics. [liked] (favourite and recently
/// watched channels, and pinned groups) decides which come first: the same
/// group, then the same region. A topic that is just one existing group is
/// left out, since that group already does the job.
Map<Topic, List<Channel>> topicsOf(Library lib,
    {Set<String> likedChannels = const {}, Set<String> pinnedGroups = const {}}) {
  final names = {for (final c in lib.categories) c.id: c.name};
  final group = <String, int>{for (final g in pinnedGroups) g: 3};
  for (final c in lib.channels) {
    if (likedChannels.contains(c.id)) group[c.categoryId] = (group[c.categoryId] ?? 0) + 3;
  }
  final region = <String, int>{};
  group.forEach((g, n) {
    final r = regionOf(names[g] ?? '');
    if (r.isNotEmpty) region[r] = (region[r] ?? 0) + n;
  });
  int score(Channel c) =>
      (likedChannels.contains(c.id) ? 1000000 : 0) +
      (group[c.categoryId] ?? 0) * 1000 +
      (region[regionOf(names[c.categoryId] ?? '')] ?? 0);

  final topicOfGroup = <String, Topic?>{
    for (final c in lib.categories)
      c.id: Topic.values.where((t) => _groupWords[t]!.hasMatch(c.name)).firstOrNull,
  };
  final out = <Topic, List<Channel>>{};
  for (final c in lib.channels) {
    if (_divider.hasMatch(c.name)) continue; // "##### SPORTS #####" rows
    final t = topicOfGroup[c.categoryId] ??
        Topic.values.where((t) => _channelWords[t]!.hasMatch(c.name)).firstOrNull;
    if (t != null) (out[t] ??= []).add(c);
  }
  out.removeWhere((_, l) => l.map((c) => c.categoryId).toSet().length < 2);
  for (final l in out.values) {
    final at = {for (var i = 0; i < l.length; i++) l[i].id: (score(l[i]), i)};
    l.sort((a, b) {
      final (sa, ia) = at[a.id]!;
      final (sb, ib) = at[b.id]!;
      return sa != sb ? sb.compareTo(sa) : ia.compareTo(ib);
    });
  }
  return out;
}

final _quality = RegExp(r'\b(?:u?hd|fhd|sd|4k|8k|hevc|h ?26[45]|raw|1080p?|720p?)\b');

/// Channels to suggest on Home, best first: ones showing a followed show
/// ([showing]), a few watched lately, then a mix taken in turn from the groups
/// of the favourite, recent and pinned ones, and the [topics]. Favourites are
/// left out (they have their own row), and so are channels without listings
/// and other versions (HD, 4K) of one already there.
List<Channel> suggestChannels(Library lib, Map<Topic, List<Channel>> topics,
    {List<String> favourites = const [],
    List<String> recent = const [],
    List<Channel> showing = const [],
    List<String> pinnedGroups = const [],
    int limit = 60}) {
  final byId = {for (final c in lib.channels) c.id: c};
  String same(Channel c) => coreName(c.name).replaceAll(_quality, ' ').split(' ').join();
  final out = <Channel>[];
  final had = {
    for (final id in favourites)
      if (byId[id] case final c?) same(c)
  };
  bool add(Channel c) {
    if (c.epgId == null || _divider.hasMatch(c.name) || !had.add(same(c))) return false;
    out.add(c);
    return true;
  }

  showing.forEach(add);
  var lately = 0;
  for (final id in recent) {
    if (lately == 5) break;
    if (byId[id] case final c? when add(c)) lately++;
  }

  final liked = <String, int>{for (final g in pinnedGroups) g: 2};
  for (final id in [...favourites, ...recent]) {
    if (byId[id] case final c?) liked[c.categoryId] = (liked[c.categoryId] ?? 0) + 1;
  }
  final inGroup = <String, List<Channel>>{};
  for (final c in lib.channels) {
    if (liked.containsKey(c.categoryId)) (inGroup[c.categoryId] ??= []).add(c);
  }
  final groups = inGroup.keys.toList()..sort((a, b) => liked[b]!.compareTo(liked[a]!));
  final pools = [
    for (final g in groups.take(6)) inGroup[g]!.iterator,
    for (final l in topics.values) l.iterator,
  ];
  if (pools.isEmpty) pools.add(lib.channels.iterator);
  while (pools.isNotEmpty && out.length < limit) {
    pools.removeWhere((p) {
      while (p.moveNext()) {
        if (add(p.current)) return false;
      }
      return true;
    });
  }
  return out.take(limit).toList();
}

// ------------------------------------------------------------------- shows

/// What makes two listings the same show: the title without "(New)", "LIVE:",
/// episode numbers, punctuation or capitals.
String showKey(String title) => title
    .toLowerCase()
    .replaceAll(RegExp(r'[ᴬ-ᵡᶦⁿ⁰-⁹ˡʳˢ]+'), ' ') // small raised letters (NEW, LIVE)
    .replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ' ')
    .replaceAll(RegExp(r'\bs\d{1,3}\s*e\d{1,4}\b.*'), ' ')
    .replaceAll(RegExp(r'^\s*(?:new|live)\s*:'), ' ')
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .trim();

final _match = RegExp(r'(?:^|\s)(?:at|vs?\.?|@)\s', caseSensitive: false);

/// The show a listing belongs to: its title, without the match for sports
/// ("NFL Football: Bears at Packers" is NFL Football). Other names after a
/// colon are shows of their own ("Law & Order: SVU").
String showOf(String title) {
  final colon = title.indexOf(': ');
  return colon > 0 && _match.hasMatch(title.substring(colon + 2))
      ? title.substring(0, colon)
      : title;
}

/// Whether a listing called [title] is the show [show].
bool isShow(String show, String title) {
  final k = showKey(show);
  return k.isNotEmpty && (showKey(title) == k || showKey(showOf(title)) == k);
}

// ------------------------------------------------------------ 24/7 channels

final _nonStop = RegExp(r'(?<!\d)24\s*[/x\-]\s*7(?!\d)', caseSensitive: false);
final _nonStopTail = RegExp(
    r'\s*(?:\|\s*(?:u?hd|fhd|sd|4k)|\bs\d{1,2}\s*-\s*s?\d{1,2}|\bseasons?(?:\s*\d+)?)\s*$',
    caseSensitive: false);
final _yearInBrackets = RegExp(r'\(((?:19|20)\d\d)\)');
final _yearAtEnd = RegExp(r'\s((?:19|20)\d\d)\s*$');
final _countryAtEnd = RegExp(r'\s(?:us|uk)\s*$', caseSensitive: false);

const _plain = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ä': 'a', 'ã': 'a', 'å': 'a', 'ç': 'c', 'è': 'e', //
  'é': 'e', 'ê': 'e', 'ë': 'e', 'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ñ': 'n',
  'ò': 'o', 'ó': 'o', 'ô': 'o', 'ö': 'o', 'õ': 'o', 'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u',
};

/// [showKey], but forgiving about how channel names are typed: "Hells Kitchen"
/// is "Hell's Kitchen", "Magnum PI" is "Magnum P.I.", "Will & Grace" is
/// "Will and Grace", "Jamie Foxx Show" is "The Jamie Foxx Show".
String _looseKey(String title) {
  final k = showKey(title.replaceAll(RegExp("['’‘`]"), '').replaceAll('&', ' and '))
      .replaceFirst(RegExp(r'^the (?=.)'), '')
      .replaceAll(' ', '');
  return k.split('').map((c) => _plain[c] ?? c).join();
}

/// Channels that play one show (or one series of films) around the clock.
/// They have no listings, so they're known by name, and by "24/7" in the name
/// of the channel or its group.
class NonStopChannels {
  final Map<String, List<({Channel channel, int? year, bool films, bool country})>> _byKey = {};

  /// What each channel plays, by channel id.
  final Map<String, String> _shows = {};

  /// The show [c] plays around the clock, or null.
  String? showOn(Channel c) => _shows[c.id];

  NonStopChannels(Library lib) {
    final groups = {for (final c in lib.categories) c.id: c.name};
    for (final c in lib.channels) {
      final group = groups[c.categoryId] ?? '';
      if (!_nonStop.hasMatch(c.name) && !_nonStop.hasMatch(group)) continue;
      final g = group.toLowerCase();
      // Channels named after a kind of film or an actor aren't a title.
      if (g.contains('categor') || g.contains('actor')) continue;
      final films = g.contains('movie') || g.contains('christmas');
      var name = c.name
          .replaceAll(_nonStop, ' ')
          .trim()
          .replaceFirst(RegExp(r'^[^\p{L}\p{N}]+', unicode: true), '');
      while (_nonStopTail.hasMatch(name)) {
        name = name.replaceFirst(_nonStopTail, '');
      }
      final year = int.tryParse(_yearInBrackets.firstMatch(name)?.group(1) ?? '');
      void add(String name, int? year, {bool country = false}) {
        final k = _looseKey(name);
        if (k.isEmpty) return;
        final l = _byKey[k] ??= [];
        if (l.every((e) => e.channel.id != c.id))
          l.add((channel: c, year: year, films: films, country: country));
      }

      add(name, year);
      _shows[c.id] = name
          .replaceAll(RegExp(r'\([^)]*\)'), ' ')
          .replaceFirst(_yearAtEnd, '')
          .replaceFirst(_countryAtEnd, '')
          .trim();
      // The end can be part of the title ("Sealab 2021", "This Is Us") or say
      // which version it is ("Ironside 1967", "Top Gear US"): either will do.
      if (_yearAtEnd.firstMatch(name) case final m?) {
        add(name.substring(0, m.start), int.parse(m.group(1)!));
      }
      if (_countryAtEnd.firstMatch(name) case final m?)
        add(name.substring(0, m.start), year, country: true);
    }
  }

  /// The channels for [title]. [year] tells remakes apart when the channel
  /// says which it plays. [movie]: true for a film, false for a series, null
  /// when it isn't known.
  List<Channel> of(String title, {String? year, bool? movie}) {
    final y = int.tryParse(year ?? '');
    final found = [
      for (final e in _byKey[_looseKey(title)] ?? const [])
        if ((movie == null || movie == e.films) &&
            (y == null || e.year == null || (e.year! - y).abs() <= 1))
          e
    ];
    // The one that names this year, then the plain name, then "… UK".
    return [
      for (final e in found)
        if (y != null && e.year != null) e.channel,
      for (final e in found)
        if ((y == null || e.year == null) && !e.country) e.channel,
      for (final e in found)
        if ((y == null || e.year == null) && e.country) e.channel,
    ];
  }
}

/// One search result: a show or film with the channels it's on, and its
/// on-demand page if there is one.
class ShowHit {
  final String title;
  final VodTitle? vod;
  final List<Airing> airings = [];

  /// Channels playing it around the clock.
  List<Channel> nonStop = const [];
  ShowHit(this.title, this.vod);

  bool isOnAt(DateTime t) => nonStop.isNotEmpty || liveAt(t) != null;
  Airing? liveAt(DateTime t) => airings.where((a) => a.programme.isLiveAt(t)).firstOrNull;
}

/// Puts guide matches and on-demand titles together, so each show is listed
/// once. The show that was typed comes first, then ones starting with it.
List<ShowHit> mergeShows(String query, List<Airing> programmes, List<VodTitle> titles, DateTime now,
    [NonStopChannels? nonStop]) {
  final hits = [for (final t in titles) ShowHit(t.title, t)];
  final byKey = <String, List<ShowHit>>{};
  for (final h in hits) {
    (byKey[showKey(h.title)] ??= []).add(h);
  }
  for (final a in programmes) {
    final name = showOf(a.programme.title);
    final k = showKey(name);
    if (k.isEmpty) continue;
    final same = byKey[k] ??= [];
    if (same.isEmpty) {
      final h = ShowHit(name, null);
      same.add(h);
      hits.add(h);
    }
    // A film and a series can share a name: long showings are the film.
    final long = a.programme.end.difference(a.programme.start).inMinutes >= 75;
    (same.where((h) => h.vod?.isSeries == !long).firstOrNull ?? same.first).airings.add(a);
  }
  if (nonStop != null) {
    for (final h in hits) {
      h.nonStop =
          nonStop.of(h.title, year: h.vod?.year, movie: h.vod == null ? null : !h.vod!.isSeries);
    }
  }
  final q = showKey(query);
  int score(ShowHit h) {
    final k = showKey(h.title);
    return (k == q ? 100 : (k.startsWith(q) ? 50 : 0)) +
        (h.isOnAt(now) ? 10 : 0) +
        (h.vod != null ? 5 : 0);
  }

  final at = {for (final (i, h) in hits.indexed) h: (score(h), i)};
  return hits
    ..sort((a, b) {
      final (sa, ia) = at[a]!;
      final (sb, ib) = at[b]!;
      return sa != sb ? sb.compareTo(sa) : ia.compareTo(ib);
    });
}

/// Lists on the server hold plain ids, so titles are packed into one.
String packTitle(String title, {int maxBytes = 140}) {
  final kept = StringBuffer();
  var n = 0;
  for (final r in title.trim().runes) {
    final ch = String.fromCharCode(r);
    n += utf8.encode(ch).length;
    if (n > maxBytes) break;
    kept.write(ch);
  }
  return base64Url.encode(utf8.encode('$kept')).replaceAll('=', '');
}

String? unpackTitle(String id) {
  try {
    return utf8.decode(base64Url.decode(base64Url.normalize(id)));
  } catch (_) {
    return null;
  }
}

/// One showing of a programme on a channel.
class Airing {
  final Channel channel;
  final Programme programme;
  const Airing(this.channel, this.programme);
}

/// The showings of one show, soonest first: when several channels show it at
/// the same time, only the one the viewer most likely wants ([rank]: higher
/// is better).
List<Airing> pickAirings(Iterable<Airing> all, DateTime now, int Function(Channel) rank) {
  final best = <int, Airing>{};
  for (final a in all) {
    if (!a.programme.end.isAfter(now)) continue;
    final slot = a.programme.start.millisecondsSinceEpoch ~/ 60000;
    final had = best[slot];
    if (had == null || rank(a.channel) > rank(had.channel)) best[slot] = a;
  }
  return best.values.toList()..sort((a, b) => a.programme.start.compareTo(b.programme.start));
}

/// A followed show on My Shows: what it's on now, or next.
class ShowCard {
  /// The show, as it was followed.
  final String show;

  /// The showing (null for a channel that plays it around the clock, and when
  /// it isn't on in the next 24 hours).
  final Programme? programme;

  /// Null when it isn't on.
  final Channel? channel;
  const ShowCard(this.show, [this.channel, this.programme]);

  String get title => programme?.title ?? show;
  String get id => '$show|${showKey(title)}';
}

/// Sorts followed [shows] into on now, coming up (soonest first) and not on
/// soon. A show is only in one of them, once; only different matches of a
/// sport get a card each.
({List<ShowCard> now, List<ShowCard> next, List<ShowCard> idle}) showCards(
    List<String> shows, Map<String, List<Airing>> airings, DateTime at,
    {List<Channel> Function(String show)? nonStop}) {
  final now = <ShowCard>[], next = <ShowCard>[], idle = <ShowCard>[];
  for (final s in shows) {
    final had = <String>{};
    final l = [
      for (final a in airings[s] ?? const <Airing>[])
        if (a.programme.end.isAfter(at)) a
    ];
    for (final a in l) {
      if (!a.programme.isLiveAt(at) || !had.add(showKey(a.programme.title))) continue;
      now.add(ShowCard(s, a.channel, a.programme));
    }
    final always = had.isEmpty ? nonStop?.call(s).firstOrNull : null;
    if (always != null) {
      now.add(ShowCard(s, always));
      had.add(showKey(s));
    }
    for (final a in l) {
      if (a.programme.isLiveAt(at) || !had.add(showKey(a.programme.title))) continue;
      next.add(ShowCard(s, a.channel, a.programme));
    }
    if (had.isEmpty) idle.add(ShowCard(s));
  }
  next.sort((a, b) => a.programme!.start.compareTo(b.programme!.start));
  return (now: now, next: next, idle: idle);
}

/// "Tell me when this starts."
class Reminder {
  final DateTime start;
  final String channelId;
  final String title;
  const Reminder(this.start, this.channelId, this.title);

  String get id => '${start.millisecondsSinceEpoch}:$channelId:${packTitle(title, maxBytes: 90)}';

  static Reminder? parse(String id) {
    final a = id.indexOf(':'), z = id.lastIndexOf(':');
    if (a <= 0 || z <= a) return null;
    final ms = int.tryParse(id.substring(0, a));
    final title = unpackTitle(id.substring(z + 1));
    if (ms == null || title == null) return null;
    return Reminder(DateTime.fromMillisecondsSinceEpoch(ms), id.substring(a + 1, z), title);
  }

  /// Shown from a minute before the start until ten minutes in.
  bool dueAt(DateTime t) => !t.isBefore(start.subtract(const Duration(minutes: 1))) && !isOverAt(t);
  bool isOverAt(DateTime t) => t.isAfter(start.add(const Duration(minutes: 10)));
}
