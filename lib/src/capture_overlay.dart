import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'annotation_canvas.dart';
import 'annotations.dart';
import 'capture.dart';
import 'describe_step.dart';
import 'done_step.dart';
import 'element_locator.dart';
import 'envelope.dart';
import 'flow_style.dart';
import 'flow_tokens.g.dart';
import 'l10n.dart';
import 'manifest.dart';
import 'mark_step.dart';
import 'replay/replay_recorder.dart';
import 'report_details.dart';
import 'report_types.dart';
import 'runtime.dart';

enum _Phase { editing, sending, done, failed }

const Set<String> _rtlLanguages = {'ar', 'fa', 'he', 'ps', 'ur', 'yi', 'ckb'};

TextDirection _directionOf(Locale locale) =>
    _rtlLanguages.contains(locale.languageCode)
    ? TextDirection.rtl
    : TextDirection.ltr;

/// The system back button, pressed while the flow is open. The scope hears
/// it before the app's own navigator does and passes it here, so back never
/// moves the app behind the flow.
class FlowBack extends ChangeNotifier {
  void press() => notifyListeners();
}

/// Full-screen capture flow in two steps: mark the screenshot, then say what
/// happened and see what is sent; then send and get the link.
/// It lives in its own `MaterialApp` because the scope sits above the app's
/// own `Navigator`, `Overlay` and theme.
class NabrilaCaptureOverlay extends StatelessWidget {
  const NabrilaCaptureOverlay({
    super.key,
    required this.capture,
    required this.runtime,
    required this.strings,
    required this.buildManifest,
    required this.onClose,
    this.replay,
    required this.locate,
    this.summary = const ReportSummary(),
    this.back,
  });

  final ScreenCapture capture;
  final NabrilaRuntime runtime;
  final NabrilaStrings strings;
  final Map<String, Object?> Function(ReportInput input) buildManifest;
  final VoidCallback onClose;
  final ReplayTake? replay;

  /// Finds the widget at a spot of the screenshot (`0..1`), in the live app.
  final PointedElement Function(Offset spot) locate;
  final ReportSummary summary;
  final FlowBack? back;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: flowTheme(),
      // The flow follows the direction of the phone's language, not the
      // scope's fixed left to right.
      builder: (context, child) => Directionality(
        textDirection: _directionOf(
          WidgetsBinding.instance.platformDispatcher.locale,
        ),
        child: child ?? const SizedBox.shrink(),
      ),
      home: _CaptureFlow(
        capture: capture,
        runtime: runtime,
        strings: strings,
        buildManifest: buildManifest,
        onClose: onClose,
        replay: replay,
        locate: locate,
        summary: summary,
        back: back,
      ),
    );
  }
}

class _CaptureFlow extends StatefulWidget {
  const _CaptureFlow({
    required this.capture,
    required this.runtime,
    required this.strings,
    required this.buildManifest,
    required this.onClose,
    this.replay,
    required this.locate,
    this.summary = const ReportSummary(),
    this.back,
  });

  final ScreenCapture capture;
  final NabrilaRuntime runtime;
  final NabrilaStrings strings;
  final Map<String, Object?> Function(ReportInput input) buildManifest;
  final VoidCallback onClose;
  final ReplayTake? replay;

  /// Finds the widget at a spot of the screenshot (`0..1`), in the live app.
  final PointedElement Function(Offset spot) locate;
  final ReportSummary summary;
  final FlowBack? back;

  @override
  State<_CaptureFlow> createState() => _CaptureFlowState();
}

class _CaptureFlowState extends State<_CaptureFlow> {
  final List<Annotation> _annotations = [];
  final TextEditingController _note = TextEditingController();
  AnnotationTool _tool = AnnotationTool.pen;
  String? _kind;
  PointedElement? _pointed;
  _Phase _phase = _Phase.editing;
  final ReportShipment _shipment = ReportShipment();
  UploadResult? _result;
  UploadFailure? _failure;
  bool _saved = false;

  /// The drawings could not go on the screenshot; nothing was sent.
  bool _drawingLost = false;

  /// 0: mark the screenshot. 1: say what happened and send.
  int _step = 0;

  /// A question is on screen.
  bool _asking = false;

  /// The link of the report sent was copied or shared.
  bool _linkTaken = false;

  /// The link is on screen while the report is still being sent (D57).
  bool _early = false;

  /// The early link and the one the server gave are not the same.
  bool get _linkChanged {
    final early = _shipment.early, result = _result;
    return early != null && result != null && early.id != result.id;
  }

  /// The link on screen: the early one stays while it is the right one.
  String get _link {
    final early = _shipment.early;
    return early != null && !_linkChanged ? early.link : _result!.link;
  }

