import 'package:lumen_core/models.dart';
import 'package:lumen_core/now/games.dart';
import 'package:lumen_core/now/on_now.dart';
import 'package:lumen_core/now/pictures.dart';
import 'package:lumen_core/now/teams.dart';
import 'package:lumen_core/vod.dart';
import 'package:test/test.dart';

/// [at]: Eastern (winter) time.
Programme p(String title, String at, int minutes, [String description = '']) {
  final s = DateTime.parse('${at.replaceFirst(' ', 'T')}:00Z').add(const Duration(hours: 5));
  return Programme(
      title: title, description: description, start: s, end: s.add(Duration(minutes: minutes)));
}

Channel c(String id) => Channel(id: id, number: 1, name: id, url: '', categoryId: 'a');

void main() {
  final teams = Teams();
  String? key(Programme x) => LiveGames(teams).gameOf(x)?.$2;

  test('games being played', () {
    expect(key(p('Los Angeles Rams at Seattle Seahawks', '2026-12-25 20:00', 180)),
        'Los Angeles Rams at Seattle Seahawks');
    expect(key(p('NBA Basketball', '2026-12-25 12:00', 150, 'San Antonio Spurs at New York Knicks.')),
        'San Antonio Spurs at New York Knicks');
    expect(key(p('MLB Baseball', '2026-07-08 18:00', 180, 'New York Yankees at Boston Red Sox.')),
        'New York Yankees at Boston Red Sox');
    expect(key(p('Los Angeles Dodgers at San Diego Padres', '2026-07-08 21:00', 180)), isNotNull);
    expect(key(p('Temple at Princeton', '2026-12-25 16:00', 120)), isNotNull);
    expect(key(p('PGA Tour Golf', '2026-03-15 13:00', 300, 'The final round.')), 'PGA Tour Golf');
    expect(key(p('Arsenal vs. Chelsea', '2026-12-26 10:00', 120)), isNotNull);
  });

  test('replays and programmes about sport', () {
    for (final x in [
      p('SportsCenter', '2026-12-25 20:00', 180, 'Rams at Seahawks.'),
      p('Good Morning Football', '2026-12-25 09:00', 180),
      p('NFL Football', '2026-12-25 20:00', 180, 'Football action.'),
      p('2025: Los Angeles Rams at Seattle Seahawks', '2026-12-25 16:00', 180),
      p('Los Angeles Rams at Seattle Seahawks', '2026-12-25 16:00', 180, 'From Dec. 18, 2025.'),
      p('Los Angeles Lakers at Denver Nuggets', '2026-12-25 14:00', 120), // too short
      p('San Antonio Spurs at New York Knicks', '2026-12-26 02:00', 150), // at night
      p('San Jose Sharks at New York Islanders', '2026-12-25 19:00', 150), // no NHL that day
      p('New York Yankees at Boston Red Sox', '2026-12-10 19:00', 180), // winter
      p('PGA Tour Golf', '2026-12-25 18:00', 300, 'From March 15, 2026.'),
      p('NBA Shot Clock: Games of the Night', '2026-12-25 19:00', 150),
    ]) {
      expect(key(x), isNull, reason: '${x.title} ${x.start}');
    }
  });

  test('the most popular first, each game once, and not again when repeated', () {
    final g = LiveGames(teams);
    final nba = p('Miami Heat at Boston Celtics', '2026-12-25 14:30', 150);
    final early = p('Green Bay Packers at Chicago Bears', '2026-12-25 12:30', 210);
    final nfl = p('Green Bay Packers vs. Chicago Bears', '2026-12-25 13:00', 180);
    final golf = p('PGA Tour Golf', '2026-12-25 13:00', 300, 'The first round.');
    final on = [(c('golf'), golf), (c('a'), nba), (c('b'), nba), (c('n'), nfl), (c('m'), early)];
    final r = g.now(on);
    expect(r.map((x) => x.name),
        ['Green Bay Packers at Chicago Bears', 'Miami Heat at Boston Celtics', 'PGA Tour Golf']);
    expect(r[1].listings.values.single.map((x) => x.id), ['a', 'b']);
    // Shown again that evening, also when only the guide knows about the first.
    final again = p('Green Bay Packers at Chicago Bears', '2026-12-25 20:00', 180);
    expect(g.now([(c('n'), again)]), isEmpty);
    final fresh = LiveGames(teams)..learn([[nfl, again]], again.start.add(const Duration(minutes: 1)));
    expect(fresh.now([(c('n'), again)]), isEmpty);
  });

  test('baseball and basketball get both teams’ logos, like football', () {
    for (final (t, d) in [
      ('New York Yankees at Boston Red Sox', ''),
      ('MLB Baseball', 'Los Angeles Dodgers at San Diego Padres from Petco Park.'),
      ('Miami Heat at Boston Celtics', ''),
      ('Vegas Golden Knights at San Jose Sharks', ''),
    ]) {
      final m = teams.match(t, d)!;
      expect([m.$1.logo, m.$2.logo, m.$1.color, m.$2.color], everyElement(isNotEmpty));
    }
    // Every team can be told apart by its full name.
    for (final g in teams.leagues.where((g) => ['baseball/mlb', 'basketball/nba', 'football/nfl', 'hockey/nhl'].contains(g.id))) {
      for (var i = 0; i < g.teams.length; i++) {
        final a = g.teams[i], b = g.teams[(i + 1) % g.teams.length];
        expect(teams.match('${a.name} at ${b.name}', '')?.$1.logo, a.logo, reason: a.name);
      }
    }
    expect(pictureKey('x'), isNotEmpty);
  });

  test('films on now, once their popularity is known', () {
    VodItem film(String id, String t) =>
        VodItem(kind: VodKind.movie, id: id, title: t, categoryIds: const []);
    final lib = VodLibrary(
        movieCategories: const [], seriesCategories: const [], series: const [],
        movies: [film('1', 'Shrek'), film('2', 'Holiday Inn'), film('3', 'Unknown')]);
    final on = [
      for (final t in ['Holiday Inn', 'Shrek', 'Unknown']) (c(t), p(t, '2026-12-25 20:00', 120)),
      (c('24/7 Shrek'), p('Shrek', '2026-12-25 20:00', 120)),
    ];
    final o = OnNow(), g = LiveGames(teams);
    expect(o.pick(on, g, lib).movies, isEmpty);
    lib.setScores(VodKind.movie, {'1': 9, '2': 5});
    final r = o.pick(on, g, lib).movies;
    expect(r.map((x) => x.name), ['Shrek', 'Holiday Inn']);
    expect(r.first.listings.values.single, hasLength(1));
  });
}
