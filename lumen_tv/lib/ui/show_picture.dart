import 'package:flutter/material.dart';

import '../app_state.dart';
import '../models.dart';
import '../on_now.dart' show GameScore;
import '../pictures.dart';
import '../vod/vod_data.dart';
import 'tv_widgets.dart';
import 'vod_widgets.dart';

/// A picture of what's on a channel (or of a show by name), filling its
/// space: the show's picture, or the teams playing. [fallback] until it's
/// there, and when there is none.
class ShowPicture extends StatelessWidget {
  final Channel? channel;
  final Programme? programme;

  /// Looked up by name when there's no [programme].
  final String? show;
  final Widget fallback;
  final int cacheWidth;

  /// Room kept free under the teams' logos.
  final double under;

  const ShowPicture(
      {super.key,
      this.channel,
      this.programme,
      this.show,
      required this.fallback,
      this.cacheWidth = 560,
      this.under = 0});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.read(context);
    return ListenableBuilder(
      listenable: app.pictures,
      builder: (context, _) {
        final art = app.artFor(channel, programme, show: show);
        if (art == null) return fallback;
        if (art.teams.length == 2) return GamePicture(art.teams[0], art.teams[1], under: under);
        if (art.picture != null) {
          return Artwork(art.picture,
              alignment: const Alignment(0, -0.4), cacheWidth: cacheWidth, fallback: fallback);
        }
        if (art.league != null) return _League(art.league!);
        return fallback;
      },
    );
  }
}

/// What stands in for a picture: the channel's logo on a soft gradient.
class LogoBackdrop extends StatelessWidget {
  final Channel? channel;
  final double size;
  const LogoBackdrop(this.channel, {super.key, this.size = 72});

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF1E3A40), Ui.raised]),
        ),
        child: Center(
          child: channel != null
              ? ChannelLogo(channel!.logo, size: size)
              : Icon(Icons.tv_rounded, size: size * 0.6, color: Ui.faint),
        ),
      );
}

class _League extends StatelessWidget {
  final String logo;
  const _League(this.logo);

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: const Color(0xFF18202E),
        child: FractionallySizedBox(
          heightFactor: 0.66,
          widthFactor: 0.66,
          child: Artwork(logo, fit: BoxFit.contain, cacheWidth: 240, fallback: const SizedBox()),
        ),
      );
}

/// Two teams: each half in a team's colour, with its logo.
class GamePicture extends StatelessWidget {
  final TeamArt a, b;
  final double under;
  const GamePicture(this.a, this.b, {this.under = 0});

  /// Dark enough for the logos made for dark screens and white text.
  static Color _tint(int? rgb) => rgb == null
      ? const Color(0xFF232C3D)
      : Color.lerp(Color(0xFF000000 | rgb), const Color(0xFF080B11), 0.42)!;

  Widget _half(TeamArt t) => Expanded(
        child: ColoredBox(
          color: _tint(t.color),
          child: Padding(
            padding: EdgeInsets.only(top: under / 4, bottom: under),
            child: FractionallySizedBox(
              widthFactor: 0.74,
              heightFactor: under > 0 ? 0.8 : 0.62,
              // Not over a stand-in: logos are see-through.
              child: Image.network(t.logo,
                  headers: imageHeaders(t.logo),
                  fit: BoxFit.contain,
                  cacheWidth: 240,
                  errorBuilder: (_, __, ___) => Center(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(t.name.split(' ').last,
                              style: const TextStyle(fontWeight: FontWeight.w800)),
                        ),
                      )),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [_half(a), const SizedBox(width: 2, child: ColoredBox(color: Ui.bg)), _half(b)]);
}

/// A game's score over its picture: each team's points under its logo, and how
/// far the game is in the corner.
class _ScoreOver extends StatelessWidget {
  final GameScore score;
  final Channel? channel;
  final Programme? programme;
  const _ScoreOver(this.score, this.channel, this.programme);

  @override
  Widget build(BuildContext context) {
    final app = AppScope.read(context);
    final playing = score.state == 'in';
    final tag = score.state == 'pre' ? 'Starts ${hm(score.start)}' : score.detail;
    return Stack(fit: StackFit.expand, children: [
      if (score.state != 'pre')
        Align(
          alignment: Alignment.bottomCenter,
          child: Container(
            height: 66,
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
            alignment: Alignment.bottomCenter,
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: [0, 0.45],
                  colors: [Color(0x00080B11), Color(0xD9080B11)]),
            ),
            child: ListenableBuilder(
              listenable: app.pictures,
              builder: (context, _) {
                final l = score.inOrder(
                    [for (final t in app.artFor(channel, programme)?.teams ?? const []) t.name]);
                final a = int.tryParse(l[0].$3) ?? 0, b = int.tryParse(l[1].$3) ?? 0;
                return Row(children: [_side(l[0], a >= b), const SizedBox(width: 8), _side(l[1], b >= a)]);
              },
            ),
          ),
        ),
      if (tag.isNotEmpty)
        Positioned(
          left: 8,
          top: 8,
          right: 44,
          child: Align(
            alignment: Alignment.topLeft,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                  color: playing ? Ui.live : const Color(0xCC080B11),
                  borderRadius: BorderRadius.circular(5)),
              child: Text(tag,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
            ),
          ),
        ),
    ]);
  }

  Widget _side((String, String, String) t, bool ahead) => Expanded(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text.rich(TextSpan(children: [
            TextSpan(
                text: '${t.$2}  ',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Color(0xFFD5DAE3))),
            TextSpan(
                text: t.$3,
                style: TextStyle(
                    fontSize: 23,
                    height: 1.1,
                    fontWeight: FontWeight.w800,
                    color: ahead ? Ui.text : const Color(0xFFAEB6C4))),
          ])),
        ),
      );
}

