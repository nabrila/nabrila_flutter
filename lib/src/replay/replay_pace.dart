/// While a person acts (a tap or a screen change), frames come this often
/// for [burstLength], so the screens and states in between are kept.
const Duration burstInterval = Duration(milliseconds: 400);

/// How long frames stay [burstInterval] apart after a tap or screen change.
const Duration burstLength = Duration(seconds: 2);

/// Shortest time between two frames, even for the one a tap asks for.
const Duration minFrameGap = Duration(milliseconds: 100);

/// Shortest time between two pictures of a list on the move.
const Duration scrollGap = Duration(milliseconds: 200);

/// How much of itself a list may scroll before it needs a new picture. Under
/// one, so every picture overlaps the one before it.
const double scrollStep = 0.6;

/// The same on a phone that struggles: as few pictures as leave no part of the
/// list unseen.
const double slowScrollStep = 0.85;

/// Shortest time between two pictures on a phone that struggles, except for
/// the one a tap asks for.
const Duration slowGap = Duration(milliseconds: 300);

/// How many pictures that nobody could guess such a phone takes in a row
/// before it goes back to its pace: what a fling needs.
const int slowBurst = 3;

/// How long the app goes without painting before the next change counts as a
/// new one, and not as more of the last.
const Duration stillness = Duration(milliseconds: 120);

/// What the app gets to show what the network just answered before a picture is
/// taken of it: a few frames.
const Duration answerTime = Duration(milliseconds: 80);

/// Past this the answer is old news, and also how often they are pictured
/// when they keep coming.
const Duration answerStale = Duration(seconds: 1);

/// When the next picture of the replay is due, and when what it shows
/// appeared. It only counts time: the recorder says what happened, what the
/// governor chose (`intervalMs`) and how far a list on the move went since the
/// last picture (`travelled`, in parts of its own box; null when none moves).
///
/// `ReplayPace` of the React Native module runs the same rules, and
/// `test/fixtures/pace.json` holds the three recorders to them.
class ReplayPace {
  ReplayPace({required this.baseIntervalMs});

  /// The interval the app asked for. A longer one from the governor means the
  /// phone struggles.
  final int baseIntervalMs;

  /// A tap wants a picture right away, kept even when it looks like the last
  /// one.
  bool get anchor => _anchor;
  bool _anchor = false;

  /// Something just stopped moving: the screen it left is worth a picture.
  bool _settled = false;
  DateTime? _last;
  DateTime? _askedAt;

  /// When the app was last pictured, also when that picture looked like the one
  /// before and was dropped: up to then nothing had changed.
  DateTime? _seenAt;

  /// When the pictures taken in a row would have ended at the pace of a phone
  /// that struggles ([slowBurst]).
  DateTime? _owedUntil;

  /// When the app last painted, and when it began to after being still.
  DateTime? _paintedAt;
  DateTime? _stirredAt;
  DateTime? _burstUntil;

  /// The newest answer of the network nobody has pictured yet, and when one
  /// was last pictured.
  DateTime? _answeredAt;
  DateTime? _newsAt;

  /// A tap ([tap] true) or a screen change at [now].
  void interaction(DateTime now, {required bool tap}) {
    _burstUntil = now.add(burstLength);
    if (tap) _anchor = true;
  }

  void settled() => _settled = true;

  /// The network just answered the app: what it paints next is likely about
  /// that.
  void answered(DateTime now) => _answeredAt = now;

  /// The picture a tap asked for did not come out: it is still wanted.
  void again() => _anchor = true;

  /// Whether enough time went by since the last picture.
  bool due(DateTime now, int intervalMs, double? travelled) {
    final last = _last;
    if (last == null) return true;
    final elapsed = now.difference(last);
    return elapsed.isNegative || elapsed >= wait(now, intervalMs, travelled);
  }

  /// How long to wait after the last picture before taking the next one.
  Duration wait(DateTime now, int intervalMs, double? travelled) {
    if (_anchor) return minFrameGap;
    final interval = Duration(milliseconds: intervalMs);
    if (travelled != null) {
      return travelled < stepOf(intervalMs)
          ? interval
          : _soon(now, intervalMs, scrollGap);
    }
    if (_settled) return _soon(now, intervalMs, minFrameGap);
    if (_hasNews(now)) {
      final last = _newsAt;
      final often = last != null && now.difference(last).abs() < answerStale;
      return _soon(now, intervalMs, often ? burstInterval : minFrameGap);
    }
    // A phone that struggles gets no bursts.
    if (_struggles(intervalMs)) return interval;
    final until = _burstUntil;
    if (until != null) {
      final remaining = until.difference(now);
      // Ignore a stale future window if the clock jumped backwards past burstLength.
      if (remaining > Duration.zero && remaining <= burstLength) {
        return burstInterval < interval ? burstInterval : interval;
      }
    }
    return interval;
  }

