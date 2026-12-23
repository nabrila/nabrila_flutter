import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:material_ui/material_ui.dart';

import '../flow_tokens.g.dart';
import '../l10n.dart';
import 'live_reading.dart';
import 'performance_card.dart';
import 'performance_meter.dart';
import 'performance_rules.dart';

/// The color that stands for [level]. It never says anything alone: a word
/// or a number always goes with it.
Color levelColor(Level? level) => switch (level) {
  Level.good => FlowTokens.levelGood,
  Level.fair => FlowTokens.levelFair,
  Level.poor => FlowTokens.levelPoor,
  null => FlowTokens.muted,
};

/// A small light over the app that says how it runs on this phone right now.
/// A tap opens the numbers, a drag moves it out of the way, and when the app
/// freezes the edge of the screen lights up with it.
///
/// It is outside of what the report captures. It draws at most twice a
/// second, and never while the app rests.
class PerformanceLight extends StatefulWidget {
  const PerformanceLight({
    super.key,
    required this.meter,
    required this.strings,
    required this.onHide,
  });

  final PerformanceMeter meter;
  final NabrilaStrings strings;
  final VoidCallback onHide;

  @override
  State<PerformanceLight> createState() => _PerformanceLightState();
}

class _PerformanceLightState extends State<PerformanceLight> {
  static const Duration _between = Duration(milliseconds: 500);

  /// How long a freeze stays written on the light, and its edge lit. One
  /// flash a second at most, a third of what WCAG 2.3.1 calls safe.
  static const Duration _tellFor = Duration(seconds: 3);
  static const Duration _flashFor = Duration(milliseconds: 700);

  LiveReading _reading = const LiveReading();
  bool _open = false;
  Offset _moved = Offset.zero;

  /// The freeze being told, and when the last one seen ended.
  int? _stallMs;
  int _seen = 0;
  bool _flash = false;

  Timer? _wait;
  Timer? _tell;
  Timer? _dark;

  NabrilaStrings get s => widget.strings;

  @override
  void initState() {
    super.initState();
    _seen = widget.meter.now;
    widget.meter.changes.addListener(_changed);
    _reading = widget.meter.read();
  }

  @override
  void dispose() {
    widget.meter.changes.removeListener(_changed);
    _wait?.cancel();
    _tell?.cancel();
    _dark?.cancel();
    super.dispose();
  }

  void _changed() {
    if (_wait != null) return;
    _wait = Timer(Duration.zero, () {
      _refresh();
      _wait = Timer(_between, () {
        _wait = null;
        if (_stale) _changed();
      });
    });
  }

  /// Something changed while the light was waiting to draw again.
  bool get _stale => mounted && widget.meter.read() != _reading;

  void _refresh() {
    if (!mounted) return;
    final reading = widget.meter.read();
    final stall = widget.meter.log.stalls.lastOrNull;
    final froze = stall != null && stall.to > _seen;
    if (!froze && reading == _reading) return;
    if (froze) {
      _seen = stall.to;
      _stallMs = (stall.lost / 1000).round();
      _tell?.cancel();
      _tell = Timer(_tellFor, () => _set(() => _stallMs = null));
      if (_dark == null) {
        _flash = true;
        _dark = Timer(_flashFor, () {
          _set(() => _flash = false);
          _dark = Timer(const Duration(seconds: 1) - _flashFor, () {
            _dark = null;
          });
        });
      }
    }
    _set(() => _reading = reading);
  }

  /// Draws, and tells the meter that the picture is not the app's.
  void _set(VoidCallback change) {
    if (!mounted) return;
    widget.meter.willDraw();
    setState(change);
  }

  String get _word => switch (_reading.level) {
    Level.good => s.liveGood,
    Level.fair => s.liveFair,
    Level.poor => s.livePoor,
    null => s.liveWaiting,
  };

  @override
  Widget build(BuildContext context) {
    final stall = _stallMs;
    final level = stall == null
        ? _reading.level
        : PerformanceRules.answer(stall);
    final text = stall == null
        ? _word
        : s.liveStalled.replaceAll('{ms}', '$stall');
    final window =
        MediaQuery.maybeSizeOf(context) ??
        View.of(context).physicalSize / View.of(context).devicePixelRatio;
    final safe = MediaQuery.maybePaddingOf(context) ?? EdgeInsets.zero;
    final top = (safe.top + 4 + _moved.dy).clamp(
      safe.top,
      math.max(safe.top, window.height - safe.bottom - 48),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_flash)
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: levelColor(level), width: 6),
              ),
            ),
          ),
        Positioned(
          top: top.toDouble(),
          left: _moved.dx,
          right: -_moved.dx,
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: math.min(320, window.width - 24),
              ),
              child: GestureDetector(
                onPanUpdate: (drag) => _drag(drag.delta, window),
                child: _open
                    ? PerformanceCard(
                        reading: _reading,
                        strings: s,
                        debug: kDebugMode,
                        maxHeight: math.max(
                          120,
                          window.height - top - safe.bottom - 12,
                        ),
                        onClose: () => _set(() => _open = false),
                        onHide: widget.onHide,
                      )
                    : _pill(level, text),
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _drag(Offset by, Size window) {
    final side = math.max(0.0, window.width / 2 - 48);
    _set(() {
      _moved = Offset(
        (_moved.dx + by.dx).clamp(-side, side),
        (_moved.dy + by.dy).clamp(0, math.max(0, window.height - 48)),
      );
    });
  }

  /// While the app runs well it is only a green tick, to cover as little as
  /// it can; it says a word when there is something to say.
  Widget _pill(Level? level, String text) {
    final quiet = level == Level.good;
    return Semantics(
      button: true,
      label: '${s.liveTitle}: $text',
      excludeSemantics: true,
      onTap: () => _set(() => _open = true),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _set(() => _open = true),
        // Room around it, so a finger finds it.
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Material(
            color: FlowTokens.floatingSurface,
            shape: StadiumBorder(
              side: BorderSide(color: levelColor(level), width: 1.5),
            ),
            child: Padding(
              padding: quiet
                  ? const EdgeInsets.all(6)
                  : const EdgeInsets.fromLTRB(10, 5, 12, 5),
              child: quiet
                  ? Icon(Icons.check, size: 14, color: levelColor(level))
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        LevelDot(level: level),
                        const SizedBox(width: 7),
                        Flexible(
                          child: Text(
                            text,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: FlowTokens.floatingIcon,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              height: 1.2,
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
