## 0.6.2

- Fixed App Store builds for iOS: the replay's JPEG encoder used `UTType`, which
  exists only from iOS 14, while the plugin declares iOS 13, so an archive for a
  real device failed with "'UTType' is only available in iOS 14.0 or newer". It
  now names the type as `public.jpeg`, which works on every iOS version; the
  frames are the same bytes.

## 0.6.1

- Fixed a Flutter 3.50 analyzer deprecation in `test/replay_idle_test.dart`
  (`package:material_ui/material_ui.dart`) so the release publishes cleanly to
  pub.dev. Carries all changes from 0.6.0 (which was not published).

## 0.6.0

- Report encryption on Android and iOS now uses the phone's native AES-256-GCM
  (`EnvelopeSealer` via Pigeon on a background queue), falling back to pure Dart
  (`package:cryptography`) on desktop, in tests, or if the native call is
  unavailable. Byte-for-byte identical `NBR1` envelopes; sealing a 2 MB report
  dropped from 98 ms to 1.48 ms on iPhone 17 Pro and from 540–590 ms to ~50 ms
  on Samsung Galaxy A51.
- Bundled Apple's iOS privacy manifest (`PrivacyInfo.xcprivacy`) for CocoaPods
  and Swift Package Manager, declaring `DiskSpace` (`E174.1`) and the report
  data categories collected when a tester taps Send.
- Pruned tap resolution (`resolveTap`) walks the hit path with early exit
  (falling back to a full scan only when needed), mask scanning (`scanMasks`)
  runs in a single pass, and hot-path redaction runs in linear time.
- The replay timer now sleeps while nothing changes on screen and wakes on the
  existing cadence when activity resumes.
- Hardened SDK state machines, concurrency, visual masking, privacy redaction,
  and cross-SDK parity (aligning replay `tMs >= 0` with the viewer and locking
  behavior with shared conformance fixtures).

## 0.5.2

- No change to the SDK itself: the tests of the capture flow no longer fail on a
  slow runner, so the CI badge on this page reads passing again.

## 0.5.1

- A password field is covered by a bar of the same width at any length: before,
  a password wider than the bar was covered by a longer one, so its length
  showed. The part the bar does not reach is wiped with the field's surface.
- The outbox, the sent links and the saved events live in the application
  support folder of the user on desktop (and in tests), not in the shared
  temporary folder. Phones keep using their private native folder.
- A tap on the dim layer of a dialog is no longer named `ModalBarrier`,
  `Scrim` or `AnimatedPhysicalModel`: it keeps only its position.

## 0.5.0

- Screens and calls show up in reports with nothing to set up. The SDK finds
  the screen on view by itself, with `MaterialApp`, `CupertinoApp`,
  go_router (shell tabs included) or auto_route, so
  `navigatorObservers: [Nabrila.navigatorObserver]` is no longer needed.
  It also records every HTTP call made through `dart:io` (`package:http`
  and Dio included) by chaining `HttpOverrides.global`, so
  `NabrilaHttpClient` and `NabrilaDioInterceptor` are needed only for
  `captureBodies` or for a client that does not use `dart:io`. An
  `HttpOverrides` the app already has keeps creating its clients, also when
  the app sets it later. Images that load fine are left out, so they never
  push the app's calls out of the report. Nothing changes for an app that
  already passes the observer or wraps its clients: each screen and each
  call is still recorded once. `Nabrila.run(network: false)` leaves
  `HttpOverrides` alone. When another library also puts itself first on
  every frame, the SDK stops after three turns and stays behind it; a
  method of `HttpClient` the SDK does not know yet (a newer Dart) takes the
  hook out until the next start.
- A new screen after a report goes out: a check that draws itself with the
  light of the firefly beside it, the link copied on its own (marked as
  sensitive, as before) and one action, Share. The link is no longer shown,
  not even cut; when the clipboard refuses it, Copy link comes back. Still
  when the phone asks for less motion.

## 0.4.0

- An error inside the SDK never reaches the app. Every entry point of the
  SDK catches its own errors, and after the fifth one the SDK turns itself
  off until the app restarts; the app keeps running as if Nabrila were not
  there.
- The Nabrila team can turn the SDK off from the server for an SDK version
  or a network that misbehaves, without a new build of the app. A phone
  with the SDK off still asks the server once in a while, so it comes back
  on by itself.
- The replay adapts to the phone. It records at a smaller size and half the
  frame rate in power saving mode or when the phone warms up, slows down
  when a frame takes too long to take, and pauses on low memory, a very hot
  phone or less than 200 MB of free disk.
