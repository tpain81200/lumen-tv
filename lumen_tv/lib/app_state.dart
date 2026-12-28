import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb, listEquals, setEquals;
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:lumen_core/now/guide.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'device.dart';
import 'local_now.dart';
import 'models.dart';
import 'my_tv.dart';
import 'on_now.dart';
import 'pictures.dart';
import 'playback.dart';
import 'search.dart';
import 'server_api.dart';
import 'sources/net.dart';
import 'sources/source.dart';
import 'sources/xmltv.dart';
import 'sources/xtream.dart';
import 'vod/vod_data.dart';

class _GuideEntry {
  final DateTime at;
  final List<Programme> items;
  _GuideEntry(this.at, this.items);
}

class AppState extends ChangeNotifier {
  static const allId = '__all';
  static const favId = '__fav';
  static const recentId = '__recent';

  late SharedPreferences _prefs;

  /// Created on first use (needs MediaKit.ensureInitialized first).
  late final Playback playback = Playback()
    ..subtitlesOn = subtitlesOn
    ..channelName = (id) {
      final c = _byId[id];
      return c == null ? 'another channel' : '${c.number} ${c.name}';
    };

  /// Whether this device has a Lumen TV server session; null while checking.
  bool? signedIn;
  Timer? _statusTimer;
  Map<String, Channel> _byId = const {};
  List<SearchableChannel>? _searchIndex;

  bool get isWeb => kIsWeb;

  /// Changes only when sign-in or the playlist source changes, so the router
  /// re-checks redirects then and not on every guide/status update.
  final ValueNotifier<String> routeState = ValueNotifier('');

  @override
  void notifyListeners() {
    super.notifyListeners();
    final key = '${signedIn}_${source != null}';
    if (routeState.value != key) routeState.value = key;
  }

  /// Signed in straight to an Xtream provider (TV/desktop/phone apps only):
  /// nothing goes through the Lumen TV server, and favourites stay on this
  /// device.
  bool get direct => source is XtreamSource;

  static const _directKey = 'directXtream';

  String get _favKey => direct ? 'directFavorites' : 'favorites';
  String get _guideKey => direct ? 'directGuideGroups' : 'guideGroups';
  String get _pinKey => direct ? 'directFavCategories' : 'favCategories';

  void _loadLocalFavourites() {
    favorites
      ..clear()
      ..addAll(_prefs.getStringList(_favKey) ?? const []);
    favCategories
      ..clear()
      ..addAll(_prefs.getStringList(_pinKey) ?? const []);
    guideGroups = _prefs.getStringList(_guideKey) ?? const [];
    _loadShows();
    _recent
      ..clear()
      ..addAll(_prefs.getStringList(_recentKey) ?? const []);
  }

  /// The server's last status (VPN, loading, current stream).
  Map<String, dynamic> get serverStatus =>
      source is ServerSource ? (source as ServerSource).status : const {};

  PlaylistSource? source;
  Library? library;

  /// Movies and series of the current service (Xtream logins only), or null.
  VodRepo? get vod {
    if (debugVod != null) return debugVod;
    final s = source;
    if (s is XtreamSource) {
      return _vodRepo is DirectVodRepo && (_vodRepo as DirectVodRepo).source == s
          ? _vodRepo
          : _vodRepo = (DirectVodRepo(s, _prefs)..onLoaded = local.rank);
    }
    if (s is ServerSource && serverStatus['vod'] == true) return _vodRepo ??= ServerVodRepo();
    return null;
  }

  VodRepo? _vodRepo;

  /// Tests: movies and series from a stand-in.
  @visibleForTesting
  VodRepo? debugVod;

  /// Bumped when a movie or episode was watched, so Continue watching refreshes.
  final ValueNotifier<int> vodWatched = ValueNotifier(0);

  /// The IPTV services set up on the server, as (id, name).
  List<(String, String)> get services => [
        for (final s in (serverStatus['sources'] as List? ?? const []))
          if (s is Map) ('${s['id']}', '${s['name']}'),
      ];

  /// Services added from the app (these can be removed from the app).
  bool isCustomService(String id) => (serverStatus['sources'] as List? ?? const [])
      .any((s) => s is Map && s['id'] == id && s['custom'] == true);

  /// The service everyone is watching (chosen on the server).
  String? get serviceId => serverStatus['source'] as String?;

  String get serviceName => services.where((s) => s.$1 == serviceId).firstOrNull?.$2 ?? '';

  /// Which service the channel list on screen came from.
  String? _loadedService;
  bool switchingService = false;
  bool loading = false;
  String? error;
  String selectedCategory = allId;

  /// Favourite channel ids, in the user's order (insertion-ordered set).
  final Set<String> favorites = {};

  /// Groups pinned to the top of the group list.
  final Set<String> favCategories = {};

  /// Subtitles/closed captions are off unless turned on.
  bool subtitlesOn = false;

  Map<String, List<Channel>> _byCategory = const {};
  final Map<String, _GuideEntry> _guide = {};

