## 0.8.6

- On iOS, a report still being made when the person leaves the app right after Send now has
  time to reach the phone's storage. Before, that time was asked for only once the upload
  began, so iOS could close the app first and the report was lost.
- If the report screen goes away before the report is saved in the phone, its link is shown
  when it goes out.

## 0.8.5

- The link can be copied and shared while the report is still being sent, instead of only
  at the end. It shows once the report is saved in the phone and its upload has been
  moving for a second. With no internet, with the month used up or when the phone could
  not save the report, nothing changes. If the link ends up being another one, or will
  open later, the screen says so.
- When the report screen went away in the middle of an upload, the saved copy could start to
  go out at the same time. Now the report is sent once.
- **Lighter reports from screens with photos.** The screenshot of a screen with photos now
  travels as a JPEG when that is clearly lighter, so those reports weigh about half or less.
  Screens of text or flat colors are the same PNG as before. The JPEG carries no metadata,
  and masks and drawings are in it as always. The Nabrila MCP server shows it from version
  0.3.3 on.

## 0.8.4

- **Privacy fix.** Three things that could reach a report are now hidden:
  - the file of a `data:` URL right after a sensitive name in a log line, as in
    `signature: data:image/png;base64,…`;
  - the cookies after one with its value in quotes, as in `Cookie: a="x"; sid=…`, or with a
    space before the `;`;
  - in a body of more than 200,000 characters, the value in quotes or the list that comes
    on the line after a sensitive name, as in `token:`.

## 0.8.3

- Someone who sends a new report is no longer refused because the saved reports of the
  team are going out at the same time. The SDK marks an upload that waited in the phone,
  and the server counts those apart.
- Send no longer makes the person wait for a second video on a screen full of photos. The
  whole replay does not fit next to a heavy screenshot, so a shorter video is sent: it is
  now made while the person writes the note, and not after they press Send.

## 0.8.2

- **Privacy fix.** A `data:` URL inside a log line, a body, a path, a query value or a
  `Location` or `Referer` header no longer shows the file it holds, also when its
  base64 is split over lines.
- **Privacy fix.** When a sensitive name has no value, as in `X-CSRF-Token:` right before
  `Authorization: Token …`, the value of the next one is hidden too.
- **Privacy fix.** An email or a token used as a key in a JSON body is hidden.
- `authorization: {…}` over several lines is hidden to its end.
- **Privacy fix.** A token after `Bearer` and a no-break space is hidden in a text with no
  other space, and so is a JWT right after a line break in a body of over 200,000
  characters.
- **Privacy fix.** With `NabrilaDioInterceptor(captureBodies: true)`, a JSON body of over
  200,000 characters could show a token that follows `Bearer` and a no-break space, or
  what comes after a name like `token:` and an open single quote. Both are hidden again,
  as in 0.8.0.
- Saved reports no longer use up data while there is no usable network. Before one is
  tried ahead of its time, the SDK asks with a request of one byte whether the server
  takes it now, and sends the report only then.
- When a team shares a key and comes back online together, a saved report that finds the
  key over its limit is tried again within about 18 minutes, instead of up to an hour
  later, and asks first.
- With ten reports saved, the tenth goes about a minute after the others.
- Fixed: on a screen with wide color, as most iPhones have, the screenshot was a PNG of
  16 bits per channel, which the viewer refused: the report opened without it. It is now
  always 8 bits per channel in sRGB, which is also smaller and quicker to make, so a
  screen with many photos more often keeps its full size. The same goes for the pictures
  of the replay where they are PNG.
- On Android, a replay video whose colors came out clearly wrong, as in a green one, is no
  longer sent. The report goes out with the single pictures.

## 0.8.1

- The report opens at once. It used to wait until the screenshot was ready to send,
  which on a screen with many photos took over half a second on a fast computer and
  longer on a phone. That is now done while the person draws and writes.
- The screenshot is always of the moment the report was opened. One over 1.5 MB is
  made smaller from the same picture; before, the screen was photographed again.
- A phone that cannot make the screenshot file tries once more when the report is
  sent, and then sends it without a picture. Before, the report did not open.
  Drawings are still never left out: if they cannot be added, nothing is sent.
- Saved reports go out sooner once the network is back. Opening the app, or returning
  to it, tries the ones that only the network delayed, and the first report that gets
  through takes the rest with it. Before, each one waited for its own next try, up to
  an hour and a bit later. Without a network, opening the app tries at most once every
  few minutes, and a wait the server asked for is never cut short.
- **Privacy fix.** A request to a `data:` URL, which holds the file itself, is recorded as
  `data:image/jpeg;base64,[REDACTED]`. Before, the report carried the first 2,000 characters
  of the file, which in a photo can say where it was taken.
