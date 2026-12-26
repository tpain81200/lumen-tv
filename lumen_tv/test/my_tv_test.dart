import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_tv/app_state.dart';
import 'package:lumen_tv/live_window.dart';
import 'package:lumen_tv/models.dart';
import 'package:lumen_tv/my_tv.dart';
import 'package:lumen_tv/vod/vod_data.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

Channel ch(String id, String name, String cat, [int n = 1]) =>
    Channel(id: id, number: n, name: name, url: 'x', categoryId: cat);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('topics gather channels from several groups, the viewer\'s own region first', () {
    final lib = Library(const [
      Category('1', 'UK| SPORTS'),
      Category('2', 'US| SPORTS'),
      Category('3', 'US| ENTERTAINMENT'),
      Category('4', 'US| NEWS'),
      Category('5', 'Transport'),
    ], [
      ch('h', '##### UK SPORTS #####', '1'),
      ch('a', 'Sky One', '1'),
      ch('b', 'Fox Sports 1', '2'),
      ch('c', 'ESPN HD', '3'),
      ch('d', 'Comedy', '3'),
      ch('e', 'CNN', '4'),
      ch('f', 'Trains', '5'),
    ]);
    List<String> ids(Map<Topic, List<Channel>> m, Topic t) => [for (final c in m[t] ?? []) c.id];
    expect(ids(topicsOf(lib), Topic.sports), ['a', 'b', 'c']);
    // Favourite is a US news channel: US sports come before UK sports.
    expect(ids(topicsOf(lib, likedChannels: {'e'}), Topic.sports), ['b', 'c', 'a']);
    // News is only one existing group: no topic needed for it.
    expect(topicsOf(lib)[Topic.news], isNull);
  });

  test('24/7 channels are found by name for the show they play', () {
    final n = NonStopChannels(Library(const [
      Category('s', '24/7 Comedy'),
      Category('m', '24/7 Movie Series'),
      Category('k', '24/7 Movie Categories'),
      Category('u', 'USA Entertainment'),
    ], [
      ch('cops', 'Cops', 's'),
      ch('hells', '24/7 Hells Kitchen US', 's'),
      ch('will', '24/7:: Will and Grace | SD', 's'),
      ch('first', 'The First 48 S01-S11', 's'),
      ch('who63', 'Doctor Who (1963)', 's'),
      ch('who05', 'Doctor Who (2005)', 's'),
      ch('iron', '24/7 Ironside 1967', 's'),
      ch('sealab', 'Sealab 2021', 's'),
      ch('us', 'This Is Us', 's'),
      ch('magnum', '24/7 Magnum P.I (1980)', 's'),
      ch('uk', 'The Office Uk', 's'),
      ch('office', '24/7 The Office', 's'),
      ch('ff', 'Transporter', 'm'),
      ch('zombie', '24/7 Zombie', 'k'),
      ch('plain', 'Friends', 'u'),
      ch('named', '24/7 Friends', 'u'),
    ]));
    List<String> ids(String t, {String? year, bool? movie = false}) =>
        [for (final c in n.of(t, year: year, movie: movie)) c.id];
    expect(ids('Cops', year: '1989'), ['cops']);
    expect(ids('The Office', year: '2005'), ['office', 'uk']);
    expect(ids('Highway Cops'), isEmpty);
    expect(ids("Hell's Kitchen", year: '2005'), ['hells']);
    expect(ids('Will & Grace'), ['will']);
    expect(ids('The First 48'), ['first']);
    expect(ids('Doctor Who', year: '2005'), ['who05']);
    expect(ids('Doctor Who'), ['who63', 'who05']);
    expect(ids('Ironside', year: '1967'), ['iron']);
    expect(ids('Ironside', year: '2013'), isEmpty);
    expect(ids('Sealab 2021', year: '2000'), ['sealab']);
    expect(ids('This Is Us', year: '2016'), ['us']);
    expect(ids('Magnum, P.I.', year: '1980'), ['magnum']);
    expect(ids('Friends'), ['named']); // a plain channel isn't one
    expect(ids('The Transporter', movie: true), ['ff']);
    expect(ids('Transporter'), isEmpty); // the series isn't the films
    expect(ids('Zombie', movie: true), isEmpty);
    expect(ids('???'), isEmpty);
  });

  test('My Shows: each show once, on now, next or not on soon', () {
    final at = DateTime(2026, 1, 1, 12);
    Airing on(String c, String title, int from, int to) => Airing(
        ch(c, c, '1'),
        Programme(
            title: title,
            description: '',
            start: at.add(Duration(minutes: from)),
            end: at.add(Duration(minutes: to))));
    final got = showCards([
      'Cops',
      'NFL Football',
      'Seinfeld',
      'Jeopardy!',
      'Gone'
    ], {
      'Cops': [on('CBS', 'Cops', -10, 20), on('NBC', 'Cops', -5, 25), on('ABC', 'Cops', 30, 60)],
      'NFL Football': [
        on('FOX', 'NFL Football: Bears at Packers', -10, 90),
        on('ESPN', 'NFL Football: Jets at Bills', 90, 180),
      ],
      'Seinfeld': [on('TBS', 'Seinfeld', 60, 90)],
      'Jeopardy!': [on('Old', 'Jeopardy!', -60, -30), on('ABC', 'Jeopardy! (New)', 40, 70)],
      'Gone': [],
    }, at, nonStop: (s) => s == 'Seinfeld' || s == 'Cops' ? [ch('24', '24/7 $s', '1')] : const []);
    List<String> show(List<ShowCard> l) => [for (final c in l) '${c.title} ${c.channel?.name}'];
    expect(show(got.now),
        ['Cops CBS', 'NFL Football: Bears at Packers FOX', 'Seinfeld 24/7 Seinfeld']);
    expect(show(got.next), ['Jeopardy! (New) ABC', 'NFL Football: Jets at Bills ESPN']);
    expect(show(got.idle), ['Gone null']);
  });

  test('suggested channels: followed shows, then lately watched, then a mix', () {
    Channel c(String id, String name, String cat, {bool guide = true}) =>
        Channel(id: id, number: 1, name: name, url: '', categoryId: cat, epgId: guide ? id : null);
    final lib = Library(const [
      Category('1', 'US| News'),
      Category('2', 'US| Sports'),
      Category('3', 'UK| Sports'),
    ], [
      c('fav', 'US| CNN', '1'),
      c('fav4k', 'US| CNN 4K', '1'),
      c('n1', 'US| Fox News', '1'),
      c('n2', 'US| MSNBC', '1'),
      c('s0', 'US| ESPN U', '2', guide: false),
      c('s1', 'US| ESPN', '2'),
      c('s1hd', 'US| ESPN HD', '2'),
      c('s2', 'US| FS1', '2'),
      c('u1', 'UK| Sky Sports', '3'),
    ]);
    final got = suggestChannels(lib, topicsOf(lib, likedChannels: {'fav', 'n2'}),
        favourites: ['fav'], recent: ['fav', 'n2'], showing: [lib.channels.last]);
    expect(got.map((x) => x.id), ['u1', 'n2', 'n1', 's1', 's2']);
    // Nothing known about the viewer yet: still something to show.
    expect(suggestChannels(lib, const {}).map((x) => x.id), ['fav', 'n1', 'n2', 's1', 's2', 'u1']);
  });

  test('the same show under different listings', () {
    expect(isShow('Jeopardy!', 'Jeopardy! (New)'), isTrue);
    expect(isShow('NFL Football', 'NFL Football: Bears at Packers'), isTrue);
    expect(isShow('The Office', 'The Office S03 E04 The Coup'), isTrue);
    expect(isShow('The Office', 'The Office ᴺᴱᵂ'), isTrue);
    expect(isShow('The Office', 'The Office Party'), isFalse);
    expect(isShow('Law & Order', 'Law & Order: Special Victims Unit'), isFalse);
    expect(isShow('???', 'Anything'), isFalse);
  });

  test('titles and reminders survive being packed into ids the server accepts', () {
    final ok = RegExp(r'^[A-Za-z0-9_.:\-]{1,200}$');
    final long = 'Él último – ' * 40;
    expect(packTitle(long), matches(ok));
    expect(long, startsWith(unpackTitle(packTitle(long))!));
    final r = Reminder(DateTime(2026, 12, 25, 20), 'h:12', long);
    expect(r.id, matches(ok));
    final back = Reminder.parse(r.id)!;
    expect((back.start, back.channelId), (r.start, 'h:12'));
    expect(back.id, r.id);
    expect(Reminder.parse('nonsense'), isNull);
  });

  test('one showing per time, on the best channel; finished ones left out', () {
    final now = DateTime(2026, 1, 1, 12);
    Programme p(int from, int to) => Programme(
        title: 'X',
        description: '',
        start: now.add(Duration(hours: from)),
        end: now.add(Duration(hours: to)));
    final a = ch('a', 'A', '1'), b = ch('b', 'B', '1');
    final got = pickAirings([
      Airing(a, p(3, 4)),
      Airing(b, p(3, 4)),
      Airing(a, p(1, 2)),
      Airing(a, p(-2, -1)),
    ], now, (c) => c.id == 'b' ? 1 : 0);
    expect([for (final x in got) (x.channel.id, x.programme.start.hour)], [('a', 13), ('b', 15)]);
  });

  test('search lists a show once: its channels and its on-demand page together', () {
    final now = DateTime(2026, 1, 1, 12);
    Airing on(String c, String title, int mins) => Airing(
        ch(c, c, '1'),
        Programme(
            title: title,
            description: '',
            start: now.subtract(const Duration(minutes: 5)),
            end: now.add(Duration(minutes: mins))));
    final hits = mergeShows(
        'cops',
        [
          on('a', 'Hip-Hop Cops', 30),
          on('b', 'COPS (New)', 30),
          on('c', 'Cops', 30),
          on('d', 'Cops', 120),
        ],
        [
          const VodTitle(kind: VodKind.movie, id: '1', title: 'Cops'),
          const VodTitle(kind: VodKind.series, id: '2', title: 'COPS'),
          const VodTitle(kind: VodKind.movie, id: '3', title: 'Cops and Robbers'),
        ],
        now);
    expect([
      for (final h in hits) (h.title, h.vod?.id, [for (final a in h.airings) a.channel.id].join())
    ], [
      ('Cops', '1', 'd'), // the long showing is the film
      ('COPS', '2', 'bc'),
      ('Cops and Robbers', '3', ''),
      ('Hip-Hop Cops', null, 'a'),
    ]);
  });

  test('how far back live TV goes, and where to start', () {
    final w = LiveWindow.parse(
        '#EXTM3U\n${[for (var i = 0; i < 10; i++) '#EXTINF:4.0,\nseg_$i.ts'].join('\n')}\n');
    expect(w.depth, const Duration(seconds: 28));
    expect(w.startFor(Duration.zero), (7, Duration.zero));
    expect(w.startFor(const Duration(seconds: 10)), (4, const Duration(seconds: 12)));
    expect(w.startFor(const Duration(hours: 1)), (0, const Duration(seconds: 28)));
    // 0 to 9 listed: live leaves nothing out; from 4, only 4 and 5 are left.
    expect([w.holdFor(7), w.holdFor(6), w.holdFor(4), w.holdFor(0)], [0, 2, 4, 8]);
    final late = LiveWindow.parse('#EXT-X-MEDIA-SEQUENCE:40\n${'#EXTINF:4,\n' * 5}');
    expect(late.trimmed, isTrue);
    expect(late.startFor(Duration.zero).$1, 42);
    expect(const LiveWindow([]).startFor(Duration.zero).$1, 0);
    expect(const LiveWindow([]).depth, Duration.zero);
    expect(clockOf(const Duration(minutes: 4, seconds: 5)), '4:05');
  });

  test('a reminder comes up once when its show starts, and old ones go', () async {
    MediaKit.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final app = AppState();
    await app.init();
    app.debugSetLibrary(Library(const [Category('1', 'News')], [ch('a', 'Alpha', '1')]));
    app.signedIn = true;
    final now = DateTime.now();
    Programme at(Duration d) => Programme(
        title: 'Show',
        description: '',
        start: now.add(d),
        end: now.add(d + const Duration(hours: 1)));
    final c = app.channelById('a')!;
    app.toggleReminder(c, at(const Duration(hours: 2)));
    app.toggleReminder(c, at(const Duration(minutes: -30)));
    app.checkReminders();
    expect(app.dueReminder.value, isNull);
    expect(app.reminders.length, 1, reason: 'the one that started long ago is gone');
    app.toggleReminder(c, at(const Duration(seconds: 30)));
    app.checkReminders();
    expect(app.dueReminder.value?.title, 'Show');
    app.dueReminder.value = null;
    app.checkReminders();
    expect(app.dueReminder.value, isNull, reason: 'only once');
  });
}
