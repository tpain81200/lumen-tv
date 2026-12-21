class Category {
  final String id;
  final String name;
  const Category(this.id, this.name);
}

class Channel {
  /// Stable id: the Xtream stream id, or the stream URL for plain M3U.
  final String id;
  final int number;
  final String name;
  final String url;
  final String? logo;
  final String categoryId;
  final String? epgId;

  const Channel({
    required this.id,
    required this.number,
    required this.name,
    required this.url,
    required this.categoryId,
    this.logo,
    this.epgId,
  });
}

class Programme {
  final String title;
  final String description;
  final DateTime start;
  final DateTime end;

  const Programme({
    required this.title,
    required this.description,
    required this.start,
    required this.end,
  });

  bool isLiveAt(DateTime t) => !t.isBefore(start) && t.isBefore(end);

  double progressAt(DateTime t) {
    final total = end.difference(start).inSeconds;
    if (total <= 0) return 0;
    return (t.difference(start).inSeconds / total).clamp(0.0, 1.0);
  }
}

class Library {
  final List<Category> categories;
  final List<Channel> channels;

  /// EPG URL advertised by the playlist itself (M3U `url-tvg`).
  final String? epgUrl;

  const Library(this.categories, this.channels, {this.epgUrl});
}

String hm(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