  /// A picture was asked for; the next one counts from the one that comes out
  /// of it ([taken]).
  void asked(DateTime now, int intervalMs, double? travelled) {
    // A list that hardly moved is a picture whose time came, not one to count.
    final unseen =
        _settled ||
        _hasNews(now) ||
        (travelled != null && travelled >= stepOf(intervalMs));
    if (!_anchor && unseen) _owe(now, intervalMs);
    if (_hasNews(now)) {
      _answeredAt = null;
      _newsAt = now;
    }
    _askedAt = now;
    _anchor = false;
    _settled = false;
  }

  /// A picture that nothing asked for is being taken: it counts from its own
  /// time.
  void unasked() => _askedAt = null;

  /// The picture of the app at [at] came out, kept or not.
  void taken(DateTime at) {
    // Spaced from the check that asked for it, not from the capture a few
    // milliseconds later: else every frame slips one check (1.1 s, not 1).
    _last = _askedAt ?? at;
    _seenAt = at;
  }

  /// The pictures kept were thrown away: nothing is known to have been seen.
  void forget() => _seenAt = null;

  /// How far a list goes before it is worth another picture.
  double stepOf(int intervalMs) =>
      _struggles(intervalMs) ? slowScrollStep : scrollStep;

  /// The app painted a frame at [at].
  void painted(DateTime at) {
    final last = _paintedAt;
    if (last == null || at.difference(last) > stillness) _stirredAt = at;
    _paintedAt = at;
  }

  /// When what is on screen at [at] appeared: the app began to paint after
  /// being still or, if it was painting all along (a spinner), it stopped.
  /// Null when it never stopped, so nobody can tell.
  ///
  /// Nothing is pictured while someone types on a mask, and what is there now
  /// may have come with the last key: it is not told before the finger left it,
  /// at [typedAt].
  DateTime? changedBy(DateTime at, {DateTime? typedAt}) {
    final painted = _paintedAt;
    var stirred = _stirredAt;
    if (painted == null || stirred == null || painted.isAfter(at)) return null;
    if (typedAt != null &&
        typedAt.isAfter(stirred) &&
        !typedAt.isAfter(painted)) {
      stirred = typedAt;
    }
    final seen = _seenAt;
    if (seen == null || stirred.isAfter(seen)) return stirred;
    return at.difference(painted) > stillness ? painted : null;
  }

  /// Whether the app has had the time to show an answer nobody pictured.
  bool _hasNews(DateTime now) {
    final answered = _answeredAt;
    if (answered == null) return false;
    final since = now.difference(answered);
    if (since.isNegative || since > answerStale) _answeredAt = null;
    return _answeredAt != null && since >= answerTime;
  }

  /// Whether the governor spaced the pictures out.
  bool _struggles(int intervalMs) => intervalMs > baseIntervalMs;

  /// The pace a phone that struggles can hold for the pictures that nobody
  /// could guess.
  Duration _spacing(int intervalMs) => Duration(milliseconds: intervalMs ~/ 4);

  /// The wait for what nobody could tell from the pictures around it: a
  /// screen that came to rest, what the network answered, or the part of a
  /// list that was not seen yet. It is [usual] or, on a phone that struggles,
  /// [slowGap] for [slowBurst] in a row and then [_spacing]: a list goes by in a
  /// second, and one that never stops costs no more than that pace.
  Duration _soon(DateTime now, int intervalMs, Duration usual) {
    if (!_struggles(intervalMs)) return usual;
    final gap = usual > slowGap ? usual : slowGap;
    final last = _last;
    final owed = _owedUntil;
    if (last == null || owed == null) return gap;
    final spacing = _spacing(intervalMs);
    final ahead = owed.difference(now);
    // More than that is not a debt: the clock went back, or the pace changed.
    if (ahead <= spacing * (slowBurst - 1) || ahead > spacing * slowBurst) {
      return gap;
    }
    final wait = now.difference(last) + ahead - spacing * (slowBurst - 1);
    return wait > gap ? wait : gap;
  }

  /// Counts a picture nobody could guess towards [slowBurst].
  void _owe(DateTime now, int intervalMs) {
    final spacing = _spacing(intervalMs);
    final owed = _owedUntil;
    final ahead = owed?.difference(now) ?? Duration.zero;
    final from = ahead > Duration.zero && ahead <= spacing * slowBurst
        ? ahead
        : Duration.zero;
    _owedUntil = now.add(from + spacing);
  }
}
