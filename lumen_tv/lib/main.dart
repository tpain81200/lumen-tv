import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:go_router/go_router.dart';
import 'package:media_kit/media_kit.dart';

import 'app_state.dart';
import 'desktop_window.dart';
import 'device.dart';
import 'router.dart';
import 'tv_home.dart';
import 'ui/tv_widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  usePathUrlStrategy(); // /channels instead of /#/channels
  // Opening the player shows /watch, so the browser's Back button closes it.
  GoRouter.optionURLReflectsImperativeAPIs = true;
  if (!kIsWeb) MediaKit.ensureInitialized();
  await Device.init(); // TVs: landscape, full screen. Phones: rotate freely.

  await DesktopWindow.init();
  final state = AppState();
  await state.init();
  runApp(AppScope(state: state, child: const LumenApp()));
}

class LumenApp extends StatefulWidget {
  const LumenApp({super.key});

  @override
  State<LumenApp> createState() => _LumenAppState();
}

class _LumenAppState extends State<LumenApp> {
  late final GoRouter _router = buildRouter(AppScope.read(context));

  /// Android TV: favourite channels on the home screen.
  TvHome? _tvHome;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_tvHome == null) unawaited((_tvHome = TvHome(AppScope.read(context), _router)).start());
  }

  @override
  void dispose() {
    _tvHome?.dispose();
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: 'Lumen TV',
      debugShowCheckedModeBanner: false,
      routerConfig: _router,
      theme: ThemeData(
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(seedColor: accent, brightness: Brightness.dark),
        scaffoldBackgroundColor: background,
        useMaterial3: true,
      ),
      shortcuts: {
        ...WidgetsApp.defaultShortcuts,
        const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
        // Browsers default the arrow keys to scrolling the page; this app is
        // driven like a TV, so arrows move the selection everywhere.
        const SingleActivator(LogicalKeyboardKey.arrowUp):
            const DirectionalFocusIntent(TraversalDirection.up),
        const SingleActivator(LogicalKeyboardKey.arrowDown):
            const DirectionalFocusIntent(TraversalDirection.down),
        const SingleActivator(LogicalKeyboardKey.arrowLeft):
            const DirectionalFocusIntent(TraversalDirection.left),
        const SingleActivator(LogicalKeyboardKey.arrowRight):
            const DirectionalFocusIntent(TraversalDirection.right),
      },
      builder: (context, child) =>
          _TvScale(child: _PipFrame(child: _DesktopFrame(child: child!))),
    );
  }
}

/// Android TV boxes report a small screen (the Shield: 960×540 at 1080p), so
/// the app came out phone-sized. On TVs, lay the app out on a wider canvas
/// and shrink it to fit the screen, so it looks like a TV interface.
class _TvScale extends StatelessWidget {
  final Widget child;
  const _TvScale({required this.child});

  /// The layout width the app gets on a TV, in logical pixels.
  static const tvWidth = 1280.0;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    if (!Device.isTv || mq.size.width <= 0 || mq.size.width >= tvWidth) return child;
    final k = mq.size.width / tvWidth; // < 1: how much smaller everything gets
    final size = mq.size / k;
    return ClipRect(
      child: FittedBox(
        fit: BoxFit.fill,
        alignment: Alignment.topLeft,
        child: SizedBox.fromSize(
          size: size,
          child: MediaQuery(
            data: mq.copyWith(
              size: size,
              devicePixelRatio: mq.devicePixelRatio * k,
              padding: mq.padding / k,
              viewPadding: mq.viewPadding / k,
              viewInsets: mq.viewInsets / k,
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Phones: in the floating picture-in-picture window, show only the video.
/// The app stays underneath (hidden), so it's all still there when you come back.
class _PipFrame extends StatelessWidget {
  final Widget child;
  const _PipFrame({required this.child});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: Device.inPip,
        builder: (context, pip, _) => Stack(fit: StackFit.expand, children: [
          Offstage(offstage: pip, child: TickerMode(enabled: !pip, child: child)),
          if (pip) ColoredBox(color: Colors.black, child: AppScope.read(context).playback.view()),
        ]),
      );
}

/// While the Linux window is maximized its title bar is hidden; a thin strip
/// along the top edge lets you drag it back down (or double-click to restore).
class _DesktopFrame extends StatelessWidget {
  final Widget child;
  const _DesktopFrame({required this.child});

  @override
  Widget build(BuildContext context) {
    if (!DesktopWindow.supported) return child;
    return ValueListenableBuilder<bool>(
      valueListenable: DesktopWindow.maximized,
      builder: (context, maximized, _) => ValueListenableBuilder<bool>(
        valueListenable: DesktopWindow.fullscreen,
        builder: (context, fullscreen, _) => Stack(children: [
          child,
          if (maximized && !fullscreen)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: 8,
              child: MouseRegion(
                cursor: SystemMouseCursors.move,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanStart: (_) => DesktopWindow.startDrag(),
                  onDoubleTap: DesktopWindow.toggleMaximize,
                ),
              ),
            ),
        ]),
      ),
    );
  }
}
