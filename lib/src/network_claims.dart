/// How the automatic network hook tells apart the calls an app already
/// records with `NabrilaHttpClient` or `NabrilaDioInterceptor`, so each call
/// is recorded once.
library;

import 'package:meta/meta.dart';

/// Zone key set while `NabrilaHttpClient` sends a call: the app's wrapper
/// already records it, so the automatic hook lets it through untouched.
const Symbol recordedByWrapper = #nabrila.recordedByWrapper;

/// The calls `NabrilaDioInterceptor` is about to send, by method and URL:
/// the first matching call the hook sees is left to the interceptor.
final Map<String, List<_Claim>> _claims = {};

class _Claim {
  _Claim(this.key, this.at);
  final String key;
  final DateTime at;
}

String _claimKey(String method, Uri url) => '${method.toUpperCase()} $url';

/// Tells the hook that Dio's interceptor records the call to [url]. Returns
/// the claim, to [releaseCall] when the call ends.
Object claimCall(String method, Uri url) {
  final now = DateTime.now();
  final claim = _Claim(_claimKey(method, url), now);
  // A call cancelled before it was sent never comes back: old claims go.
  _claims.removeWhere((_, list) {
    list.removeWhere((c) => now.difference(c.at).inMinutes >= 5);
    return list.isEmpty;
  });
  (_claims[claim.key] ??= []).add(claim);
  return claim;
}

/// Forgets [claim] if the hook did not use it (a call served from a cache,
/// or by an adapter that is not `dart:io`).
void releaseCall(Object? claim) {
  if (claim is! _Claim) return;
  final list = _claims[claim.key];
  if (list == null) return;
  list.remove(claim);
  if (list.isEmpty) _claims.remove(claim.key);
}

bool takeClaim(String method, Uri url) {
  final key = _claimKey(method, url);
  final list = _claims[key];
  if (list == null || list.isEmpty) return false;
  list.removeAt(0);
  if (list.isEmpty) _claims.remove(key);
  return true;
}

@visibleForTesting
int get debugPendingClaims => _claims.values.fold(0, (n, l) => n + l.length);