- Fixed: a long text of repeated `eyJ-` could block the app while it was redacted.
- On Android, the replay video is ready sooner when a report is sent: its pictures are
  handed to the encoder a row at a time. The video is the same.
- With `NabrilaDioInterceptor(captureBodies: true)`, a large JSON body takes less of
  the app's UI thread. Its preview is built from the object Dio already decoded, and
  no longer by writing up to 200,000 characters of JSON and reading them back.
- A body with a value that is not JSON (`NaN`, a map whose keys are not strings) now
  keeps its preview when that value comes well after what the preview shows. Before,
  the whole preview was missing.

## 0.8.0

- **Privacy fix.** A log with an `Authorization` header hides the credentials of any
  scheme. Before, `Authorization: Token …` or `ApiKey …` left the token in sight.
- **Privacy fix.** `NabrilaMask` covers a custom render box that paints over or behind
  its children, and a body preview leaves out a credential that is cut in half where
  the preview ends.
- **My reports**, in the report screen, lists what this phone sent in the last 31
  days, each with Copy and Share. Closing the last screen without having copied or
  shared the link now asks first.
- A report says when a screen was closed with the phone's own back button or
  gesture. It leaves no touch behind, so before it looked as if the app had
  gone back by itself.
- A report that Nabrila holds, because many arrived at once, now says so and that its
  link opens when your team releases it. A saved report keeps, after the app
  restarts, whether its key is stored and why it is waiting.
- Fixed: a replay that made the report too large stopped the whole report. It goes
  out without the replay now, with its screenshot.
- Fixed: the banner of a report sent later took its link as copied or shared even
  when that failed. On iOS, a copied link leaves the clipboard after five minutes.
- Fixed: with `captureBodies: true`, the response your app gets keeps its final
  address and everything `dart:io` puts in it.
- Fixed: a request closed twice, a Dio response rejected by an interceptor, and an
  uncaught error in an app that chains `PlatformDispatcher.onError` were written
  twice. Each is in the report once.
- Fixed: replacing a route below the visible one changed the current screen of the
  report, and a call to `HttpClient.open` with an unusual path could go wrong.
- Fixed: lifting the fingers after zooming a screenshot left a stroke on it.
- Fixed: the time of events and pictures did not count while the phone was asleep.
- On a phone that cannot keep up, a picture of a list that barely moved no longer
  counts towards the limit of three in a row, so the replay does not lose the next one.
- An app with more than one Flutter engine no longer deletes the replay video that
  another one is writing, and an Android video that lost pictures is not sent.

## 0.7.0

- The replay now plays like a video in the viewer. Next to the pictures, the
  phone measures how the app moves (the finger, the lists, and the screens,
  sheets and dialogs that come and go), and the viewer moves the real pictures
  along those measures at the display's own rate. It adds about 1.7 KB to a
  report and does nothing while the app is still. In our test session it takes 44
  pictures, where the last version would have taken 58. Nothing is kept of a
  finger that touches a `NabrilaMask`, even one that comes in from outside or
  finds the mask below it, nor of a list inside a mask or a text field.
- Every report now says how the app ran on the phone of the person testing:
  when it froze and for how long, how long it took to answer a tap, to open each
  screen and to have it complete, how smoothly it moved, and the CPU and memory
  it used, with whether the phone was hot, saving battery or short of memory. The
  time the SDK itself takes is measured apart and never added to the app. The
  viewer shows it in **Performance** and a coding agent reads it in the report.
  Turn it off with `performance: NabrilaPerformance.off`.
- New: a small light over the app, green, yellow or red, that says how it runs
  on this phone right now, and what froze when it does. The person testing turns
  it on at the end of the report, or start with it:
  `performance: const NabrilaPerformance(light: true)`. It is never in the
  screenshot or in the replay.
- Sharper replays: pictures are kept at up to 1.5x density (it was 1x), so small
  text reads better. A picture takes about 48 KB of memory instead of 28, and the
  video of a report grows about 7 %. `maxMemoryBytes` is now 6 MB and `maxSide`
  1440 by default; if you set them, yours still count.
- The replay adapts to each phone better. It starts from what the phone is (its
  memory, and the performance class Android declares), remembers in the app's
  private storage what worked last time, and tries more less often when the last
  try was too much. When something holds it back, the report says when and why:
  how long each picture took, battery saver, heat or little memory. A stretch
  without pictures no longer looks like an app that froze.
- A slow phone keeps a replay you can read. It used to shrink its pictures to a
  third; now it takes them at 1x or more and only less often, plus one at each
  touch, one when a screen settles and some while a list moves. Against the real
  screen those are closer than more of them at half the size.
- A finger that drags is now told as a swipe, with the way it went, and not as a
  tap.
