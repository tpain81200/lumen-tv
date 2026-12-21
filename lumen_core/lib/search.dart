import 'models.dart';

// "Smart" matching for channel and programme search:
// - ignores case, punctuation, bracketed tags and quality noise (HD, FHD, 4K…)
// - ignores country/provider prefixes like "US|", "UK :" when ranking
// - every query word must match (word-start prefix, substring, or one typo)
// - a channel number finds that channel; a group name finds its channels

final _bracketRe = RegExp(r'[\[\(\{][^\]\)\}]*[\]\)\}]');
final _prefixRe = RegExp(r'^\s*[a-z]{2,3}\s*[|:]\s*');
final _nonWord = RegExp(r'[^a-z0-9+]+');
const _noise = {
  'hd',
  'fhd',
  'uhd',
  'sd',
  'hq',
  '4k',
  '8k',
  'hevc',
  'h265',
  'h264',
  'raw',
  'backup',
  'vip',
  '1080p',
  '720p',
  '2160p',
  '50fps',
  '60fps',
  'multi',
  'live',
};

List<String> searchTokens(String s) {
  final t = s.toLowerCase().replaceAll(_bracketRe, ' ').replaceAll(_nonWord, ' ');
  return [
    for (final w in t.split(' '))
      if (w.isNotEmpty && !_noise.contains(w)) w
  ];
}

/// Name with any leading "US|"/"UK:" style prefix removed, normalised.
String coreName(String name) =>
    searchTokens(name.toLowerCase().replaceFirst(_prefixRe, '')).join(' ');

bool _withinOneEdit(String a, String b) {
  if ((a.length - b.length).abs() > 1) return false;
  var i = 0, j = 0, edits = 0;
  while (i < a.length && j < b.length) {
    if (a[i] == b[j]) {
      i++;
      j++;
      continue;
    }
    if (++edits > 1) return false;
    if (a.length > b.length) {
      i++;
    } else if (b.length > a.length) {
      j++;
    } else {
      i++;
      j++;
    }
  }
  return edits + (a.length - i) + (b.length - j) <= 1;
}

/// How well [query] tokens match [target] tokens: 3 all word-prefix,
/// 2 all substring, 1 all within one typo, 0 no match.
int matchLevel(List<String> query, List<String> target) {
  if (query.isEmpty || target.isEmpty) return 0;
  final joined = target.join(' ');
  var level = 3;
  for (final q in query) {
    if (target.any((t) => t.startsWith(q))) continue;
    if (joined.contains(q)) {
      level = level < 2 ? level : 2;
      continue;
    }
    final fuzzy = q.length >= 4 &&
        target.any((t) =>
            _withinOneEdit(q, t) ||
            (t.length > q.length && _withinOneEdit(q, t.substring(0, q.length))));
    if (fuzzy) {
      level = 1;
      continue;
    }
    return 0;
  }
  return level;
}

class SearchableChannel {
  final Channel channel;
  final List<String> tokens;
  final String core;
  final List<String> groupTokens;

  SearchableChannel(this.channel, String groupName)
      : tokens = searchTokens(channel.name),
        core = coreName(channel.name),
        groupTokens = searchTokens(groupName);
}

class ChannelHit {
  final Channel channel;
  final int score;
  ChannelHit(this.channel, this.score);
}

class ProgrammeHit {
  final Channel channel;
  final Programme programme;
  final int score;
  ProgrammeHit(this.channel, this.programme, this.score);
}

List<ChannelHit> searchChannels(String query, List<SearchableChannel> index,
    {Set<String> favourites = const {}, int limit = 80}) {
  final raw = query.trim();
  final q = searchTokens(raw);
  if (q.isEmpty) return const [];
  final qCore = q.join(' ');
  final number = int.tryParse(raw);
  final hits = <ChannelHit>[];
  for (final e in index) {
    int score;
    if (number != null && e.channel.number == number) {
      score = 1000;
    } else if (e.core == qCore) {
      score = 100;
    } else if (e.core.startsWith(qCore)) {
      score = 85;
    } else {
      switch (matchLevel(q, e.tokens)) {
        case 3:
          score = 70;
        case 2:
          score = 50;
        case 1:
          score = 30;
        default:
          score = matchLevel(q, e.groupTokens) >= 2 ? 15 : 0;
      }
    }
    if (score == 0) continue;
    if (favourites.contains(e.channel.id)) score += 5;
    hits.add(ChannelHit(e.channel, score));
  }
  hits.sort((a, b) {
    final s = b.score.compareTo(a.score);
    if (s != 0) return s;
    final l = a.channel.name.length.compareTo(b.channel.name.length);
    return l != 0 ? l : a.channel.number.compareTo(b.channel.number);
  });
  return hits.length > limit ? hits.sublist(0, limit) : hits;
}

/// Programmes on now or within [ahead], best matches first, live ones first.
List<ProgrammeHit> searchProgrammes(
    String query, Iterable<(Channel, List<Programme>)> guide, DateTime now,
    {Duration ahead = const Duration(hours: 24), int limit = 80}) {
  final q = searchTokens(query);
  if (q.isEmpty) return const [];
  final until = now.add(ahead);
  final hits = <ProgrammeHit>[];
  for (final (ch, progs) in guide) {
    for (final p in progs) {
      if (!p.end.isAfter(now) || p.start.isAfter(until)) continue;
      final level = matchLevel(q, searchTokens(p.title));
      if (level == 0) continue;
      hits.add(ProgrammeHit(ch, p, level * 20 + (p.isLiveAt(now) ? 10 : 0)));
    }
  }
  hits.sort((a, b) {
    final s = b.score.compareTo(a.score);
    return s != 0 ? s : a.programme.start.compareTo(b.programme.start);
  });
  return hits.length > limit ? hits.sublist(0, limit) : hits;
}