  /// Full XMLTV guide keyed by lower-case epg id.
  Map<String, List<Programme>> _fullGuide = const {};
  bool guideLoading = false;
  String? guideError;
  int _guideToken = 0;

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    subtitlesOn = _prefs.getBool('subtitlesOn') ?? false;
    selectedCategory = _prefs.getString('category') ?? allId;
    await preparePlayback(_prefs);
    // Everything comes from the Lumen TV server, so all provider traffic
    // leaves through its VPN. The browser is on the server's own address; the
    // TV and desktop apps remember which server they signed in to.
    final saved = kIsWeb ? null : _prefs.getString(_directKey);
    if (saved != null) {
      // Signed in straight to a provider instead (see [signInDirect]).
      source = PlaylistSource.fromJson(jsonDecode(saved) as Map<String, dynamic>);
      playback.direct = true;
      _loadLocalFavourites();
      signedIn = true;
      unawaited(reload());
    } else {
      if (!kIsWeb) {
        ServerApi.configure(
          ServerApi.parseAddress(_prefs.getString('serverUrl') ?? ''),
          _prefs.getString('serverCookie'),
        );
      }
      source = ServerSource();
      _loadLocalFavourites();
      signedIn = await ServerApi.isSignedIn();
      if (signedIn!) {
        _startStatus();
        unawaited(reload());
      }
    }
    if (Device.isPhone) {
      // Phones: leaving the app while something plays keeps it going in a
      // floating window (picture-in-picture).
      playback.addListener(
          () => Device.setPipReady(playback.current != null && playback.error == null));
    }
    if (!kIsWeb) {
      // Leaving the app frees the stream on the server; coming back resumes it.
      // (A floating window counts as still in the app.)
      _lifecycle =
          AppLifecycleListener(onHide: () => playback.suspend(), onShow: () => playback.wake());
    }
  }

  // Kept so the listener stays registered for the life of the app.
  // ignore: unused_field
  AppLifecycleListener? _lifecycle;

  /// Server address the app last signed in to (TV/desktop).
  String get serverAddress => _prefs.getString('serverUrl') ?? '';

  Future<void> reload() async {
    final s = source;
    if (s == null) return;
    loading = true;
    error = null;
    notifyListeners();
    try {
      _setLibrary(await s.load());
      _startReminders();
      _loadedService = serviceId;
      _guide.clear();
      _resumeLastChannel();
      unawaited(_loadFullGuide());
      _prefetchGuide();
      if (direct) {
        unawaited(refreshShows());
      } else {
        unawaited(_syncSharedPrefs(migrate: true).then((_) {
          _topics = null; // now that favourites are known
          return refreshShows();
        }));
      }
    } on NeedsLogin {
      signedIn = false;
    } catch (e) {
      error = describeError(e);
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  /// Tests: load a channel list as if it came from the server.
  @visibleForTesting
  void debugSetLibrary(Library lib) => _setLibrary(lib);

  void _setLibrary(Library lib) {
    library = lib;
    _byId = {for (final c in lib.channels) c.id: c};
    _searchIndex = null;
    final map = <String, List<Channel>>{allId: lib.channels};
    for (final c in lib.channels) {
      (map[c.categoryId] ??= []).add(c);
    }
    _byCategory = map;
    _topics = null;
    _recentShown = recentChannels;
    if (selectedCategory != favId && channelsFor(selectedCategory).isEmpty) {
      selectedCategory = allId;
    }
  }

  /// All, Favourites, then pinned groups, then the rest in playlist order.
  List<Category> get categories {
    final cats = library?.categories ?? const <Category>[];
    return [
      const Category(allId, 'All channels'),
      const Category(favId, 'Favourites'),
      if (_recentShown.isNotEmpty) const Category(recentId, 'Recently watched'),
      for (final t in Topic.values)
        if (topics[t] != null) Category(t.id, t.name_),
      ..._pinnedInOrder(cats),
      ...cats.where((c) => !favCategories.contains(c.id)),
    ];
  }

  /// The groups the app makes itself (not from the playlist).
  static bool isBuiltIn(String categoryId) => categoryId.startsWith('__');

  bool isPinned(String categoryId) => favCategories.contains(categoryId);

  /// Pins or unpins a real group (not All/Favourites).
  void togglePinnedCategory(String categoryId) {
    if (isBuiltIn(categoryId)) return;
    final on = !favCategories.remove(categoryId);
    if (on) favCategories.add(categoryId);
    _prefs.setStringList(_pinKey, favCategories.toList());
    if (guideGroups.isNotEmpty) showOnGuide(categoryId, on);
    notifyListeners();
    if (!direct) unawaited(_pushShared('pinnedGroups', [categoryId], on));
  }

  /// Pinned groups in the order they have on the guide.
  List<Category> _pinnedInOrder(List<Category> cats) {
    final at = {for (final (i, id) in guideCategories.indexed) id: i};
    final pins = cats.where((c) => favCategories.contains(c.id)).toList();
    final was = {for (final (i, c) in pins.indexed) c.id: i};
    return pins
      ..sort((a, b) {
        final d = (at[a.id] ?? 1 << 20).compareTo(at[b.id] ?? 1 << 20);
        return d != 0 ? d : was[a.id]!.compareTo(was[b.id]!);
      });
  }

  // ---------------------------------------------- the guide's categories

  /// The categories above the guide, as the viewer arranged them. Empty until
  /// they change something: then it's the usual ones.
  List<String> guideGroups = const [];
  bool _guidePending = false;
  Timer? _guideTimer;

  /// What's above the guide, in order: the viewer's choice, or the usual ones
  /// (everything, their lists, topics, then pinned groups). Always has All.
  List<String> get guideCategories {
    if (guideGroups.isEmpty) {
      return [allId, favId, recentId, for (final t in Topic.values) t.id, ...favCategories];
    }
    return [if (!guideGroups.contains(allId)) allId, ...guideGroups];
  }

  void showOnGuide(String id, bool on) {
    final l = [...guideCategories];
    if (id == allId || on == l.contains(id)) return;
    on ? l.add(id) : l.remove(id);
    _setGuideGroups(l);
  }

  /// Moves [id] to where [other] is on the guide.
  void moveOnGuide(String id, String other) {
    final l = [...guideCategories];
    final from = l.indexOf(id), to = l.indexOf(other);
    if (from < 0 || to < 0 || from == to) return;
    l
      ..removeAt(from)
      ..insert(to, id);
    _setGuideGroups(l);
  }

  /// Back to the usual categories.
  void resetGuide() => _setGuideGroups(const []);

  void _setGuideGroups(List<String> l) {
    guideGroups = l;
    _prefs.setStringList(_guideKey, l);
    notifyListeners();
    if (direct) return;
    // Send once the changes stop, not on every press.
    _guidePending = true;
    _guideTimer?.cancel();
    _guideTimer = Timer(const Duration(milliseconds: 800), () async {
      final sent = guideGroups;
      try {
        final j = await ServerApi.replacePrefs('guideGroups', sent);
        if (!identical(sent, guideGroups)) return; // changed again meanwhile
        _guidePending = false;
        _applyShared(j);
      } on NeedsLogin {
        _guidePending = false;
        signedIn = false;
        notifyListeners();
      } catch (_) {
        _guidePending = false; // stays on this device
      }
    });
  }

  void _applyGuideGroups(Map<String, dynamic> j) {
    final l = j['guideGroups'];
    if (l is! List || _guidePending) return; // older servers don't have it
    final ids = [for (final v in l) '$v'];
    if (listEquals(ids, guideGroups)) return;
    guideGroups = ids;
    _prefs.setStringList(_guideKey, ids);
    notifyListeners();
  }

  /// Favourites and pinned groups live on the server so every device sees
  /// the same set. The first time, anything saved on this device before is
  /// uploaded so it isn't lost.
  Future<void> _syncSharedPrefs({bool migrate = false}) async {
    try {
      var j = await ServerApi.prefs();
      if (migrate && _prefs.getBool('sharedPrefsMigrated') != true) {
        for (final (kind, local) in [('favorites', favorites), ('pinnedGroups', favCategories)]) {
          final remote = {for (final v in (j[kind] as List? ?? const [])) '$v'};
          final missing = local.difference(remote).toList();
          if (missing.isNotEmpty) j = await ServerApi.changePrefs(kind, missing, true);
        }
        await _prefs.setBool('sharedPrefsMigrated', true);
      }
      _applyShared(j);
    } on NeedsLogin {
      signedIn = false;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _pushShared(String kind, List<String> ids, bool on) async {
    try {
      _applyShared(await ServerApi.changePrefs(kind, ids, on));
    } on NeedsLogin {
      signedIn = false;
      notifyListeners();
    } catch (_) {
      // Offline: the change stays in this browser and the next sync shows the server's set.
    }
  }

  void _applyShared(Map<String, dynamic> j) {
    final remote = [for (final v in (j['favorites'] as List? ?? const [])) '$v'];
    final pins = {for (final v in (j['pinnedGroups'] as List? ?? const [])) '$v'};
    // Servers that keep the user's order say so; older ones sort the list, so
    // then only membership comes from the server and this device keeps its order.
    // While a move is still being sent, keep the order shown on screen.
    final List<String> fav;
    if (j['ordered'] == true && !_reorderPending) {
      fav = remote;
    } else {
      final inRemote = remote.toSet();
      fav = [
        for (final id in favorites)
          if (inRemote.contains(id)) id,
        for (final id in remote)
          if (!favorites.contains(id)) id,
      ];
    }
    _applyShows(j);
    _applyGuideGroups(j);
    if (listEquals(fav, favorites.toList()) && setEquals(pins, favCategories)) return;
    favorites
      ..clear()
      ..addAll(fav);
    favCategories
      ..clear()
      ..addAll(pins);
    _prefs.setStringList(_favKey, favorites.toList());
    _prefs.setStringList(_pinKey, favCategories.toList());
    notifyListeners();
  }

  bool _reorderPending = false;
  Timer? _reorderTimer;

  /// Moves favourite [id] by [delta] places (negative: up). Returns whether it moved.
  bool moveFavorite(String id, int delta) {
    final list = [
      for (final c in channelsFor(favId)) c.id,
    ];
    final at = list.indexOf(id);
    final to = at + delta;
    if (at < 0 || to < 0 || to >= list.length) return false;
    list
      ..removeAt(at)
      ..insert(to, id);
    // Favourites missing from the current list (e.g. gone from the playlist) keep their place at the end.
    final rest = [
      for (final f in favorites)
        if (!list.contains(f)) f
    ];
    favorites
      ..clear()
      ..addAll([...list, ...rest]);
    _prefs.setStringList(_favKey, favorites.toList());
    notifyListeners();
    if (!direct) {
      // Send once the moving stops, not on every press.
      _reorderPending = true;
      _reorderTimer?.cancel();
      _reorderTimer = Timer(const Duration(milliseconds: 800), () async {
        try {
          final j = await ServerApi.reorderPrefs('favorites', favorites.toList());
          _reorderPending = false;
          _applyShared(j);
        } on NeedsLogin {
          _reorderPending = false;
          signedIn = false;
          notifyListeners();
        } catch (_) {
          _reorderPending = false;
        }
      });
    }
    return true;
  }

  String categoryName(String id) =>
      library?.categories.where((c) => c.id == id).firstOrNull?.name ?? '';

  /// Full guide keyed by lower-case epg id (for search).
  Map<String, List<Programme>> get fullGuide => _fullGuide;

  void setSubtitles(bool on) {
    subtitlesOn = on;
    playback.setSubtitles(on);
    _prefs.setBool('subtitlesOn', on);
    notifyListeners();
  }

  List<Channel> channelsFor(String categoryId) {
    if (categoryId == favId) {
      // In the user's order.
      return [
        for (final id in favorites)
          if (_byId[id] != null) _byId[id]!
      ];
    }
    if (categoryId == recentId) return _recentShown;
    for (final t in Topic.values) {
      if (categoryId == t.id) return topics[t] ?? const [];
    }
    return _byCategory[categoryId] ?? const [];
  }

  void selectCategory(String id) {
    if (id == selectedCategory) return;
    if (id == recentId) _recentShown = recentChannels;
    selectedCategory = id;
    _prefs.setString('category', id);
    notifyListeners();
    _prefetchGuide();
  }

  /// Fetch now/next for the selected group so lists can show it.
  void _prefetchGuide() {
    for (final c in visibleChannels.take(400)) {
      if (c.epgId != null && programmesFor(c).isEmpty) unawaited(guideFor(c).then((_) {}));
    }
    Timer(const Duration(seconds: 3), notifyListeners);
  }

  /// Every minute: VPN state, the shared stream, and favourites changed on
  /// other devices.
  void _startStatus() {
    _statusTimer ??= Timer.periodic(const Duration(minutes: 1), (_) => _refreshStatus());
  }

  Future<void> _refreshStatus() async {
    final s = source;
    if (s is! ServerSource || signedIn != true) return;
    try {
      await s.refreshStatus();
      if (switchingService) return; // a switch is already being handled
      if (_loadedService != null && serviceId != _loadedService) {
        // Another device switched service: follow it.
        await _afterServiceChange();
        return;
      }
      await _syncSharedPrefs();
      notifyListeners();
    } on NeedsLogin {
      signedIn = false;
      notifyListeners();
    } catch (_) {}
  }

  /// Switches every device to IPTV service [id]. Returns an error or null.
  /// Picking again while a switch is under way is fine: the latest pick wins.
  Future<String?> switchService(String id) async {
    if (id == serviceId && !switchingService) return null;
    final s = source;
    if (s is! ServerSource) return null;
    final token = ++_switchToken;
    switchingService = true;
    notifyListeners();
    try {
      playback.stop();
      s.status = await ServerApi.switchSource(id);
      if (token != _switchToken) return null; // a newer pick took over
      await _afterServiceChange(token);
      return null;
    } on NeedsLogin {
      signedIn = false;
      return null;
    } catch (e) {
      return token == _switchToken ? describeError(e) : null;
    } finally {
      if (token == _switchToken) {
        switchingService = false;
        notifyListeners();
      }
    }
  }

  int _switchToken = 0;

  /// Adds a service on the server and switches to it. Returns an error or null.
  Future<String?> addService(Map<String, String> fields) async {
    final s = source;
    if (s is! ServerSource) return 'Not connected to the server.';
    try {
      final j = await ServerApi.addSource(fields);
      if (j['error'] != null) return '${j['error']}';
      final id = '${j.remove('id')}';
      s.status = j;
      notifyListeners();
      return await switchService(id);
    } on NeedsLogin {
      signedIn = false;
      notifyListeners();
      return null;
    } catch (e) {
      return describeError(e);
    }
  }

  /// Removes a service added from the app. Returns an error or null.
  Future<String?> removeService(String id) async {
    final s = source;
    if (s is! ServerSource) return null;
    try {
      final before = serviceId;
      final j = await ServerApi.removeSource(id);
      if (j['error'] != null) return '${j['error']}';
      s.status = j;
      if (serviceId != before) {
        await _afterServiceChange();
      } else {
        notifyListeners();
      }
      return null;
    } on NeedsLogin {
      signedIn = false;
      notifyListeners();
      return null;
    } catch (e) {
      return describeError(e);
    }
  }

  /// A different service's channels: start from All channels with its own
  /// favourites. While the server loads that service's list, only its cheap
  /// status is checked (every 2 s, up to ~90 s); then the list is fetched once.
  Future<void> _afterServiceChange([int? token]) async {
    final mine = token ?? ++_switchToken;
    final s = source;
    if (s is! ServerSource) return;
    // Claim the change now, so the minute-by-minute status check doesn't start
    // a second one while this is running.
    _loadedService = serviceId;
    switchingService = true;
    playback.stop();
    selectedCategory = allId;
    _prefs.setString('category', allId);
    favorites.clear();
    favCategories.clear();
    _guideTimer?.cancel();
    _guidePending = false;
    guideGroups = const [];
    shows.clear();
    _reminders.clear();
    airings = const {};
    _fullGuide = const {};
    pictures.clear();
    _guide.clear();
    library = null;
    error = null;
    loading = true;
    notifyListeners();
    try {
      for (var i = 0; i < 45 && serverStatus['loading'] == true; i++) {
        await Future<void>.delayed(const Duration(seconds: 2));
        if (mine != _switchToken) return;
        try {
          await s.refreshStatus();
        } on NeedsLogin {
          rethrow;
        } catch (_) {}
        if (serviceId != _loadedService) {
          // Switched again on another device meanwhile: follow that instead.
          _loadedService = serviceId;
        }
      }
      if (mine != _switchToken) return;
      await reload();
    } on NeedsLogin {
      signedIn = false;
    } finally {
      if (token == null && mine == _switchToken) switchingService = false;
      notifyListeners();
    }
  }

  /// Signs in to the Lumen TV server. Returns an error or null. The TV and
  /// desktop apps also say which server ([address]).
  Future<String?> signIn(String user, String password, {String? address}) async {
    if (!kIsWeb) {
      final base = ServerApi.parseAddress(address ?? '');
      if (base == null) return 'Enter the server address, like tv.example.com.';
      ServerApi.configure(base, null);
    }
    final err = await ServerApi.signIn(user, password);
    if (err != null) return err;
    if (!kIsWeb) {
      await _prefs.setString('serverUrl', ServerApi.base.toString());
      await _prefs.setString('serverCookie', ServerApi.cookie!);
    }
    pictures.clear();
    source = ServerSource();
    playback.direct = false;
    _loadLocalFavourites();
    signedIn = true;
    _startStatus();
    notifyListeners();
    await reload();
    return null;
  }

  /// Signs in straight to an Xtream provider, without the Lumen TV server
  /// (for people who don't use it). The login is checked by loading the
  /// channel list, and kept on this device only. Returns an error or null.
  Future<String?> signInDirect(String server, String user, String password) async {
    if (kIsWeb) return 'The website only works through the Lumen TV server.';
    if (server.trim().isEmpty || user.isEmpty || password.isEmpty) {
      return 'Enter the server address, username and password.';
    }
    final x = XtreamSource(server: server, username: user, password: password);
    final Library lib;
    try {
      lib = await x.load();
    } catch (e) {
      return describeError(e);
    }
    if (lib.channels.isEmpty) return 'That login has no live channels.';
    await _prefs.setString(_directKey, jsonEncode(x.toJson()));
    await _prefs.remove('serverCookie');
    ServerApi.configure(null, null);
    playback.stop();
    playback.direct = true;
    pictures.clear();
    source = x;
    _loadLocalFavourites();
    signedIn = true;
    notifyListeners();
    await reload();
    return null;
  }

  Future<void> signOut() async {
    playback.stop();
    pictures.clear();
    if (direct) {
      await _prefs.remove(_directKey);
      source = ServerSource();
      playback.direct = false;
      signedIn = false;
      library = null;
      _fullGuide = const {};
      _guide.clear();
      notifyListeners();
      return;
    }
    await ServerApi.signOut();
    if (!kIsWeb) await _prefs.remove('serverCookie');
    signedIn = false;
    library = null;
    notifyListeners();
  }

  /// Channel and programme search (done by the server).
  Future<(List<Channel>, List<ProgrammeHit>)> search(String q) async {
    final s = source;
    if (s is ServerSource) {
      final (ids, progs) = await s.search(q);
      return (
        [
          for (final id in ids)
            if (_byId[id] != null) _byId[id]!
        ],
        programmeHits(progs, _byId)
      );
    }
    final index = _searchIndex ??= [
      for (final c in channelsFor(allId)) SearchableChannel(c, categoryName(c.categoryId)),
    ];
    final chans = [for (final h in searchChannels(q, index, favourites: favorites)) h.channel];
    final progs = searchProgrammes(
      q,
      [
        for (final e in index)
          if (programmesFor(e.channel).isNotEmpty) (e.channel, programmesFor(e.channel)),
      ],
      DateTime.now(),
    );
    return (chans, progs);
  }

  /// The channels the guide and lists show for the selected group
  /// (all channels if the group is empty, e.g. no favourites yet).
  List<Channel> get visibleChannels {
    final l = channelsFor(selectedCategory);
    return l.isNotEmpty ? l : channelsFor(allId);
  }

  void tune(Channel ch, List<Channel> within) {
    playback.play(ch, within);
    _prefs.setString('lastChannel', ch.id);
    // Flicking past a channel isn't watching it.
    _recentTimer?.cancel();
    _recentTimer = Timer(const Duration(seconds: 15), () {
      if (playback.current?.id == ch.id) _addRecent(ch.id);
    });
  }

  // --------------------------------------------------- recently watched, topics

  static const _maxRecent = 20;
  final List<String> _recent = []; // newest first
  Timer? _recentTimer;

  /// The list as it was when opened, so rows don't move while it's on screen.
  List<Channel> _recentShown = const [];
  String get _recentKey => direct ? 'directRecent' : 'recentChannels';

  /// Channels watched on this device, newest first.
  List<Channel> get recentChannels => [
        for (final id in _recent)
          if (_byId[id] != null) _byId[id]!
      ];

  void _addRecent(String id) {
    final first = _recentShown.isEmpty;
    _recent
      ..remove(id)
      ..insert(0, id);
    if (_recent.length > _maxRecent) _recent.removeLast();
    _prefs.setStringList(_recentKey, _recent);
    if (first) {
      _recentShown = recentChannels;
      notifyListeners();
    }
  }

  /// The channel watched before the one playing.
  Channel? get lastChannel => recentChannels.where((c) => c.id != playback.current?.id).firstOrNull;

  /// What Home suggests. Made afresh on each call.
  List<Channel> suggestions() {
    final lib = library;
    if (lib == null) return const [];
    final now = DateTime.now();
    return suggestChannels(lib, topics,
        favourites: favorites.toList(),
        recent: _recent,
        pinnedGroups: favCategories.toList(),
        showing: [
          for (final a in upcoming)
            if (a.programme.isLiveAt(now)) a.channel
        ]);
  }

  Map<Topic, List<Channel>>? _topics;

  /// Sports, news... from every group. Worked out once per channel list, so
  /// the order doesn't change while you're in it.
  Map<Topic, List<Channel>> get topics {
    final lib = library;
    if (lib == null) return const {};
    return _topics ??=
        topicsOf(lib, likedChannels: {...favorites, ..._recent}, pinnedGroups: favCategories);
  }

  // ------------------------------------------------------ My Shows, reminders

  /// Followed shows by name, oldest first; shared by every device, like favourites.
  final List<String> shows = [];
  final Map<String, Reminder> _reminders = {};
  String get _showsKey => direct ? 'directShows' : 'shows';
  String get _remindersKey => direct ? 'directReminders' : 'reminders';

  /// When followed shows are on (next 24 hours), by show.
  Map<String, List<Airing>> airings = const {};
  bool showsLoading = false;
  DateTime? _showsAt;
  int _showsToken = 0;

  List<Reminder> get reminders =>
      _reminders.values.toList()..sort((a, b) => a.start.compareTo(b.start));

  /// A setting kept elsewhere changed.
  void settingsChanged() => notifyListeners();

  Channel? channelById(String id) => _byId[id];

  bool follows(String title) => shows.any((s) => isShow(s, title));

  /// Every followed show's next showings together, soonest first.
  List<Airing> get upcoming {
    final now = DateTime.now();
    return [
      for (final l in airings.values)
        for (final a in l)
          if (a.programme.end.isAfter(now)) a
    ]..sort((a, b) => a.programme.start.compareTo(b.programme.start));
  }

  void toggleShow(String title) {
    final had = shows.where((s) => isShow(s, title)).toList();
    if (had.isNotEmpty) {
      shows.removeWhere(had.contains);
      airings = {...airings}..removeWhere((k, _) => had.contains(k));
    } else {
      // What the server will keep of a very long title.
      shows.add(unpackTitle(packTitle(title)) ?? title);
    }
    _saveShows();
    notifyListeners();
    final on = had.isEmpty;
    if (on) unawaited(refreshShows());
    if (!direct) {
      unawaited(_pushShared(
          'shows',
          [
            for (final t in on ? [shows.last] : had) packTitle(t)
          ],
          on));
    }
  }

  bool hasReminder(Channel c, Programme p) =>
      _reminders.containsKey(Reminder(p.start, c.id, p.title).id);

  void toggleReminder(Channel c, Programme p) =>
      _setReminder(Reminder(p.start, c.id, p.title), !hasReminder(c, p));

  void removeReminder(Reminder r) => _setReminder(r, false);

  void _setReminder(Reminder r, bool on) {
    on ? _reminders[r.id] = r : _reminders.remove(r.id);
    _saveShows();
    notifyListeners();
    if (!direct) unawaited(_pushShared('reminders', [r.id], on));
  }

  void _saveShows() {
    _prefs.setStringList(_showsKey, [for (final s in shows) packTitle(s)]);
    _prefs.setStringList(_remindersKey, _reminders.keys.toList());
  }

  void _setShows(Iterable<String> packed, Iterable<String> reminderIds) {
    shows
      ..clear()
      ..addAll([for (final p in packed) unpackTitle(p)].nonNulls);
    _reminders
      ..clear()
      ..addEntries([
        for (final id in reminderIds)
          if (Reminder.parse(id) case final r?) MapEntry(id, r),
      ]);
  }

  void _loadShows() => _setShows(
      _prefs.getStringList(_showsKey) ?? const [], _prefs.getStringList(_remindersKey) ?? const []);

  /// Shows and reminders from the server (older servers don't have them:
  /// then they stay on this device).
  void _applyShows(Map<String, dynamic> j) {
    final s = j['shows'], r = j['reminders'];
    if (s is! List || r is! List) return;
    final packed = [for (final v in s) '$v'], ids = [for (final v in r) '$v'];
    if (listEquals(packed, [for (final x in shows) packTitle(x)]) &&
        setEquals(ids.toSet(), _reminders.keys.toSet())) {
      return;
    }
    final more = packed.length > shows.length;
    _setShows(packed, ids);
    _saveShows();
    notifyListeners();
    if (more) unawaited(refreshShows());
  }

  /// How likely the viewer wants a channel over others showing the same:
  /// favourites, then recently watched, then their usual region.
  int Function(Channel) _channelRank() {
    final fav = favorites.toSet();
    final region = <String, int>{};
    for (final id in [...fav, ..._recent]) {
      final r = regionOf(categoryName(_byId[id]?.categoryId ?? ''));
      if (r.isNotEmpty) region[r] = (region[r] ?? 0) + 1;
    }
    return (c) =>
        (fav.contains(c.id) ? 100000 : 0) +
        (_recent.contains(c.id) ? 50000 : 0) +
        (region[regionOf(categoryName(c.categoryId))] ?? 0);
  }

  /// Finds games, pictures and what's popular when there's no server to do it.
  late final LocalNow local = LocalNow(this, _prefs);

  /// Replaceable for tests: what's on now, from the server if there is one
  /// (null: it can't tell).
  late Future<Map<String, dynamic>?> Function() askOnNow = () async {
    if (direct) return local.onNow();
    final r = await http
        .get(ServerApi.url('/api/now'), headers: ServerApi.headers)
        .timeout(const Duration(seconds: 20));
    return r.statusCode == 200 ? jsonDecode(r.body) as Map<String, dynamic> : null;
  };

  /// Games, films and shows on now for Home. Null: not known.
  Future<OnNow?> onNow() async {
    if (source is! ServerSource && !direct) return null;
    try {
      final j = await askOnNow();
      return j == null ? null : OnNow.parse(j, _byId, _channelRank());
    } catch (_) {
      return null;
    }
  }

  /// Replaceable for tests.
  late Future<Map<String, dynamic>?> Function() askScores = () async {
    if (direct) return local.scoresNow();
    final r = await http
        .get(ServerApi.url('/api/scores'), headers: ServerApi.headers)
        .timeout(const Duration(seconds: 15));
    return r.statusCode == 200 ? jsonDecode(r.body) as Map<String, dynamic> : null;
  };

  /// The latest scores of the games [onNow] gave, by name. Null: not known.
  Future<Map<String, GameScore>?> scoresNow() async {
    if (source is! ServerSource && !direct) return null;
    try {
      final j = (await askScores())?['scores'] as Map?;
      return j == null
          ? null
          : {
              for (final e in j.entries)
                if (GameScore.parse(e.value) case final s?) '${e.key}': s
            };
    } catch (_) {
      return null; // an older server, or no connection
    }
  }

  /// Pictures for what's on.
  late final PictureStore pictures = PictureStore()
    ..ask = (b) => direct ? local.pictures(b) : PictureStore.post(b);

  /// The picture for [p] on [c]; without a programme, for what [c] plays
  /// around the clock, or for [show]. Null until it's known.
  ShowArt? artFor(Channel? c, Programme? p, {String? show}) {
    if (source is! ServerSource && !direct) return null;
    if (c != null && p != null) return pictures.of(c, p);
    final name = show ?? (c == null ? null : nonStop?.showOn(c));
    return name == null || name.isEmpty ? null : pictures.ofShow(name);
  }

  (Library, NonStopChannels)? _nonStop;

  /// The channels that play one show around the clock, by show.
  NonStopChannels? get nonStop {
    final lib = library;
    if (lib == null) return null;
    if (!identical(_nonStop?.$1, lib)) _nonStop = (lib, NonStopChannels(lib));
    return _nonStop!.$2;
  }

  /// Every channel showing [title] now, best first, then later showings.
  Future<List<Airing>> airingsOf(String title) async {
    try {
      final (_, hits) = await search(title.length > 100 ? title.substring(0, 100) : title);
      final now = DateTime.now();
      final rank = _channelRank();
      final seen = <String>{};
      final all = [
        for (final h in hits)
          if (h.programme.end.isAfter(now) &&
              isShow(title, h.programme.title) &&
              seen.add('${h.channel.id} ${h.programme.start.millisecondsSinceEpoch}'))
            Airing(h.channel, h.programme),
      ];
      final ranks = {for (final a in all) a.channel.id: rank(a.channel)};
      all.sort((a, b) {
        final la = a.programme.isLiveAt(now), lb = b.programme.isLiveAt(now);
        if (la != lb) return la ? -1 : 1;
        final t = la ? 0 : a.programme.start.compareTo(b.programme.start);
        return t != 0 ? t : ranks[b.channel.id]!.compareTo(ranks[a.channel.id]!);
      });
      return all;
    } on NeedsLogin {
      signedIn = false;
      notifyListeners();
      return const [];
    } catch (_) {
      return const [];
    }
  }

  /// Looks up when followed shows are on.
  Future<void> refreshShows() async {
    final token = ++_showsToken;
    _showsAt = DateTime.now();
    if (shows.isEmpty) {
      if (airings.isNotEmpty) {
        airings = const {};
        notifyListeners();
      }
      return;
    }
    showsLoading = true;
    notifyListeners();
    final found = <String, List<Airing>>{};
    final rank = _channelRank();
    try {
      for (final show in shows.take(60).toList()) {
        try {
          final (_, hits) = await search(show.length > 100 ? show.substring(0, 100) : show);
          if (token != _showsToken) return;
          found[show] = pickAirings([
            for (final h in hits)
              if (isShow(show, h.programme.title)) Airing(h.channel, h.programme),
          ], DateTime.now(), rank);
        } on NeedsLogin {
          signedIn = false;
          return;
        } catch (_) {
          found[show] = airings[show] ?? const []; // keep what was known
        }
      }
      airings = {
        for (final s in shows)
          if (found[s] != null) s: found[s]!
      };
    } finally {
      if (token == _showsToken) {
        showsLoading = false;
        notifyListeners();
      }
    }
  }

  /// A reminder to show now, for the frame around the pages.
  final ValueNotifier<Reminder?> dueReminder = ValueNotifier(null);
  final Set<String> _reminded = {};
  Timer? _reminderTimer;

  void _startReminders() {
    _reminderTimer ??= Timer.periodic(const Duration(seconds: 10), (_) => checkReminders());
  }

  void checkReminders() {
    if (signedIn != true) return;
    final t = DateTime.now();
    if (shows.isNotEmpty &&
        library != null &&
        t.difference(_showsAt ?? t) > const Duration(minutes: 20)) {
      unawaited(refreshShows());
    }
    for (final r in reminders) {
      if (r.isOverAt(t)) {
        removeReminder(r);
      } else if (r.dueAt(t) && dueReminder.value == null && _byId[r.channelId] != null) {
        if (!_reminded.add(r.id)) continue;
        if (playback.current?.id == r.channelId) continue; // already there
        dueReminder.value = r;
      }
    }
  }

  /// On startup, start the last-watched channel in the preview window.
  void _resumeLastChannel() {
    // Browsers block autoplay with sound until you click, so the web build waits.
    if (kIsWeb || playback.current != null) return;
    final id = _prefs.getString('lastChannel');
    if (id == null) return;
    var list = visibleChannels;
    var ch = list.where((c) => c.id == id).firstOrNull;
    if (ch == null) {
      list = channelsFor(allId);
      ch = list.where((c) => c.id == id).firstOrNull;
    }
    if (ch != null) playback.play(ch, list);
  }

  void toggleFavorite(Channel c) {
    final on = !favorites.remove(c.id);
    if (on) favorites.add(c.id);
    _prefs.setStringList(_favKey, favorites.toList());
    notifyListeners();
    if (!direct) unawaited(_pushShared('favorites', [c.id], on));
  }

  Future<void> _loadFullGuide() async {
    final s = source, lib = library;
    if (s == null || lib == null) return;
    final url = s.guideUrl(lib);
    final ids = {
      for (final c in lib.channels)
        if (c.epgId != null) c.epgId!.toLowerCase()
    };
    if (url == null || ids.isEmpty) return;
    final token = ++_guideToken;
    guideLoading = true;
    guideError = null;
    notifyListeners();
    try {
      final (g, first) = await loadGuideAndGames(url, ids);
      if (token != _guideToken) return;
      local.games.remember(first, DateTime.now());
      _fullGuide = g;
      _guide.clear();
    } catch (e) {
      if (token == _guideToken) guideError = describeError(e);
    } finally {
      if (token == _guideToken) {
        guideLoading = false;
        notifyListeners();
      }
    }
  }

  /// Whatever guide data is already in memory for [c]; never fetches.
  List<Programme> programmesFor(Channel c) {
    final id = c.epgId?.toLowerCase();
    final full = id == null ? null : _fullGuide[id];
    if (full != null && full.isNotEmpty) return full;
    return _guide[c.id]?.items ?? const [];
  }

  Programme? nowOn(Channel c, DateTime t) {
    for (final p in programmesFor(c)) {
      if (p.isLiveAt(t)) return p;
    }
    return null;
  }

  Future<List<Programme>> guideFor(Channel c) async {
    final id = c.epgId?.toLowerCase();
    final full = id == null ? null : _fullGuide[id];
    if (full != null && full.isNotEmpty) return full;
    final hit = _guide[c.id];
    if (hit != null && DateTime.now().difference(hit.at) < const Duration(minutes: 10)) {
      return hit.items;
    }
    final s = source;
    if (s == null) return const [];
    try {
      final items = tidyProgrammes(await s.guideFor(c));
      _guide[c.id] = _GuideEntry(DateTime.now(), items);
      return items;
    } on NeedsLogin {
      signedIn = false;
      notifyListeners();
      return const [];
    } catch (_) {
      return const [];
    }
  }
}

class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child})
      : super(notifier: state);

  /// Rebuilds the caller when state changes.
  static AppState of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;

  /// No rebuild dependency; for callbacks.
  static AppState read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AppScope>()!.notifier!;
}
