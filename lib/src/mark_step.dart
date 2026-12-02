import 'package:material_ui/material_ui.dart';

import 'annotation_canvas.dart';
import 'annotations.dart';
import 'capture.dart';
import 'element_locator.dart';
import 'flow_style.dart';
import 'flow_tokens.g.dart';
import 'l10n.dart';
import 'report_details.dart';

/// Step 1: the screenshot fills the screen and the person marks it. No
/// keyboard, no fields. The controls float over the picture and fade while
/// a finger is on it, so they never hide what is being marked.
class MarkStep extends StatefulWidget {
  const MarkStep({
    super.key,
    required this.capture,
    required this.annotations,
    required this.tool,
    required this.strings,
    required this.onTool,
    required this.onChanged,
    required this.onUndo,
    required this.onPoint,
    required this.onClearPoint,
    required this.onClose,
    required this.onNext,
    this.pointed,
  });

  final ScreenCapture capture;
  final List<Annotation> annotations;
  final AnnotationTool tool;
  final NabrilaStrings strings;
  final ValueChanged<AnnotationTool> onTool;
  final VoidCallback onChanged;
  final VoidCallback onUndo;
  final ValueChanged<Offset> onPoint;
  final VoidCallback onClearPoint;
  final VoidCallback onClose;
  final VoidCallback onNext;
  final PointedElement? pointed;

  @override
  State<MarkStep> createState() => _MarkStepState();
}

class _MarkStepState extends State<MarkStep> {
  bool _busy = false;

  NabrilaStrings get s => widget.strings;

  /// Hidden and out of the way while a finger draws or moves the picture.
  Widget _floating(Widget child) => IgnorePointer(
    ignoring: _busy,
    child: AnimatedOpacity(
      opacity: _busy ? 0 : 1,
      duration: const Duration(milliseconds: 160),
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final pointed = widget.pointed;
    final fresh = widget.annotations.isEmpty && pointed == null;
    return SafeArea(
      child: Stack(
        children: [
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
              child: AnnotationCanvas(
                capture: widget.capture,
                annotations: widget.annotations,
                tool: widget.tool,
                onChanged: widget.onChanged,
                pointed: pointed == null
                    ? null
                    : Offset(pointed.xNorm, pointed.yNorm),
                onPoint: widget.onPoint,
                onBusy: (busy) {
                  if (busy != _busy) setState(() => _busy = busy);
                },
              ),
            ),
          ),
          Positioned(
            top: 10,
            left: 14,
            right: 14,
            child: _floating(
              SizedBox(
                height: 44,
                child: Stack(
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: RoundButton(
                        icon: Icons.close,
                        tooltip: s.cancel,
                        onPressed: widget.onClose,
                      ),
                    ),
                    const Align(
                      // Decoration only: a tap here marks the picture below.
                      child: IgnorePointer(
                        child: Glass(
                          radius: 16,
                          padding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                          child: StepDots(step: 0),
                        ),
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton(
                        onPressed: widget.onNext,
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(64, 44),
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                        ),
                        child: Text(s.next),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            left: 14,
            right: 14,
            bottom: 16,
            child: _floating(
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (pointed != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: PointedChip(
                        strings: s,
                        element: pointed,
                        onClear: widget.onClearPoint,
                      ),
                    )
                  else if (fresh)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: IgnorePointer(
                        child: Glass(
                          radius: 14,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          child: Text(
                            s.zoomHint,
                            style: const TextStyle(
                              color: FlowColors.textSoft,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ),
                    ),
                  _Tools(
                    strings: s,
                    tool: widget.tool,
                    onTool: widget.onTool,
                    onUndo: widget.annotations.isEmpty ? null : widget.onUndo,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The tools in one floating capsule; undo sits apart, after a line.
class _Tools extends StatelessWidget {
  const _Tools({
    required this.strings,
    required this.tool,
    required this.onTool,
    required this.onUndo,
  });

  final NabrilaStrings strings;
  final AnnotationTool tool;
  final ValueChanged<AnnotationTool> onTool;
  final VoidCallback? onUndo;

  Widget _tool(AnnotationTool value, IconData icon, String label) {
    final selected = tool == value;
    return IconButton(
      tooltip: label,
      isSelected: selected,
      onPressed: () => onTool(value),
      icon: Icon(icon),
      style:
          IconButton.styleFrom(
            fixedSize: const Size(48, 48),
            foregroundColor: FlowColors.text,
            backgroundColor: selected ? FlowColors.accent : Colors.transparent,
          ).copyWith(
            foregroundColor: WidgetStatePropertyAll(
              selected ? FlowColors.ink : FlowColors.text,
            ),
          ),
    );
  }

  @override
  Widget build(BuildContext context) => Glass(
    radius: 30,
    padding: const EdgeInsets.all(5),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _tool(AnnotationTool.pen, Icons.edit_outlined, strings.pen),
        const SizedBox(width: 4),
        _tool(AnnotationTool.block, Icons.rectangle, strings.hide),
        const SizedBox(width: 4),
        _tool(AnnotationTool.point, Icons.my_location, strings.point),
        Container(
          width: 1,
          height: 26,
          margin: const EdgeInsets.symmetric(horizontal: 8),
          color: FlowTokens.chromeDivider,
        ),
        IconButton(
          tooltip: strings.undo,
          onPressed: onUndo,
          icon: const Icon(Icons.undo),
          color: FlowColors.text,
          disabledColor: FlowColors.night500,
          style: IconButton.styleFrom(fixedSize: const Size(48, 48)),
        ),
      ],
    ),
  );
}