- The last events (taps, logs and calls) are saved when the app goes to the
  background and come back when it returns within 6 hours, so a report sent
  after the system closed the app still shows what happened before.
- The SDK starts after the app's first frame, so it adds nothing to the time
  the app takes to show its first screen.
- Reports waiting to be sent take at most 10 MiB on the phone, and retries
  are spread over time, so many phones never retry at the same second.
- The report screens fit small phones, large fonts and right-to-left
  languages.
- Nothing changes for the app. The Kotlin and Swift encoders and the shake rule moved to a native core shared with other Nabrila SDKs (package `com.nabrila.core`), which also gains a native NBR1 sealer and an outbox folder helper that Flutter does not use yet.
- No visible change. The texts and the design tokens of the report screens
  now come from shared JSON files, so the React Native SDK uses the same ones.
- Nothing changes for the app. Inside the package, the Dart and native sides
  now talk through a typed contract (Pigeon) instead of a string-keyed
  channel, so a mistake in a name or a type is caught at build time. The
  order of sealing, saving and sending a report moved out of the capture
  screen into `ReportDelivery.send`, which has its own tests, and the
  largest files were split by job.
- Sealing a report no longer freezes the screen. The compression and the
  encryption of a report with a large replay (about 2 MB) took 115 to
  167 ms on the app's isolate; they now run on a short-lived isolate, so
  no frame is dropped. The report is byte for byte the same format.
- Removed the code that asked the server for the status of sent reports:
  the panel no longer sets statuses, so it never had anything to show. The
  upload no longer sends the `X-Nabrila-Status` and `X-Nabrila-Verdict`
  headers. The public API does not change.

## 0.3.10

- With `captureBodies`, a large body that is not JSON (base64, a padded
  payload, an HTML page) is cleaned in milliseconds. Looking for emails in
  it used to take seconds on the app's isolate: 4 s for 20 KB, 44 s for
  200 KB. The same emails are still redacted.

## 0.3.9

- One source file follows the Dart formatter again, so pub.dev's static
  analysis gives the package its full score. No change in behavior.

## 0.3.8

- Nothing changes for the app: the native side is split by job. On Android
  and iOS the plugin only routes calls, the JPEG and video encoders live in
  their own classes, and the method channel is now `nabrila/native`.
- The shake rule and the check that a video matches its frames are tested
  on the JVM, and an integration test runs every native method on the iOS
  Simulator and the Android emulator.

## 0.3.7

- A tap on a hand-made button (an `InkWell` with an icon over its label)
  is named by its label, "Send", and no longer by the icon's widget type.
- Every report says which Flutter built the app (`app.flutterVersion`), as
  the `flutter` tool stamps it into the build.
- The kind the tester picks is filled with the action blue and carries a
  check: before, a picked chip looked almost like the others.
- On the iOS Simulator, "Copy link" reaches the Mac's clipboard. A real
  iPhone still keeps the copy on the device (`localOnly`).

## 0.3.6

- The report screen comes in two steps. First the screenshot fills the
  screen and the tester marks it: the controls float over it in one
  capsule and fade while a finger is on the picture. Then they pick the
  kind, write a note if they want and see, above Send, what the report
  carries in short lines, with the full list a tap away.
- The keyboard no longer traps the tester: "Done", a tap outside the field
  or a drag of the page closes it, and it never shrinks the drawing.
- Two fingers zoom and move the screenshot to mark small things; a pinch
  never leaves a line, even when the second finger lands late.
- Closing or going back with something marked or written asks first. The
  system back button goes back a step instead of moving the app behind the
  flow.
- Thicker, smoother strokes with a white edge, readable on any screen.
- The screens use Nabrila's colors: blue to act, orange only for the spot
  that was pointed at.

## 0.3.5

- Every report carries what recording the replay cost the phone that sent
  it (`replay.cost`): how long the screen was held per frame, how long each
  frame took to be stored and its size, over the last 600 frames. The viewer
  shows it under Environment, so the team sees how the replay behaves on
  real phones. It travels encrypted inside the report, like everything else.
- The recorder's measures keep the last 600 frames only, instead of growing
  for as long as the app runs.

## 0.3.4

- The replay keeps the screen a person pressed: a tap takes a frame right
  away, kept even when nothing changed since the last one, so the video shows
  what was pressed at the moment it was pressed and a long pause before a tap
  ends there instead of rushing into it.
- For 2 seconds after a tap or a screen change, frames come every 0.4 seconds
  (or at `frameInterval`, if the app set it shorter), so quick taps and the
  screens between them are no longer lost. An idle app still costs nothing.
- Frames come on time: the recorder checks every 0.1 seconds instead of every
  0.25, and spaces each frame from the check that asked for it, so "one per
  second" is one per second, not one every 1.25.