/// A wide picture with the show's name and when it's on underneath.
class ShowTile extends StatelessWidget {
  final FocusNode? node;
  final String title;
  final String sub;
  final VodTitle? art;
  final String? show;
  final Channel? channel;
  final Programme? programme;
  final bool live;
  final double? progress;

  /// A game's.
  final GameScore? score;
  final bool bell;

  /// It's the channel being watched.
  final bool playing;
  final double? width;
  final ValueChanged<bool>? onFocusChange;
  final VoidCallback onSelect;
  final VoidCallback onLongSelect;

  const ShowTile({
    super.key,
    this.node,
    this.width,
    this.playing = false,
    this.onFocusChange,
    required this.title,
    required this.sub,
    this.art,
    this.show,
    required this.channel,
    this.programme,
    this.live = false,
    this.progress,
    this.score,
    this.bell = false,
    required this.onSelect,
    required this.onLongSelect,
  });

  static double widthFor(BuildContext context) => isCompact(context) ? 220 : 268;

  @override
  Widget build(BuildContext context) {
    final w = width ?? widthFor(context), h = w * 9 / 16;
    final picture = art?.backdrop ?? art?.poster;
    return SizedBox(
      width: w,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        LiftCard(
          width: w,
          height: h,
          lift: 1.05,
          focusNode: node,
          onFocusChange: onFocusChange,
          onSelect: onSelect,
          onLongSelect: onLongSelect,
          child: Stack(fit: StackFit.expand, children: [
            ShowPicture(
              channel: channel,
              programme: programme,
              show: show,
              under: score == null || score!.state == 'pre' ? 0 : 42,
              fallback: Artwork(picture,
                  alignment: art?.backdrop != null ? Alignment.center : const Alignment(0, -0.6),
                  cacheWidth: 560,
                  fallback: LogoBackdrop(channel)),
            ),
            if (score != null) _ScoreOver(score!, channel, programme),
            if (live)
              Positioned(
                left: 10,
                top: 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(color: Ui.live, borderRadius: BorderRadius.circular(5)),
                  child: const Text('LIVE',
                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800)),
                ),
              ),
            if (bell || playing)
              Positioned(
                right: 8,
                top: 8,
                child: Container(
                  padding: const EdgeInsets.all(5),
                  decoration: const BoxDecoration(color: Color(0xB3080B11), shape: BoxShape.circle),
                  child: Icon(
                      playing ? Icons.volume_up_rounded : Icons.notifications_active_rounded,
                      size: 16,
                      color: accent),
                ),
              ),
            if (progress != null)
              Positioned(left: 10, right: 10, bottom: 8, child: ProgressLine(progress!, height: 4)),
          ]),
        ),
        const SizedBox(height: 11),
        Text(title,
            maxLines: 1, overflow: TextOverflow.ellipsis, style: Ui.label.copyWith(fontSize: 16)),
        const SizedBox(height: 2),
        Text(sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Ui.caption.copyWith(fontSize: 13, color: live ? accent : Ui.dim)),
      ]),
    );
  }
}
