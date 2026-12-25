/// When a movie player should quietly pick up again by itself, and when to
/// give up and tell the viewer.
class VodRecovery {
  static const maxTries = 3;
  int _tries = 0;
  Duration _at = Duration.zero;

  /// Something new was opened, or the viewer asked to try again.
  void reset() => _tries = 0;

  /// Playback broke at [position]: how long to wait before starting it again
  /// there, or null to give up.
  Duration? next(Duration position) {
    if (_tries >= maxTries) return null;
    _at = position;
    return Duration(seconds: _tries++ * 2);
  }

  /// It is playing: after half a minute the last trouble is behind us.
  void playedTo(Duration position) {
    if (_tries > 0 && position - _at > const Duration(seconds: 30)) _tries = 0;
  }

  /// "The end" well before the end means the connection was lost.
  static bool endedEarly(Duration position, Duration duration) =>
      duration > Duration.zero &&
      duration - position > const Duration(seconds: 60) &&
      position.inMilliseconds < duration.inMilliseconds * 0.95;
}
