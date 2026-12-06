import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'flow_tokens.g.dart';

/// The draggable button that opens the capture flow. It keeps its own spot
/// and sits inside the window.
class FloatingReportButton extends StatefulWidget {
  const FloatingReportButton({
    super.key,
    required this.label,
    required this.onOpen,
  });

  /// What a screen reader says for the button.
  final String label;
  final VoidCallback onOpen;

  @override
  State<FloatingReportButton> createState() => _FloatingReportButtonState();
}

class _FloatingReportButtonState extends State<FloatingReportButton> {
  Offset _offset = const Offset(16, 120);

  @override
  Widget build(BuildContext context) {
    final size =
        MediaQuery.maybeSizeOf(context) ??
        View.of(context).physicalSize / View.of(context).devicePixelRatio;
    final clamped = clampButtonOffset(_offset, size);
    return Positioned(
      right: clamped.dx,
      bottom: clamped.dy,
      child: GestureDetector(
        onPanUpdate: (d) => setState(() {
          _offset = clampButtonOffset(clamped - d.delta, size);
        }),
        child: Semantics(
          button: true,
          label: widget.label,
          child: Material(
            color: FlowTokens.floatingSurface,
            elevation: 6,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: widget.onOpen,
              child: const SizedBox(
                width: 48,
                height: 48,
                child: Icon(
                  Icons.bug_report_outlined,
                  color: FlowTokens.floatingIcon,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Size of the floating button's touch area.
const double _buttonExtent = 56;

/// Where the floating button may sit: inside the window, measured from its
/// bottom right corner. A window smaller than the button (a split screen,
/// a picture-in-picture app) pins it to the corner instead of failing.
@visibleForTesting
Offset clampButtonOffset(Offset wanted, Size window) => Offset(
  wanted.dx.clamp(0, math.max(0, window.width - _buttonExtent)),
  wanted.dy.clamp(0, math.max(0, window.height - _buttonExtent)),
);