- Less work on Android while nothing happens: the accelerometer that notices a
  shake is read 10 times a second instead of 50 until the phone moves. A shake is
  found as fast as before.
- Fixed: on iOS, text in a list on the move could not be read in the replay
  video. Its encoder gave those pictures the fewest bits. Now each picture gets
  what it needs for what changed in it. On Android every picture gets the same
  share, so a long, quiet replay stays as sharp as a busy one.
- The replay video says which colors it uses (BT.709), so browsers show the ones
  of the app. On Android they came out slightly off.
- Fixed: the replay video of an Android phone lost up to 15 pixels on its right
  and bottom edges, and iOS shrank each picture to fit. Both keep the whole
  picture at its own size now.
- The viewer moves a carousel inside a page along with the page, and paints it
  only where it is seen. A notice that two screens have in the same place stays
  there while one covers the other.
- A tap on a bare spot is now named after the app's own widget there: `PlanCard`
  and not the `Container` in it, `OrdersPage` and not `ScrollNotificationObserver`.
  That is what leads to the code. When there is none, or a screen was still on
  its way in, the tap keeps only its position.
- Pictures are taken where they are worth it: none while a screen slides in or
  out, one as soon as it stops, a list on the move by the distance it covers, and
  one as soon as the app can have shown an answer of the network, so an error is
  seen when it came up. Each one says when what it shows appeared.
- Fixed: a tap between two keys of a masked pad kept its position, and one on a
  see-through layer over a mask kept its position and its label. Neither is kept
  now.
- Fixed: `NabrilaMask.solid` covered its own box and not what its child paints
  out of it, such as a badge on a corner. It covers both now, in the screenshot
  and in the replay. `NabrilaMask` already did.
- Fixed: a PIN typed on a pad inside `NabrilaMask` could be read from the
  replay. The digits were covered, but the key that glows when it is pressed was
  not. No picture is taken of a mask now until what was pressed has gone out, and
  a report opened at that moment covers the mask whole. A control whose color
  stays, such as the option that was picked, needs `NabrilaMask.solid`.
- Fixed: private text could show while it was painted away from its place: in a
  list stretched past its end on Android, in the magnifier of a text field, and
  in a page that scrolled right after it was painted, as a form does when the
  keyboard opens.
- Fixed: what leaves a `NabrilaMask` was not covered. That is the menu of a
  control in it (`DropdownButton`, `PopupMenuButton`, a picker, a context menu), a
  `Hero` that flies from it to another screen, and what a finger drags or puts in
  another place. A dialog, a sheet or a page that such a control opens is a
  screen of its own and needs its own mask.
- Fixed: masked text that is painted out of its own box showed there.
- Fixed: a PIN could be read from the glow of its keys also when they were
  pressed without a finger, with a keyboard or a screen reader. And a finger on a
  masked keypad drawn over the app, in an overlay, kept its path.
- Fixed: shaking the phone did nothing while something private was on the move.
  The report opens now. If what is private does not come to rest in half a
  second, the screenshot is gray and says why.
- Fixed: a password or a token could be read in a line of the console, in an
  error and in a body. `[REDACTED]` now covers them also in the address that a
  line prints (`?token=…`), in a list or a map under a name that sounds like a
  secret, in JSON written inside JSON and in every cookie of a header, not only
  the first. Up to now, 14 of 15 common ways to print one left it in sight.
- A request that has no answer yet when the report is opened is in it, as
  pending, with how long it has been waiting: often that is the bug, and it was
  nowhere. The time of a request now runs until your app has read the whole
  answer. It used to stop at the headers.
- Fixed: a report from Android said the name of the system build
  (`BP22.250325.006`) and not the version. It says `Android 16 (API 36)` now.
- Fixed: with tabs that keep their state, the report told a change of tab up to
  0.4 seconds after it happened. It has the time of the picture that showed it.
- Fixed: a mask that scrolled under the app bar was painted over the bar. It is
  now cut where the list cuts it.
- Fixed: a replay that began before the first event of the report showed those
  moments as one still picture. Events, pictures and movement now count from the
  same instant, the oldest of them.
- One slow picture no longer passes for a slow phone. The first one after the app
  opens costs more than the rest, and it alone used to halve the size and the
  rate of the replay for several seconds.
- Very long log lines and bodies no longer hold the UI isolate: redacting a 1 MB
  line went from 48.6 ms to 0.4 ms and a 2 MB JSON body from 10.5 ms to 0.2 ms
  (measured on a computer). Two things change in what a report keeps: a line of
  more than 8,096 characters without a single space is written as `[REDACTED]`,
  and in a body of more than 200,000 characters a sensitive value whose quotes
  never close is hidden to the end.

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
