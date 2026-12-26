import 'dart:async';
import 'dart:io';

import 'package:lumen_core/log.dart' as core;
import 'package:lumen_server/api.dart';
import 'package:lumen_server/auth.dart';
import 'package:lumen_server/catalog.dart';
import 'package:lumen_server/config.dart';
import 'package:lumen_server/services.dart';
import 'package:lumen_server/streams.dart';
import 'package:shelf/shelf_io.dart' as io;

Future<void> main() async {
  core.log = log;
  final cfg = Config.fromEnvironment();
  for (final d in [cfg.hlsDir, cfg.cacheDir, cfg.dataDir]) {
    await Directory(d).create(recursive: true);
  }
  // Leftover segments from a previous run.
  await for (final e in Directory(cfg.hlsDir).list()) {
    await e.delete(recursive: true);
  }

  final vpn = VpnCheck();
  final streams = StreamManager(hlsRoot: cfg.hlsDir, start: ffmpegStarter(cfg.ffmpeg))..startSweeper();
  final services = Services(cfg.sources,
      cacheDir: cfg.cacheDir, dataDir: cfg.dataDir, streams: streams, tmdbKey: cfg.tmdbKey);
  await services.load();
  log('services: ${cfg.sources.map((s) => s.name).join(', ')}; '
      'watching ${services.activeConfig.name}');
  final api = Api(
    auth: Auth(user: cfg.appUser, password: cfg.appPassword, secret: cfg.sessionSecret),
    services: services,
    streams: streams,
    vpn: vpn,
    requireMullvad: cfg.requireMullvad,
    webDir: cfg.webDir,
    ffmpeg: cfg.ffmpeg,
  );

  final server = await io.serve(api.handler, InternetAddress.anyIPv4, cfg.port);
  server.autoCompress = true;
  log('Lumen TV listening on :${cfg.port}');

  if (cfg.requireMullvad) {
    await vpn.run();
    Timer.periodic(const Duration(minutes: 5), (_) => vpn.run());
  }
  unawaited(services.catalog.refresh());
  Timer.periodic(cfg.refreshEvery, (_) => services.catalog.refresh());

  for (final sig in [ProcessSignal.sigint, ProcessSignal.sigterm]) {
    sig.watch().listen((_) async {
      log('shutting down');
      await streams.shutdown();
      await services.flush();
      await server.close(force: true);
      exit(0);
    });
  }
}
