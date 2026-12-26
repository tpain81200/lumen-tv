/// How far back live TV can be rewound: worked out from the server's HLS
/// playlist (which only reaches back to when the channel was started).
class LiveWindow {
  /// Segment lengths, oldest first.
  final List<Duration> segments;

  /// Number of the oldest segment. They start at 0, so anything else means
  /// the server has dropped some.
  final int first;
  const LiveWindow(this.segments, {this.first = 0});

  bool get trimmed => first > 0;

  /// Players start this many segments before the newest one.
  static const liveSegments = 3;

  /// Behind by less than this still counts as live.
  static const liveSlack = Duration(seconds: 8);

  static LiveWindow parse(String playlist) => LiveWindow([
        for (final m in RegExp(r'^#EXTINF:([0-9.]+)', multiLine: true).allMatches(playlist))
          Duration(microseconds: ((double.tryParse(m.group(1)!) ?? 0) * 1e6).round()),
      ],
          first: int.tryParse(RegExp(r'^#EXT-X-MEDIA-SEQUENCE:(\d+)', multiLine: true)
                      .firstMatch(playlist)
                      ?.group(1) ??
                  '') ??
              0);

  /// How far behind live viewers can go.
  Duration get depth => segments.length <= liveSegments
      ? Duration.zero
      : segments.take(segments.length - liveSegments).fold(Duration.zero, (a, b) => a + b);

  /// The number of the segment to start at to be [behind] live, and how far
  /// behind that really is.
  (int, Duration) startFor(Duration behind) {
    var n = liveSegments;
    var got = Duration.zero;
    while (got < behind && n < segments.length) {
      got += segments[segments.length - 1 - n];
      n++;
    }
    return (first + (segments.length - n).clamp(0, segments.length), got);
  }

  /// How many of the newest segments the server should leave out when playing
  /// from segment [from], so that only two are there to begin with. (Players
  /// start at the first one or three from the end, whichever is later.)
  int holdFor(int from) {
    final after = first + segments.length - 1 - from;
    return after < liveSegments ? 0 : after - 1;
  }
}

/// "4:05" or "1:02:03".
String clockOf(Duration d) {
  final s = d.inSeconds.abs();
  final mm = s ~/ 60 % 60, ss = '${s % 60}'.padLeft(2, '0');
  return s >= 3600 ? '${s ~/ 3600}:${'$mm'.padLeft(2, '0')}:$ss' : '$mm:$ss';
}
