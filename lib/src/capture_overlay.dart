import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'annotation_canvas.dart';
import 'annotations.dart';
import 'capture.dart';
import 'clipboard.dart';
import 'describe_step.dart';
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
    this.locate,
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
  final PointedElement Function(Offset spot)? locate;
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
    this.locate,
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
  final PointedElement Function(Offset spot)? locate;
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
  bool _copied = false;

  /// The drawings could not go on the screenshot; nothing was sent.
  bool _drawingLost = false;

  /// 0: mark the screenshot. 1: say what happened and send.
  int _step = 0;

  /// The discard question is on screen.
  bool _asking = false;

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
    widget.runtime.delivery.release(_shipment.pending);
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
  /// when something would be lost). While sending it waits.
  void _onBack() {
    switch (_phase) {
      case _Phase.editing:
        if (_step == 1) {
          _toStep(0);
        } else {
          _requestClose();
        }
      case _Phase.sending:
        return;
      case _Phase.done || _Phase.failed:
        widget.onClose();
    }
  }

  Future<void> _requestClose() async {
    if (!_dirty) {
      widget.onClose();
      return;
    }
    if (_asking) return;
    _asking = true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: FlowColors.night700,
        title: Text(s.discardTitle),
        content: Text(s.discardBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(s.keepEditing),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: FlowColors.danger),
            child: Text(s.discard),
          ),
        ],
      ),
    );
    _asking = false;
    if (discard == true && mounted) widget.onClose();
  }

  Future<void> _send() async {
    // A double tap reaches here twice before the button is gone; a second
    // seal would make a second, different report.
    if (_phase == _Phase.sending) return;
    setState(() => _phase = _Phase.sending);
    try {
      // Seals, saves, sends and lets go of the report, in that order.
      final outcome = await widget.runtime.delivery.send(_shipment, _seal);
      if (!mounted) return;
      final result = outcome.result;
      if (result == null) {
        _fail(outcome.failure!, saved: outcome.saved);
        return;
      }
      setState(() {
        _result = result;
        _phase = _Phase.done;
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

  Future<SealedReport> _seal() async {
    final png = await screenshotToSend(
      widget.capture.image,
      widget.capture.png,
      _annotations,
    );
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
    final locate = widget.locate;
    setState(
      () => _pointed = locate != null
          ? locate(spot)
          : PointedElement(xNorm: spot.dx, yNorm: spot.dy),
    );
  }

  Future<void> _copy(String link) async {
    await copySecret(link);
    if (mounted) setState(() => _copied = true);
  }

  /// Back to the editor after a failure that sending again cannot fix:
  /// the next send seals a new report.
  void _editAgain() => setState(() {
    _shipment.sealed = null;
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
          _Phase.sending => SafeArea(
            child: _message(
              child: const CircularProgressIndicator(),
              text: s.sending,
            ),
          ),
          _Phase.done => SafeArea(child: _doneView(_result!)),
          _Phase.failed => SafeArea(child: _failedView()),
        },
      ),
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
    onUndo: () => setState(_annotations.removeLast),
    onPoint: _point,
    onClearPoint: () => setState(() => _pointed = null),
    onClose: _requestClose,
    onNext: () => _toStep(1),
  );

  Widget _describeStep() => DescribeStep(
    capture: widget.capture,
    annotations: _annotations,
    strings: s,
    summary: widget.summary,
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

  Widget _doneView(UploadResult result) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Center(
              child: CircleAvatar(
                radius: 36,
                backgroundColor: FlowTokens.accentTint,
                child: Icon(Icons.check, size: 38, color: FlowColors.accent),
              ),
            ),
            const SizedBox(height: 20),
            Text(
              s.linkReady,
              style: Theme.of(context).textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            // The key is copied or shared, never shown whole.
            Text(maskedLink(result.link)),
            const SizedBox(height: 12),
            Text(s.linkWarning, style: Theme.of(context).textTheme.bodySmall),
            if (result.keyCustodyFailed) ...[
              const SizedBox(height: 8),
              Text(
                s.keyCustodyFailed,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () => _copy(result.link),
              icon: Icon(_copied ? Icons.check : Icons.copy),
              label: Text(_copied ? s.copied : s.copy),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () =>
                  SharePlus.instance.share(ShareParams(text: result.link)),
              icon: const Icon(Icons.ios_share),
              label: Text(s.share),
            ),
            TextButton(onPressed: widget.onClose, child: Text(s.close)),
          ],
        ),
      ),
    );
  }

  Widget _failedView() {
    final failure = _failure ?? UploadFailure.server;
    final editAgain = _drawingLost || failure == UploadFailure.tooLarge;
    // Those texts already say the report is saved and when it goes out.
    final heldByPlan =
        failure == UploadFailure.quota || failure == UploadFailure.planLimit;
    final canRetry =
        !editAgain &&
        failure != UploadFailure.quota &&
        failure != UploadFailure.planLimit &&
        failure != UploadFailure.suspended &&
        failure != UploadFailure.invalidKey;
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
            if (_saved && !heldByPlan) ...[
              const SizedBox(height: 12),
              Text(
                s.savedForLater,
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
