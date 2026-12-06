# Nabrila for Flutter

[![pub package](https://img.shields.io/pub/v/nabrila.svg)](https://pub.dev/packages/nabrila)
[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/nabrila/nabrila_flutter/blob/main/LICENSE)
[![CI](https://github.com/nabrila/nabrila_flutter/actions/workflows/ci.yml/badge.svg)](https://github.com/nabrila/nabrila_flutter/actions/workflows/ci.yml)

Bug reports from a tester's phone: annotated screenshot, taps, route, console
and HTTP calls in one encrypted link. Copy it to Claude Code or Cursor.

**[See an example report](https://nabrila.com/en/r/example)** ·
[Docs](https://nabrila.com/en/docs) ·
[Create your workspace](https://nabrila.com/en/login)

Whoever tests your app taps a floating button (or shakes the phone), draws on
the screenshot, hides what is private and writes what happened. Your team gets
a link with the screenshot, the taps before it, the screen they were on, the
console and the server calls, and can paste it into a coding agent as is.

Nabrila has SDKs for Flutter and React Native, and nothing for web or native
apps. For React Native, see
[nabrila-react-native](https://github.com/nabrila/nabrila-react-native).

## Quick start

It takes three steps.

**1. Get your `appKey`.** Sign in at [nabrila.com](https://nabrila.com/en/login),
create your workspace and register your app. It takes about a minute and asks for
no card. The `appKey` (`nbr_...`) is shown once.

**2. Add the package and wrap your app.**

```sh
flutter pub add nabrila
```

```dart
import 'package:flutter/material.dart';
import 'package:nabrila/nabrila.dart';

void main() {
  Nabrila.run(
    appKey: 'nbr_...',
    enabled: const bool.fromEnvironment('NABRILA_ENABLED'),
    app: () => runApp(const NabrilaScope(child: MyApp())),
  );
}
```

**3. Build for your testers and tap the button.**

```sh
flutter build apk --dart-define=NABRILA_ENABLED=true
```

To try it on your own device while developing:

```sh
flutter run --dart-define=NABRILA_ENABLED=true
```

That's it. Builds without the `--dart-define` (the one you ship to the stores)
have no button, record nothing and upload nothing.

Add `--dart-define=NABRILA_COMMIT=$(git rev-parse HEAD)` and every report says
which commit the build came from, so your coding agent can see
[what changed since](https://nabrila.com/en/docs/coding-agents).

Does your app already create its own binding or wrap itself in
`runZonedGuarded` (Sentry, Crashlytics)? Hand both to `Nabrila.run` instead,
so the binding and `runApp` share one zone and Flutter raises no
`Zone mismatch`:

```dart
Nabrila.run(
  appKey: 'nbr_...',
  enabled: const bool.fromEnvironment('NABRILA_ENABLED'),
  binding: SentryWidgetsFlutterBinding.ensureInitialized,
  onError: (error, stack) => reportError(error, stack),
  app: () => runApp(const NabrilaScope(child: MyApp())),
);
```

## Screens and calls, with nothing to set up

The SDK finds the screen on view by itself: no `NavigatorObserver` to add,
with `MaterialApp`, `CupertinoApp`, go_router (shell tabs included) or
auto_route. It also records every HTTP call made through `dart:io`, which is
what `package:http` and Dio use underneath: no client to wrap. It chains any
`HttpOverrides.global` your app already sets.

Each call keeps its method, URL (values of parameters with a sensitive name are covered), status, duration and size. To keep
redacted headers and bodies too, wrap that client with `captureBodies: true`;
the call is then recorded once, by the wrapper:

```dart
final client = NabrilaHttpClient(http.Client(), captureBodies: true);
```

With Dio:

```dart
import 'package:nabrila/dio.dart';

dio.interceptors.add(NabrilaDioInterceptor(captureBodies: true));
```

Wrap the same way a client that does not use `dart:io` (`cronet_http`,
`cupertino_http`). `Nabrila.run(network: false)` leaves `HttpOverrides`
alone. `Nabrila.navigatorObserver` still works: a navigator that has it is
recorded by it.

## Record more

Your own data in every report (environment, test account, feature flags):

```dart
Nabrila.setContext('env', 'staging');
```

When the person signed in to your app changes (sign-out, account switch),
forget what was recorded so far, so the next report never carries the
previous person's taps, logs or calls:

```dart
Nabrila.clearSession();
```

More in [Flutter SDK](https://nabrila.com/en/docs/flutter-sdk) and
[Network requests](https://nabrila.com/en/docs/network).

## What a report carries

The screenshot with the tester's drawings and note, and a short
[replay](https://nabrila.com/en/docs/replay) of the moments before it, as video
or pictures. The kind of report (something fails, looks wrong, shows wrong
data, or an idea) and the element the tester pointed at, with its file and
line in debug builds.

The last 150 events: route changes, taps with what was touched, `print` and
`debugPrint` output (a multi-line print is one event), Flutter and platform
errors, and HTTP calls (method, URL, status, duration and size). Also your app name and version, OS, screen size,
text scale and locale. Before sending, the tester sees a summary of what the report
carries.

It is a report for anything a person notices, not only crashes. If the
connection drops, it waits on the phone and goes out later, with no
duplicates ([Report delivery](https://nabrila.com/en/docs/delivery)). Follow-up
lives in your tracker: the viewer exports the report as a Linear or GitHub
issue ([Viewer](https://nabrila.com/en/docs/viewer#export)).

## Privacy and encryption

The report is encrypted on the phone with AES-256-GCM before it is uploaded.
On the Free plan the key travels only in the link's `#k=` fragment, which
browsers never send to a server, so Nabrila cannot read your reports. Anyone
with the whole link can, so share it where you trust the audience.

Text field values are masked in the screenshot and replay and never copied
into the report. They can still appear in URLs, logs or request bodies your app
itself sends. In the screenshot and the replay a text field becomes a row of dots per line, on the field's own background and in the text's
color (the label, border and hint stay; a password gets dots of fixed width). Wrap anything else private in `NabrilaMask` and its text
and images are covered the same way while the card around them stays visible;
anything it cannot be sure about (`CustomPaint`, `Texture`, native views) is
covered whole, and `NabrilaMask.solid` covers everything with one block. Taps
inside it keep neither a label nor a position:

```dart
NabrilaMask(child: CardNumberView())
```

Request headers and bodies stay out unless you pass `captureBodies: true`,
and even then tokens, cookies and passwords are replaced by `[REDACTED]`.
Only text bodies (JSON, forms, XML, plain text) are previewed, read up to 64 KB, and the preview is cut at 8000
characters; files and images go out untouched and responses still stream. Console lines
are redacted the same way.

On paid plans the server keeps the key so your team can open reports from
the inbox. To keep it on the phone whatever the plan says, start with
`Nabrila.run(keepKeyOnDevice: true, ...)`; reports then open only from their
link. Reports go only to an `https://` endpoint.
The SDK collects no device identifiers, advertising IDs, device model,
location or contacts. On iOS, the package bundles Apple's
`PrivacyInfo.xcprivacy` privacy manifest (for both CocoaPods and Swift Package
Manager) so Xcode includes it automatically in your app's privacy report. For
the Google Play and App Store forms, see
[What data it sends](https://nabrila.com/en/docs/data-collected).

## Platforms

| Platform | Support |
| --- | --- |
| Android | 7 (API 24) or newer; replay from Android 8 (API 26) |
| iOS | 13 or newer |
| Desktop | Yes; the replay is kept as pictures, with no video |
| Web | No (the SDK uses `dart:io`) |

Flutter 3.47 or newer (Dart 3.13). It works the same whether your app uses
`material_ui` or the Material library bundled with Flutter.

## Limits

Native views (maps, WebView, video, ads, camera) show up blank, and the SDK
marks them so a blank area is not mistaken for a bug. Only `print` and
`debugPrint` reach the console, not `dart:developer.log`. Reports go out
while the app is open, with no background upload. Every limit is in
[Known limits](https://nabrila.com/en/docs/limits).

## Learn more

- [Quickstart](https://nabrila.com/en/docs/quickstart): from zero to your first
  report.
- [Hide private data](https://nabrila.com/en/docs/masking) and
  [Encryption and keys](https://nabrila.com/en/docs/security), with the `NBR1`
  envelope format.
- [Open in your agent](https://nabrila.com/en/docs/coding-agents): Claude Code,
  Cursor and the local MCP server.
- Questions: support@nabrila.com.
  [Issues](https://github.com/nabrila/nabrila_flutter/issues) are welcome.

## Working on the package

The native contract (report sealing, replay encoders, the outbox folder, the
sensitive copy) is typed with [Pigeon](https://pub.dev/packages/pigeon) in
`pigeons/native_api.dart`. After changing it, regenerate the Dart, Kotlin and
Swift bindings with `./tool/generate_pigeon.sh` and commit the three
`NativeApi.g.*` / `native_api.g.dart` files.

The texts and design tokens of the report screens are generated from the main
Nabrila repository. Don't edit `l10n.g.dart` or `flow_tokens.g.dart` by hand.

## License

MIT. See [LICENSE](https://github.com/nabrila/nabrila_flutter/blob/main/LICENSE).
