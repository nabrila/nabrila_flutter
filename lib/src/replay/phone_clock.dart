/// Puts on the clock of the pictures what the phone stamps on a clock of its
/// own (a frame, a touch). The smallest distance seen between the two is how
/// far apart they are, so what the app handled late still keeps its time.
class PhoneClock {
  PhoneClock(this._clock);

  final DateTime Function() _clock;
  int? _gap;
  int? _oddSince;

  /// More than a second away from what it was is a frozen app, unless it
  /// lasts: then somebody set one of the clocks.
  static const int _odd = 1000000;
  static const int _patience = 5000000;

  /// [stamp], in microseconds of the phone, as milliseconds since the epoch.
  int read(int stamp) {
    final now = _clock().microsecondsSinceEpoch;
    final gap = now - stamp;
    final known = _gap;
    if (known == null || gap < known) {
      _set(gap);
    } else if (gap - known < _odd) {
      _oddSince = null;
    } else if (now - (_oddSince ??= now) > _patience) {
      _set(gap);
    }
    return (stamp + _gap!) ~/ 1000;
  }

  /// The phone may sleep now, and one of its clocks stops while it does.
  void forget() {
    _gap = null;
    _oddSince = null;
  }

  void _set(int gap) {
    _gap = gap;
    _oddSince = null;
  }
}