  NabrilaStrings get s => widget.strings;

  @override
  void initState() {
    super.initState();
    widget.back?.addListener(_onBack);
  }

  @override
  void dispose() {
    widget.back?.removeListener(_onBack);
    // A report still waiting goes out later on its own.
    widget.runtime.delivery.close(_shipment, linkTaken: _linkTaken);
    _note.dispose();
    super.dispose();
  }

  /// Something the person made would be lost by closing.
  bool get _dirty =>
      _annotations.isNotEmpty ||
      _pointed != null ||
      _kind != null ||
      _note.text.trim().isNotEmpty;

  void _toStep(int step) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _step = step);
  }

  /// Back: from step 2 to the drawing, from the drawing out (asking first
  /// when something would be lost). While sending it waits, unless the link
  /// is already there.
  void _onBack() {
    // A question or a list over the flow goes first.
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
      return;
    }
    switch (_phase) {
      case _Phase.editing:
        if (_step == 1) {
          _toStep(0);
        } else {
          _requestClose();
        }
      case _Phase.sending:
        if (_early) widget.onClose();
      case _Phase.done:
        _closeDone();
      case _Phase.failed:
        widget.onClose();
    }
  }

  Future<void> _requestClose() async {
    if (!_dirty) {
      widget.onClose();
      return;
    }
    final discard = await _ask(
      title: s.discardTitle,
      body: s.discardBody,
      stay: s.keepEditing,
      leave: s.discard,
    );
    if (discard && mounted) widget.onClose();
  }

  /// Closes the last screen. Where the link was neither copied nor shared it
  /// asks first, and says whether the phone kept it.
  Future<void> _closeDone() async {
    if (!_linkTaken) {
      var kept = false;
      try {
        final sent = await widget.runtime.sent.list();
        kept = sent.any((report) => report.link == _result?.link);
      } on Object {
        // Not kept, as far as anybody can tell.
      }
      if (!mounted) return;
      final leave =
          _linkTaken ||
          await _ask(
            title: s.closeTitle,
            body: kept ? s.closeBody : s.closeBodyLost,
            stay: s.back,
            leave: s.close,
          );
      if (!leave || !mounted) return;
    }
    widget.onClose();
  }

  Future<bool> _ask({
    required String title,
    required String body,
    required String stay,
    required String leave,
  }) async {
    if (_asking) return false;
    _asking = true;
    final left = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: FlowTokens.night700,
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(stay),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: FlowTokens.danger),
            child: Text(leave),
          ),
        ],
      ),
    );
    _asking = false;
    return left ?? false;
  }

  Future<void> _send() async {
    // A double tap reaches here twice before the button is gone; a second
    // seal would make a second, different report.
    if (_phase == _Phase.sending) return;
    setState(() {
      _phase = _Phase.sending;
      _early = false;
    });
    try {
      // Seals, saves, sends and lets go of the report, in that order.
      final outcome = await widget.runtime.delivery.send(
        _shipment,
        _seal,
        onEarlyLink: (_) {
          if (mounted) setState(() => _early = true);
        },
      );
      if (!mounted) return;
      final result = outcome.result;
      if (result == null) {
        _fail(outcome.failure!, saved: outcome.saved);
        return;
      }
      setState(() {
        _result = result;
        _phase = _Phase.done;
        // The one they took does not open.
        if (_linkChanged) _linkTaken = false;
      });
    } on AnnotationsLostException {
      if (!mounted) return;
      setState(() {
        _drawingLost = true;
        _phase = _Phase.failed;
      });
    } on Object {
      _fail(UploadFailure.server);
    }
  }

  /// Next to a heavy screenshot (a screen full of photos) the whole video does
  /// not fit. Whoever goes on to say what happened is about to send, so the
  /// shorter one is made while they write and not after they press send.
  /// Closing from the drawing costs nothing.
  Future<void> _fitVideo() async {
    final png = await widget.capture.bareBytes;
    if (png == null || !mounted) return;
    await widget.replay?.fitting(replayBudget(png), wanted: () => mounted);
  }

  Future<SealedReport> _seal() async {
    final png = await widget.capture.toSend(_annotations);
    return sealReport(
      manifest: widget.buildManifest(
        ReportInput(note: _note.text, kind: _kind, element: _pointed?.toJson()),
      ),
      png: png,
      replay: widget.replay,
    );
  }

  void _fail(UploadFailure failure, {bool saved = false}) {
    if (!mounted) return;
    setState(() {
      _failure = failure;
      _saved = saved;
      _phase = _Phase.failed;
    });
  }

  /// What went wrong. A report the plan holds back on the phone says when
  /// it goes out instead of the plain refusal.
  String _failureText(UploadFailure failure) => switch (failure) {
    UploadFailure.invalidKey => s.errInvalidKey,
    UploadFailure.suspended => s.errSuspended,
    UploadFailure.tooLarge => s.errTooLarge,
    UploadFailure.quota => _saved ? s.errQuotaSaved : s.errQuota,
    UploadFailure.planLimit => _saved ? s.errPlanLimitSaved : s.errPlanLimit,
    UploadFailure.rateLimited => s.errRateLimited,
    UploadFailure.badEnvelope => s.errBadEnvelope,
    UploadFailure.network => s.errNetwork,
    UploadFailure.server => s.errServer,
  };

  void _point(Offset spot) {
    setState(() => _pointed = widget.locate(spot));
  }

  /// Back to the editor after a failure that sending again cannot fix:
  /// the next send seals a new report.
  void _editAgain() => setState(() {
    _shipment.unseal();
    _linkTaken = false;
    _failure = null;
    _drawingLost = false;
    _phase = _Phase.editing;
  });

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      child: Scaffold(
        body: switch (_phase) {
          _Phase.editing => _step == 0 ? _markStep() : _describeStep(),
          _Phase.sending when !_early => SafeArea(
            child: _message(
              child: const CircularProgressIndicator(),
              text: s.sending,
            ),
          ),
          // One screen, which changes when the report arrives.
          _Phase.sending || _Phase.done => SafeArea(child: _doneStep()),
          _Phase.failed => SafeArea(child: _failedView()),
        },
      ),
    );
  }

  Widget _doneStep() {
    final result = _result;
    return DoneStep(
      link: _link,
      arrived: result != null,
      changed: _linkChanged,
      held: result?.held ?? false,
      keyCustodyFailed: result?.keyCustodyFailed ?? false,
      strings: s,
      onTaken: () => _linkTaken = true,
      onClose: result == null ? widget.onClose : _closeDone,
    );
  }

  Widget _markStep() => MarkStep(
    capture: widget.capture,
    annotations: _annotations,
    tool: _tool,
    strings: s,
    pointed: _pointed,
    onTool: (tool) => setState(() => _tool = tool),
    onChanged: () => setState(() {}),
    onUndo: () => setState(() {
      if (_annotations.isNotEmpty) _annotations.removeLast();
    }),
    onPoint: _point,
    onClearPoint: () => setState(() => _pointed = null),
    onClose: _requestClose,
    onNext: () {
      _toStep(1);
      unawaited(_fitVideo());
    },
  );

  Widget _describeStep() => DescribeStep(
    capture: widget.capture,
    annotations: _annotations,
    strings: s,
    summary: widget.summary,
    light: widget.runtime.performance == null ? null : widget.runtime.light,
    sent: widget.runtime.sent.list,
    note: _note,
    kind: _kind,
    pointed: _pointed,
    onKind: (kind) => setState(() => _kind = kind),
    onClearPoint: () => setState(() => _pointed = null),
    onBack: () => _toStep(0),
    onSend: () {
      FocusManager.instance.primaryFocus?.unfocus();
      _send();
    },
  );

  Widget _message({required Widget child, required String text}) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          child,
          const SizedBox(height: 16),
          Text(text, textAlign: TextAlign.center),
        ],
      ),
    ),
  );

  Widget _failedView() {
    final failure = _failure ?? UploadFailure.server;
    final editAgain = _drawingLost || failure == UploadFailure.tooLarge;
    // Those texts already say the report is saved and when it goes out.
    final heldByPlan =
        failure == UploadFailure.quota || failure == UploadFailure.planLimit;
    final canRetry =
        !editAgain &&
        !heldByPlan &&
        failure != UploadFailure.suspended &&
        failure != UploadFailure.invalidKey;
    // They took the link while the report was being sent.
    final hasLink = _shipment.early != null && _linkTaken;
    // Scrolls: at 200 % text on a small phone the message and its buttons
    // are taller than the screen.
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _drawingLost ? s.errDrawing : _failureText(failure),
              textAlign: TextAlign.center,
            ),
            if (hasLink || (_saved && !heldByPlan)) ...[
              const SizedBox(height: 12),
              Text(
                !hasLink
                    ? s.savedForLater
                    : _saved
                    ? s.linkOpensLater
                    : s.linkWontOpen,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 16),
            if (canRetry) FilledButton(onPressed: _send, child: Text(s.retry)),
            if (editAgain)
              FilledButton(onPressed: _editAgain, child: Text(s.editAgain)),
            TextButton(onPressed: widget.onClose, child: Text(s.close)),
          ],
        ),
      ),
    );
  }
}
