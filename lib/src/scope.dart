import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'capture.dart';
import 'capture_overlay.dart';
import 'delivered_banner.dart';
import 'element_locator.dart';
import 'events.dart';
import 'floating_button.dart';
import 'guard.dart';
import 'l10n.dart';
import 'manifest.dart';
import 'masking/mask_zones.dart';
import 'native_channel.dart' show nativeApi;
import 'performance/performance_light.dart';
import 'replay/replay_recorder.dart';
import 'report_details.dart';
import 'report_types.dart';
import 'route_discovery.dart';
import 'runtime.dart';
import 'shake.dart';
import 'tap_resolver.dart';

/// Wrap the whole app with it: `runApp(const NabrilaScope(child: MyApp()))`.
///
/// While the SDK is disabled it returns [child] untouched. While enabled it
/// records taps and shows a floating button that opens the capture flow.
class NabrilaScope extends StatefulWidget {
  const NabrilaScope({super.key, required this.child});

  final Widget child;

  @override
  State<NabrilaScope> createState() => _NabrilaScopeState();
}

class _NabrilaScopeState extends State<NabrilaScope>
    with WidgetsBindingObserver {
  final GlobalKey _boundaryKey = GlobalKey();
  final FlowBack _back = FlowBack();
  ScreenCapture? _capture;
  Map<String, Object?> Function(ReportInput input)? _manifest;
  ReportSummary _summary = const ReportSummary();
  ReplayTake? _replay;

  /// Ends when the PNG of the last capture is made or given up.
  Future<void>? _encoding;
  ShakeTrigger? _shake;
  RouteDiscovery? _routes;
  bool _busy = false;

  /// The runtime this scope started with, kept after the SDK turns itself
  /// off so the scope can still let go of what it started. Null when the SDK
  /// was off from the start.
  NabrilaRuntime? _runtime;

  @override
  void initState() {
    super.initState();
    // Added before the app's own `WidgetsApp` (the scope wraps it), so the
    // back button reaches the capture flow first.
    WidgetsBinding.instance.addObserver(this);
    _runtime = NabrilaRuntime.current;
    SdkGuard.off.addListener(_onOff);
    SdkGuard.run('scope.init', () {
      final runtime = _runtime;
      if (runtime == null) return;
      // Before the first frame: how long the app took to show it counts.
      runtime.performance?.attach();
      if (runtime.shake) {
        _shake = ShakeTrigger(() {
          if (_capture == null) _openGuarded();
        })..start();
      }
      // What is not urgent waits for the first frame: the app shows first.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(
          SdkGuard.runAsync('scope.deferred', () => _startDeferred(runtime)),
        ),
      );
    });
  }

  /// The work that can wait for the first frame (T-54): what the server said
  /// last time, the replay, the saved reports and the config. What the
  /// server said last time comes first, from disk: a run it turned off
  /// records and uploads nothing.
  Future<void> _startDeferred(NabrilaRuntime runtime) async {
    final sdk = await runtime.config.cachedSdk();
    if (!mounted ||
        SdkGuard.isOff ||
        !identical(NabrilaRuntime.current, runtime)) {
      return;
    }
    if (!sdk.enabled) {
      // Reports already saved stay on disk.
      SdkGuard.disable('remote switch: sdk.enabled is false');
      // The config is still fetched, in the background: a later `enabled:
      // true` turns the SDK back on at the next start. Without this a remote
      // shutdown would be permanent. No button, hook or recording is
      // involved, only this one request and the file it refreshes.
      unawaited(
        SdkGuard.runAsync(
          'config.refresh',
          () => runtime.config.apply(() {}),
          evenIfOff: true,
        ),
      );
      return;
    }
    runtime.captureNetwork = sdk.network;
    runtime.replay?.attach(() => _boundaryKey.currentContext);
    // The screens, found without a `NavigatorObserver` in the app.
    final routes = _routes = RouteDiscovery(
      () => _boundaryKey.currentContext,
      onSwitch: (was, now) => runtime.replay?.motion.routeChanged(was, now),
      onSwap: () => runtime.replay?.motion.screensSwapped(),
    );
    runtime.replay?.motion.tops = () => routes.tops;
    routes.attach();
    unawaited(SdkGuard.runAsync('light.restore', runtime.light.restore));
    // Reports saved earlier (no network, app closed mid-send) go out now.
    runtime.delivery.start();
    // The last events before the app went to the background, if it died.
    unawaited(SdkGuard.runAsync('events.restore', runtime.restoreEvents));
    // The recorder is kept while blocked: a fresh config that no longer
    // blocks this model puts it back.
    final recorder = runtime.replay;
    unawaited(
      SdkGuard.runAsync(
        'config.apply',
        () => runtime.config.apply(
          () {
            runtime.replay?.detach();
            runtime.replay = null;
          },
          enableReplay: () {
            if (recorder == null ||
                runtime.replay != null ||
                !mounted ||
                SdkGuard.isOff ||
                !identical(NabrilaRuntime.current, runtime)) {
              return;
            }
            runtime.replay = recorder
              ..attach(() => _boundaryKey.currentContext);
          },
        ),
      ),
    );
  }

  /// The SDK turned itself off (internal errors or the remote switch): the
  /// button goes, and the recorder, the drain and the shake stop. The app's
  /// own tree stays as it is, so it never loses its state.
  void _onOff() {
    SdkGuard.run('scope.off', () {
      _shake?.dispose();
      _shake = null;
      _routes?.detach();
      _routes = null;
      _capture?.dispose();
      _capture = null;
      _manifest = null;
      _replay = null;
      _runtime?.replay?.detach();
      _runtime?.performance?.detach();
      _runtime?.delivery.dispose();
      scheduleMicrotask(() {
        if (mounted) setState(() {});
      });
    }, evenIfOff: true);
  }

  void _openGuarded() => unawaited(SdkGuard.runAsync('scope.open', _open));

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    SdkGuard.run('scope.lifecycle', () {
      final leaving =
          state == AppLifecycleState.paused ||
          state == AppLifecycleState.hidden ||
          state == AppLifecycleState.detached;
      // The last events go to disk, off the UI path, in case the system
      // kills the app while it is away.
      if (leaving) {
        unawaited(
          SdkGuard.runAsync(
            'events.persist',
            () async => NabrilaRuntime.current?.persistEvents(),
          ),
        );
      }
    });
  }

  NabrilaStrings get _strings =>
      NabrilaStrings.forLocale(View.of(context).platformDispatcher.locale);

  void _onPointerDown(PointerDownEvent event) =>
      SdkGuard.run('scope.pointer', () {
        NabrilaRuntime.current?.performance?.pointerDown(event);
        _recordPointer(event);
      });

  void _onPointerMove(PointerMoveEvent event) =>
      SdkGuard.run('scope.pointerMove', () {
        _noteSwipe(event);
        final runtime = NabrilaRuntime.current;
        if (runtime == null) return;
        runtime.touches.move(event);
        final box = _boundaryKey.currentContext?.findRenderObject();
        if (box is RenderBox && !_private(event.localPosition, box)) {
          runtime.replay?.motion.touchMove(event, event.localPosition);
        } else {
          runtime.touches.reached(event.pointer);
          runtime.replay?.motion.touchForget(event.pointer);
        }
      });

  /// The fingers that are down and have not moved enough to be dragging, with
  /// the tap each one was noted as.
  final Map<int, ({Offset from, RecordedEvent tap})> _pressing = {};

  /// A finger that goes this far is dragging something, not tapping it.
  void _noteSwipe(PointerMoveEvent event) {
    final press = _pressing[event.pointer];
    if (press == null) return;
    final moved = event.position - press.from;
    if (moved.distance < kTouchSlop) return;
    _pressing.remove(event.pointer);
    final box = _boundaryKey.currentContext?.findRenderObject();
    // On a mask even the way it goes is part of a pattern.
    if (box is! RenderBox || _private(event.localPosition, box)) return;
    press.tap.swiped(SwipeWay.of(moved.dx, moved.dy));
  }

  /// Whether [spot] of the app is on a mask. When nobody can tell, it is.
  bool _private(Offset spot, RenderBox box) {
    try {
      return MaskZones.cover(spot, box);
    } on Object {
      return true;
    }
  }

  /// A tap may switch a tab without changing any route.
  void _onPointerUp(PointerUpEvent event) =>
      SdkGuard.run('scope.pointerUp', () {
        _pressing.remove(event.pointer);
        final runtime = NabrilaRuntime.current;
        runtime?.touches.up(event.pointer);
        runtime?.replay?.motion.touchUp(event);
        runtime?.performance?.pointerUp(event);
        _routes?.poke();
      });

  void _onPointerCancel(PointerCancelEvent event) =>
      SdkGuard.run('scope.pointerCancel', () {
        _pressing.remove(event.pointer);
        final runtime = NabrilaRuntime.current;
        runtime?.touches.up(event.pointer);
        runtime?.replay?.motion.touchUp(event);
        runtime?.performance?.pointerCancel(event);
      });

  /// Never stops a notification: the app's own listeners get them all.
  bool _onScroll(ScrollNotification notification) {
    SdkGuard.run('scope.scroll', () {
      final runtime = NabrilaRuntime.current;
      final dragged = switch (notification) {
        ScrollStartNotification(:final dragDetails) => dragDetails != null,
        ScrollUpdateNotification(:final dragDetails) => dragDetails != null,
        _ => false,
      };
      if (dragged) runtime?.touches.scrolled();
      runtime?.replay?.motion.onScroll(notification);
      runtime?.performance?.onScroll(notification);
    });
    return false;
  }

  /// The app, with the SDK listening to it: the same widgets whether the SDK
  /// is on or off, so the app never loses its state.
  Widget _app() => RepaintBoundary(
    key: _boundaryKey,
    child: Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: widget.child,
      ),
    ),
  );

  void _recordPointer(PointerDownEvent event) {
    final runtime = NabrilaRuntime.current;
    final box = _boundaryKey.currentContext?.findRenderObject();
    final root = _boundaryKey.currentContext;
    if (runtime == null || box is! RenderBox || !box.hasSize || root == null) {
      return;
    }
    TapTarget target;
    try {
      target = resolveTap(
        root as Element,
        hitRenderObjects(event.viewId, event.position),
      );
    } on Object {
      // Nobody knows what is there: it may well be a mask.
      target = (hint: null, masked: true, field: false);
    }
    final local = box.globalToLocal(event.position);
    final masked = target.masked || _private(local, box);
    runtime.touches.down(event, masked: masked);
    // Inside a mask the tap keeps no position: the spots on a masked PIN
    // pad spell the PIN.
    if (masked) {
      runtime.recordTap(xNorm: null, yNorm: null, targetHint: null);
      return;
    }
    if (!target.field) runtime.replay?.motion.touchDown(event, local);
    final tap = runtime.recordTap(
      xNorm: box.size.width == 0 ? 0 : local.dx / box.size.width,
      yNorm: box.size.height == 0 ? 0 : local.dy / box.size.height,
      targetHint: target.hint,
    );
    _pressing[event.pointer] = (from: event.position, tap: tap);
  }

  Future<void> _open() async {
    final runtime = NabrilaRuntime.current;
    final boundary = _boundaryKey.currentContext?.findRenderObject();
    if (_busy ||
        _capture != null ||
        runtime == null ||
        boundary is! RenderRepaintBoundary) {
      return;
    }
    _busy = true;
    ScreenCapture? capture;
    ReplayRecorder? pausedRecorder;
    var handedOff = false;
    try {
      final view = View.of(context);
      capture = await captureBoundary(
        boundary,
        view.devicePixelRatio,
        root: _boundaryKey.currentContext as Element?,
        nativeLabel: _strings.nativeView,
        hiddenLabel: _strings.hiddenScreen,
        touches: runtime.touches,
      );
      if (capture == null ||
          !mounted ||
          SdkGuard.isOff ||
          !identical(NabrilaRuntime.current, runtime)) {
        return;
      }
      final (app, system) = await (_appInfo(), _systemVersion()).wait;
      if (!mounted ||
          SdkGuard.isOff ||
          !identical(NabrilaRuntime.current, runtime)) {
        return;
      }
      final frozen = runtime.freezeEvents();
      final capturedAt = runtime.now();
      final route = runtime.activeRoute;
      final appContext = Map.of(runtime.context);
      final recorder = runtime.replay;
      if (recorder != null) {
        recorder.pause();
        pausedRecorder = recorder;
      }
      // A phone short of disk sends the report without a video: it never
      // fails for it.
      final replay = recorder?.takeFor(frozen.origin);
      // Events, frames and measures of a report share one clock.
      final origin = replay?.origin ?? frozen.origin ?? capturedAt;
      final performance = SdkGuard.run<Map<String, Object?>?>(
        'scope.performance',
        () => runtime.performance?.toJson(origin),
      );
      runtime.performance?.pause();
      // The video is built while the person writes the note.
      if (replay != null) unawaited(replay.video());
      final device = DeviceInfo(
        platform: Platform.operatingSystem,
        osVersion: system,
        logicalWidth: capture.logicalSize.width,
        logicalHeight: capture.logicalSize.height,
        pixelRatio: view.devicePixelRatio,
        textScaleFactor: view.platformDispatcher.textScaleFactor,
        locale: view.platformDispatcher.locale.toLanguageTag(),
      );
      final frames = recorder?.frames ?? const <ReplayFrame>[];
      setState(() {
        _capture = capture;
        _replay = replay;
        _summary = ReportSummary.of(
          frozen,
          replaySeconds: replay == null || frames.length < 2
              ? null
              : frames.last.at.difference(frames.first.at).inSeconds,
          contextKeys: appContext.keys,
          performance: performance != null,
        );
        _manifest = (input) => buildManifest(
          capturedAt: capturedAt,
          note: input.note,
          kind: input.kind,
          element: input.element,
          context: appContext,
          app: app,
          activeRoute: route,
          device: device,
          events: frozen,
          origin: origin,
          performance: performance,
        );
      });
      handedOff = true;
      // The PNG is made while the person marks the picture, which is all the
      // flow needs.
      _encoding = capture.prepare(after: _encoding);
    } finally {
      if (!handedOff) {
        capture?.dispose();
        pausedRecorder?.resume();
        runtime.performance?.resume();
      }
      _busy = false;
    }
  }

  /// On Android Dart only has the name of the build, which nobody knows.
  Future<String> _systemVersion() async {
    try {
      return await nativeApi.systemVersion() ?? Platform.operatingSystemVersion;
    } on Object {
      return Platform.operatingSystemVersion;
    }
  }

  Future<AppInfo> _appInfo() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return AppInfo(
        appName: info.appName.isEmpty ? 'unknown' : info.appName,
        appVersion: info.version,
        buildNumber: info.buildNumber,
        commit: buildCommit,
      );
    } on Object {
      return const AppInfo(
        appName: 'unknown',
        appVersion: '',
        buildNumber: '',
        commit: buildCommit,
      );
    }
  }

  void _close() {
    _capture?.dispose();
    SdkGuard.run('scope.close', () {
      final runtime = NabrilaRuntime.current;
      runtime?.replay?.resume();
      runtime?.performance?.resume();
    });
    setState(() {
      _capture = null;
      _manifest = null;
      _replay = null;
    });
  }

  void _lightTo(NabrilaRuntime runtime, bool on) =>
      unawaited(SdkGuard.runAsync('light', () => runtime.light.choose(on)));

  /// The widget at [spot] of the screenshot, found in the live app that
  /// sits right below the capture flow.
  PointedElement _locate(Offset spot) =>
      SdkGuard.run('scope.locate', () {
        final root = _boundaryKey.currentContext;
        final box = root?.findRenderObject();
        if (root is! Element || box is! RenderBox) {
          return PointedElement(xNorm: spot.dx, yNorm: spot.dy);
        }
        return locateElement(root, box, xNorm: spot.dx, yNorm: spot.dy);
      }) ??
      PointedElement(xNorm: spot.dx, yNorm: spot.dy);

  /// While the capture flow is open, back belongs to it: the app behind
  /// must not pop a page the person cannot see.
  @override
  Future<bool> didPopRoute() async =>
      SdkGuard.run('scope.pop', () {
        if (_capture == null) {
          _runtime?.backPressed();
          return false;
        }
        _back.press();
        return true;
      }) ??
      false;

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) =>
      SdkGuard.run('scope.backGesture', () {
        if (_capture != null) return true;
        _runtime?.backStarted();
        return false;
      }) ??
      false;

  @override
  void handleCommitBackGesture() {
    SdkGuard.run('scope.backGesture', () {
      if (_capture != null) _back.press();
    });
  }

  @override
  void dispose() {
    SdkGuard.off.removeListener(_onOff);
    WidgetsBinding.instance.removeObserver(this);
    SdkGuard.run('scope.dispose', () {
      _back.dispose();
      _shake?.dispose();
      _routes?.detach();
      _capture?.dispose();
      _runtime?.replay?.detach();
      _runtime?.performance?.detach();
      _runtime?.delivery.dispose();
    }, evenIfOff: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Off from the start: the app's own tree, untouched.
    if (_runtime == null) return widget.child;
    return SdkGuard.run('scope.build', () => _buildScope(context)) ?? _inert();
  }

  /// The tree of an SDK that turned itself off: the same widgets in the same
  /// places (so the app keeps its state) with no button and no flow.
  Widget _inert() => Directionality(
    textDirection: TextDirection.ltr,
    child: Stack(fit: StackFit.expand, children: [_app()]),
  );

  Widget _buildScope(BuildContext context) {
    final runtime = NabrilaRuntime.current;
    if (runtime == null) return _inert();
    final capture = _capture;
    final manifest = _manifest;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        fit: StackFit.expand,
        children: [
          _app(),
          if (capture == null)
            if (runtime.performance case final meter?)
              ValueListenableBuilder<bool>(
                valueListenable: runtime.light,
                builder: (context, on, _) => on
                    ? PerformanceLight(
                        meter: meter,
                        strings: _strings,
                        onHide: () => _lightTo(runtime, false),
                      )
                    : const SizedBox.shrink(),
              ),
          if (capture == null)
            FloatingReportButton(
              label: _strings.floatingButton,
              onOpen: _openGuarded,
            ),
          if (capture == null)
            ValueListenableBuilder<List<UploadResult>>(
              valueListenable: runtime.delivery.delivered,
              builder: (context, delivered, _) => delivered.isNotEmpty
                  ? DeliveredBanner(
                      delivery: runtime.delivery,
                      result: delivered.first,
                      strings: _strings,
                    )
                  : const SizedBox.shrink(),
            ),
          if (capture != null && manifest != null)
            Positioned.fill(
              child: NabrilaCaptureOverlay(
                capture: capture,
                runtime: runtime,
                strings: _strings,
                buildManifest: manifest,
                onClose: _close,
                replay: _replay,
                locate: _locate,
                summary: _summary,
                back: _back,
              ),
            ),
        ],
      ),
    );
  }
}
