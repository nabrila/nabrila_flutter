import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'clipboard.dart';
import 'flow_tokens.g.dart';
import 'l10n.dart';
import 'my_reports.dart';

/// The screen after a report goes out, or while it still does ([arrived]
/// false: a spinner where the check goes, D57): a check that draws itself, the light
/// of the firefly turning on beside it, and one action. The link is copied
/// as the screen opens, so there is nothing to tap to get it; Share hands
/// it to another app. The link itself is never shown (CL-26).
class DoneStep extends StatefulWidget {
  const DoneStep({
    super.key,
    required this.link,
    required this.strings,
    required this.onClose,
    this.onTaken,
    this.arrived = true,
    this.changed = false,
    this.held = false,
    this.keyCustodyFailed = false,
  });

  final String link;

  /// The server has the report; before that, it is still being sent.
  final bool arrived;

  /// [link] replaces the one shown while the report was being sent.
  final bool changed;
  final bool held;
  final NabrilaStrings strings;
  final VoidCallback onClose;

  /// The link was copied or shared: closing no longer loses it.
  final VoidCallback? onTaken;

  /// The link works, but the team's inbox could not keep the key.
  final bool keyCustodyFailed;

  @override
  State<DoneStep> createState() => _DoneStepState();
}

class _DoneStepState extends State<DoneStep>
    with SingleTickerProviderStateMixin {
  late final AnimationController _intro = AnimationController(
    vsync: this,
    duration: FlowTokens.durationDoneMark,
  )..addListener(_buzzOnCheck);

  /// Null while copying; false when the clipboard refused it.
  bool? _copied;
  bool _started = false;
  bool _buzzed = false;

  NabrilaStrings get s => widget.strings;

  @override
  void initState() {
    super.initState();
    _copy();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _playIntro();
  }

  @override
  void didUpdateWidget(DoneStep old) {
    super.didUpdateWidget(old);
    _playIntro();
    if (widget.link != old.link) {
      _copied = null;
      _copy();
    }
  }

  void _playIntro() {
    if (_started || !widget.arrived) return;
    _started = true;
    if (MediaQuery.disableAnimationsOf(context)) {
      _intro.value = 1;
    } else {
      _intro.forward();
    }
  }

  @override
  void dispose() {
    _intro.dispose();
    super.dispose();
  }

  Future<void> _copy() async {
    final link = widget.link;
    var copied = true;
    try {
      await copySecret(link);
    } on Object {
      copied = false;
    }
    // Another link came meanwhile: its own copy says how it went.
    if (mounted && link != widget.link) return;
    if (copied) widget.onTaken?.call();
    if (mounted) setState(() => _copied = copied);
  }

  Future<void> _share() async {
    if (await shareLink(widget.link)) widget.onTaken?.call();
  }

  /// One tap of the phone when the check closes, as a payment app does.
  void _buzzOnCheck() {
    if (_buzzed || _intro.value < _DoneMark.checkEnd) return;
    _buzzed = true;
    HapticFeedback.mediumImpact();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    // Scrolls: at 200 % text on a small phone the words and the buttons are
    // taller than the screen. Otherwise the mark sits in the middle and the
    // buttons stay under the thumb.
    return CustomScrollView(
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: FlowTokens.sizeDoneMaxWidth,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Spacer(),
                    Center(
                      child: widget.arrived
                          ? _DoneMark(progress: _intro)
                          : const SizedBox.square(
                              dimension: FlowTokens.sizeDoneMark,
                              child: Center(child: CircularProgressIndicator()),
                            ),
                    ),
                    const SizedBox(height: 32),
                    Semantics(
                      header: true,
                      liveRegion: true,
                      child: Text(
                        !widget.arrived
                            ? s.sending
                            : widget.held
                            ? s.linkHeld
                            : s.linkReady,
                        textAlign: TextAlign.center,
                        style: text.headlineSmall?.copyWith(
                          color: FlowTokens.text,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    _copyLine(text),
                    if (!widget.arrived || widget.changed) ...[
                      const SizedBox(height: 6),
                      Text(
                        widget.arrived ? s.linkChanged : s.linkSending,
                        textAlign: TextAlign.center,
                        style: text.bodyLarge?.copyWith(
                          color: FlowTokens.textSoft,
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      s.linkWarning,
                      textAlign: TextAlign.center,
                      style: text.bodySmall?.copyWith(color: FlowTokens.muted),
                    ),
                    if (widget.keyCustodyFailed && !widget.held) ...[
                      const SizedBox(height: 10),
                      Text(
                        s.keyCustodyFailed,
                        textAlign: TextAlign.center,
                        style: text.bodySmall?.copyWith(
                          color: FlowTokens.textSoft,
                        ),
                      ),
                    ],
                    const Spacer(),
                    const SizedBox(height: 32),
                    FilledButton.icon(
                      onPressed: _share,
                      icon: Icon(Icons.adaptive.share),
                      label: Text(s.share),
                    ),
                    const SizedBox(height: 4),
                    TextButton(
                      onPressed: widget.onClose,
                      style: TextButton.styleFrom(
                        minimumSize: const Size.fromHeight(
                          FlowTokens.sizeButtonMinHeight,
                        ),
                      ),
                      child: Text(s.close),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// Says the link is copied, or offers to copy it when the clipboard
  /// refused. Keeps its height while copying, so nothing jumps.
  Widget _copyLine(TextTheme text) {
    if (_copied == false) {
      return Center(
        child: TextButton.icon(
          onPressed: _copy,
          icon: const Icon(Icons.copy),
          label: Text(s.copy),
        ),
      );
    }
    return AnimatedOpacity(
      opacity: _copied == true ? 1 : 0,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : FlowTokens.durationStepDot,
      child: Text(
        s.linkCopiedAuto,
        textAlign: TextAlign.center,
        style: text.bodyLarge?.copyWith(color: FlowTokens.textSoft),
      ),
    );
  }
}

/// The check in its disc and the light of the firefly on the disc's edge.
/// The disc settles in, the check draws itself, then the light blinks on
/// twice and stays lit, as a firefly does.
class _DoneMark extends StatelessWidget {
  const _DoneMark({required this.progress});

  final Animation<double> progress;

  /// Where on the timeline the check closes.
  static const checkEnd = 0.62;

  static const _disc = Interval(0, 0.5, curve: Curves.easeOutExpo);
  static const _check = Interval(0.22, checkEnd, curve: Curves.easeOutCubic);
  static final _light = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween<double>(
        begin: 0,
        end: 1,
      ).chain(CurveTween(curve: Curves.easeOut)),
      weight: 30,
    ),
    TweenSequenceItem(tween: Tween<double>(begin: 1, end: 0.3), weight: 20),
    TweenSequenceItem(
      tween: Tween<double>(
        begin: 0.3,
        end: 1,
      ).chain(CurveTween(curve: Curves.easeOutExpo)),
      weight: 50,
    ),
  ]).chain(CurveTween(curve: const Interval(checkEnd - 0.04, 1)));

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: RepaintBoundary(
      child: AnimatedBuilder(
        animation: progress,
        builder: (context, _) {
          final t = progress.value;
          return CustomPaint(
            size: const Size.square(FlowTokens.sizeDoneMark),
            painter: _DoneMarkPainter(
              disc: _disc.transform(t),
              check: _check.transform(t),
              light: _light.transform(t),
            ),
          );
        },
      ),
    ),
  );
}

class _DoneMarkPainter extends CustomPainter {
  _DoneMarkPainter({
    required this.disc,
    required this.check,
    required this.light,
  });

  final double disc;
  final double check;
  final double light;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.width / 2;
    if (disc > 0) {
      canvas.drawCircle(
        center,
        radius * (0.72 + 0.28 * disc),
        Paint()
          ..color = FlowTokens.accentTint.withValues(
            alpha: FlowTokens.accentTint.a * disc.clamp(0, 1),
          ),
      );
    }
    if (check > 0) {
      final path = Path()
        ..moveTo(size.width * 0.31, size.height * 0.52)
        ..lineTo(size.width * 0.45, size.height * 0.65)
        ..lineTo(size.width * 0.70, size.height * 0.38);
      final drawn = Path();
      for (final metric in path.computeMetrics()) {
        drawn.addPath(
          metric.extractPath(0, metric.length * check),
          Offset.zero,
        );
      }
      canvas.drawPath(
        drawn,
        Paint()
          ..color = FlowTokens.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = FlowTokens.sizeDoneMarkStroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }
    if (light > 0) {
      const angle = -math.pi / 4;
      final spot =
          center + Offset(math.cos(angle), math.sin(angle)) * radius * 0.86;
      const core = FlowTokens.sizeDoneLight / 2;
      canvas
        ..drawCircle(
          spot,
          core + FlowTokens.spaceDoneLightGlow * light,
          Paint()
            ..color = FlowTokens.lightGlow.withValues(
              alpha: FlowTokens.lightGlow.a * light,
            )
            ..maskFilter = const MaskFilter.blur(
              BlurStyle.normal,
              FlowTokens.spaceDoneLightGlow / 2,
            ),
        )
        // A ring of the night around the light parts it from the disc.
        ..drawCircle(
          spot,
          core + 3,
          Paint()
            ..color = FlowTokens.night900.withValues(
              alpha: math.min(1, light * 3),
            ),
        )
        ..drawCircle(
          spot,
          core,
          Paint()..color = FlowTokens.light.withValues(alpha: light),
        );
    }
  }

  @override
  bool shouldRepaint(_DoneMarkPainter old) =>
      old.disc != disc || old.check != check || old.light != light;
}
