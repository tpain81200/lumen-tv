import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen_tv/app_state.dart';
import 'package:lumen_tv/models.dart';
import 'package:lumen_tv/router.dart';
import 'package:lumen_tv/ui/tv_widgets.dart';
import 'package:lumen_tv/vod/vod_data.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stand-in for the server: a few movies and one series.
class FakeVod implements VodRepo {
  final saved = <String>[];
  final played = <String>[];

  static VodTitle movie(int i, {int? pos}) => VodTitle(
      kind: VodKind.movie, id: 'm$i', title: 'Movie $i', year: '20${10 + i}', pos: pos, dur: pos == null ? null : 6000);

  @override
  Future<VodHome> home(VodKind kind) async => VodHome(
        const [VodGroup('g1', 'Drama', 12)],
        kind == VodKind.movie ? [movie(9, pos: 1200)] : const [],
        const [],
        40,
        popular: [for (var i = 1; i <= 6; i++) movie(i)],
      );

  @override
  Future<(int, List<VodTitle>)> list(VodKind kind, String? group, int offset, int limit) async =>
      (12, [for (var i = 20; i < 26; i++) movie(i)]);

  @override
  Future<(List<VodTitle>, List<VodTitle>)> search(String q) async => (const <VodTitle>[], const <VodTitle>[]);

  @override
  Future<VodDetails> details(VodTitle t) async => VodDetails(
        title: t,
        plot: 'A plot for ${t.title}.',
        genre: 'Drama',
        duration: 6000,
        pos: t.pos,
        dur: t.dur,
      );

  @override
  Future<VodStream> play(VodPlayRequest r, {required String clientId, bool hls = false, int start = 0}) async {
    played.add('${r.key}@${r.startAt}');
    return const VodStream('http://127.0.0.1:1/x.mp4');
  }

  @override
  Future<void> ping(String clientId) async {}

  @override
  Future<void> saveProgress(VodPlayRequest r, int pos, int dur) async => saved.add('${r.key}=$pos');

  @override
  Future<void> forget(VodTitle t) async {}
}

void main() {
  test('series: Play picks the episode in progress, else the next one', () {
    VodEpisode ep(int s, int n, {int? pos}) =>
        VodEpisode(id: '$s$n', season: s, number: n, title: 'E$n', duration: 100, pos: pos, dur: pos == null ? null : 100);
    VodDetails d(String? latest, List<VodEpisode> eps) => VodDetails(
          title: const VodTitle(kind: VodKind.series, id: 's', title: 'S'),
          latestEpisode: latest,
          seasons: [
            VodSeason(1, 'Season 1', eps.where((e) => e.season == 1).toList()),
            VodSeason(2, 'Season 2', eps.where((e) => e.season == 2).toList()),
          ],
        );
    final eps = [ep(1, 1, pos: 100), ep(1, 2, pos: 40), ep(2, 1)];
    expect(d(null, eps).nextUp!.id, '11'); // nothing watched yet: the first
    expect(d('12', eps).nextUp!.id, '12'); // half-way through: that one
    expect(d('11', eps).nextUp!.id, '12'); // finished: the next one
    final last = [ep(1, 1, pos: 100), ep(1, 2, pos: 100), ep(2, 1)];
    expect(d('12', last).nextUp!.id, '21'); // into the next season
    expect(d('12', last).after('12')!.label, 'S2 E1');
  });

  test('times read naturally', () {
    expect(runtime(6360), '1h 46m');
    expect(runtime(2520), '42m');
    expect(clock(3723), '1:02:03');
    expect(clock(245), '4:05');
  });

  testWidgets('Movies page: Continue watching, Popular, genres; the preview follows the remote', (tester) async {
    debugPointerUi = false;
    addTearDown(() => debugPointerUi = null);
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    MediaKit.ensureInitialized();
    final s = AppState();
    await s.init();
    s.debugSetLibrary(Library(const [Category('g', 'Group')],
        const [Channel(id: 'c1', number: 1, name: 'Chan 1', url: 'http://x/1', categoryId: 'g')]));
    s.signedIn = true;
    s.debugVod = FakeVod();
    final router = buildRouter(s);
    await tester.pumpWidget(AppScope(state: s, child: MaterialApp.router(routerConfig: router)));
    router.go('/movies');
    await tester.pumpAndSettle();

    expect(find.text('Continue watching'), findsOneWidget);
    expect(find.text('Popular'), findsOneWidget);
    expect(find.text('Recently added'), findsNothing);
    expect(find.text('Drama'), findsWidgets); // a group row
    // The first poster (the one in progress) has focus, and the preview shows
    // it (each title appears once on its artless poster, once in the preview).
    expect(find.text('Movie 9'), findsNWidgets(2));
    expect(find.text('Movie 1'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown); // to Popular
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.text('Movie 1'), findsNWidgets(2));
    // Popular settles at the top of the rows, so Continue watching (with
    // Movie 9) scrolls up out of view, the same spot from above or below.
    final popularTop = tester.getTopLeft(find.text('Popular')).dy;
    expect(find.text('Movie 9'), findsNothing);

    // Down to Drama and back up: Popular lands in the same place.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Popular')).dy, closeTo(popularTop, 1));

    // OK opens the title's page with Resume for the one in progress.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Resume'), findsOneWidget);
    expect(find.text('Start over'), findsOneWidget);
    expect(find.text('A plot for Movie 9.'), findsOneWidget);
  });
}
