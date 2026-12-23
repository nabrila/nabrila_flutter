/// How the automatic network hook tells apart the calls an app already
/// records with `NabrilaHttpClient` or `NabrilaDioInterceptor`, so each call
/// is recorded once.
library;

import 'package:meta/meta.dart';

import 'watched_call.dart';

/// Zone key set while `NabrilaHttpClient` sends a call, to the [WatchedCall]
/// it follows (or to true without one): the app's wrapper already records it,
/// so the automatic hook only tells it when the body has been read.
const Symbol recordedByWrapper = #nabrila.recordedByWrapper;

/// The calls `NabrilaDioInterceptor` is about to send, by method and URL:
/// the first matching call the hook sees is left to the interceptor.
final Map<String, List<CallClaim>> _claims = {};

/// A call that Dio's interceptor records.
class CallClaim {
  CallClaim._(this._key, this._at);

  final String _key;
  final DateTime _at;

  /// The call itself, once the automatic hook has seen it go out.
  WatchedCall? call;
}

String _claimKey(String method, Uri url) => '${method.toUpperCase()} $url';

/// Tells the hook that Dio's interceptor records the call to [url]. Returns
/// the claim, to [releaseCall] when the call ends.
CallClaim claimCall(String method, Uri url) {
  final now = DateTime.now();
  final claim = CallClaim._(_claimKey(method, url), now);
  // A call cancelled before it was sent never comes back: old claims go.
  _claims.removeWhere((_, list) {
    list.removeWhere((c) => now.difference(c._at).inMinutes >= 5);
    return list.isEmpty;
  });
  (_claims[claim._key] ??= []).add(claim);
  return claim;
}

/// Forgets [claim] if the hook did not use it (a call served from a cache,
/// or by an adapter that is not `dart:io`).
void releaseCall(CallClaim claim) {
  final list = _claims[claim._key];
  if (list == null) return;
  list.remove(claim);
  if (list.isEmpty) _claims.remove(claim._key);
}

/// Who claimed the call to [url]; null when nobody did.
CallClaim? takeClaim(String method, Uri url) {
  final key = _claimKey(method, url);
  final list = _claims[key];
  if (list == null || list.isEmpty) return null;
  final claim = list.removeAt(0);
  if (list.isEmpty) _claims.remove(key);
  return claim;
}

@visibleForTesting
int get debugPendingClaims => _claims.values.fold(0, (n, l) => n + l.length);
