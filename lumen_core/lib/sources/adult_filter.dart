/// Blocks adult content. Applied while a playlist is parsed, so blocked
/// groups and channels never reach the app (not in groups, guide, or zapping).
///
/// Matches whole words so "Essex"/"Sussex" pass, and lets "Adult Swim"
/// (a cartoon channel) through.
final _adultRe = RegExp(
  r'\badults?\b(?!\s*swim)'
  r'|\bxxx+\b'
  r'|\bporn'
  r'|\b18\s*\+'
  r'|\+\s*18\b'
  r'|\bx[-\s]?rated\b'
  r'|\berotic'
  r'|\bsex\b|\bsexy\b'
  r'|\bnsfw\b'
  r'|\bplayboy\b|\bhustler\b|\bpenthouse\b|\bbrazzers\b|\bdorcel\b'
  r'|\bred\s?light\b',
  caseSensitive: false,
);

bool looksAdult(String? text) => text != null && _adultRe.hasMatch(text);

/// Xtream panels flag adult streams/categories with `is_adult: 1`.
bool flaggedAdult(dynamic v) => v != null && '$v'.trim() == '1';