## 0.3.3

- `Nabrila.run(binding:, onError:)` for apps with their own binding or their
  own `runZonedGuarded` (Sentry, Crashlytics). The binding is created inside
  the SDK's zone and `onError` gets every uncaught error of that zone, so the
  binding and `runApp` share one zone and Flutter no longer reports
  `Zone mismatch`. With `enabled: false` the app runs in a guarded zone of its
  own with the same `binding` and `onError`, so it starts alike either way.
- Accepts `material_ui` 1.5.0 or newer (it asked for 1.11.0), so an app that
  pins an older `material_ui` can install the current SDK.
- A multi-line `print` or `debugPrint` (a JSON body, a Crashlytics block, a
  logger that prints a response line by line) is now one console event
  instead of one event per line, so it no longer fills
  the console and pushes earlier events out of the last 150. Lines printed in
  the same run, or less than 2 ms apart, are joined up to the 4000-character
  limit of a log event; each line is still redacted on its own.

## 0.3.2

- A key upload the server answers with 404 or 400 is now a final refusal like 403, so the phone no longer retries it for 7 days.
- The remote replay switch is still asked once a day for a blocked phone model, so replay comes back when the model is unblocked.
- Request and response bodies cut at the preview limit (minified JSON) are redacted: tokens, passwords, emails, JWTs and `Bearer` values no longer slip through.
- `Nabrila.discardSavedReports()` is no longer undone by a report that was uploading at that moment.

## 0.3.1

- A report sent when the workspace used up its monthly quota, or when the app
  is outside the team's plan (after a downgrade, or in a frozen workspace), is
  no longer lost. It stays in the phone's outbox and goes out on its own when
  the month resets on the 1st (UTC) or the team changes its plan. It waits what
  the server's `Retry-After` says, a day at most and with up to 30 minutes of
  spread, and lives up to 35 days on the phone. The other saved reports for
  the same app wait with it instead of each uploading again, and all go out as
  soon as one report for that app gets through. The tester reads
  that the report is saved and when it will go out.
- `UploadException.waitsForPlan` tells these refusals apart; `quota` and
  `plan_limit` are no longer `permanent`.

## 0.3.0

- Text fields leave the screenshot covered as they already left the replay, so
  the picture the tester sends matches the video and never carries what was
  typed.
- Covering is now precise: only the private text and images are replaced. Each
  line of text is wiped with the surface behind it and drawn as a row of dots
  in the text's own color (a little softer), so the app keeps its look; over a
  surface the SDK cannot read it stays one opaque bar. Images get plain
  placeholders. The field's label and border and a masked card's shape stay
  visible. Empty fields draw nothing and password fields get dots of fixed
  width. `CustomPaint`, `Texture`, platform views and unknown render
  objects inside a `NabrilaMask` are covered whole, and so is the whole mask if
  anything cannot be measured. The screenshot and the replay paint the same
  shapes; `maskAllText` and `maskAllImages` use them too.
- A tap on a text field is named by the words its developer wrote for it: the
  `InputDecoration` label, else its hint, or a Cupertino field's placeholder
  ("Email" instead of "TextField"). What a person typed is still never read,
  and a field inside a `NabrilaMask` still says nothing.
- `NabrilaMask.solid(child: ...)` covers the whole zone with one neutral block,
  for hand-drawn content. `NabrilaMask` no longer paints a black block itself.

## 0.2.0

- Needs Flutter 3.47 or newer (Dart 3.13).
- The SDK's own screens use `material_ui` instead of
  `package:flutter/material.dart`, which Flutter 3.50 deprecates.
- Taps and pointed elements are named the same whether the app uses
  `material_ui` and `cupertino_ui` or the libraries bundled with Flutter.

## 0.1.0

- `--dart-define=NABRILA_COMMIT=<sha>` adds the build's git commit to every
  report.
- When the team marks a report fixed in a version, the tester is asked, once
  their app has it, whether it works now (`verified` or `reopened`).
- Each report gets a random verdict secret that stays on the phone; only its
  hash is sent (`X-Nabrila-Verdict`), and the answer is proved with it, so
  nobody who only has the link can answer for the tester. The answer is saved
  before it is sent and retried on every check until the server takes it or
  refuses it for good; the banner shows when it is sending or will retry.
- The app-update check is not lost when the phone is offline, and a
  pre-release (`1.4.2-beta`) counts as before its release.

- First version: floating capture button, annotation canvas with opaque
  rectangles, `NabrilaMask`, in-memory ring buffer (taps, routes, console, HTTP),
  `NBR1` encryption (AES-256-GCM) and encrypted share links.
