import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'annotations.dart';
import 'capture.dart';
import 'element_locator.dart';
import 'flow_style.dart';
import 'flow_tokens.g.dart';
import 'guard.dart';
import 'l10n.dart';
import 'loop_store.dart';
import 'manifest.dart';
import 'my_reports.dart';
import 'performance/light_switch.dart';
import 'report_details.dart';

/// Step 2: what kind of report, a note if the person wants one, and what is
/// sent, in plain words, right above Send. Nothing here is required: the
/// taps, the screens and the video already tell the steps.
///
/// The keyboard never traps the person: "Done", a tap outside the field or
/// a drag of the page closes it, and the page scrolls under it.
class DescribeStep extends StatefulWidget {
  const DescribeStep({
    super.key,
    required this.capture,
    required this.annotations,
    required this.strings,
    required this.summary,
    required this.note,
    required this.kind,
    required this.onKind,
    required this.onClearPoint,
    required this.onBack,
    required this.onSend,
    this.pointed,
    this.light,
    this.sent,
  });

  final ScreenCapture capture;
  final List<Annotation> annotations;
  final NabrilaStrings strings;
  final ReportSummary summary;
  final TextEditingController note;
  final String? kind;
  final ValueChanged<String?> onKind;
  final VoidCallback onClearPoint;

  /// Back to the drawing; also what the thumbnail does.
  final VoidCallback onBack;
  final VoidCallback onSend;
  final PointedElement? pointed;

  /// Shows how the app runs, live; null when the SDK does not measure it.
  final LightSwitch? light;

  /// The reports this phone sent before.
  final Future<List<SentReport>> Function()? sent;

  @override
  State<DescribeStep> createState() => _DescribeStepState();
}

class _DescribeStepState extends State<DescribeStep> {
  final FocusNode _focus = FocusNode();

  NabrilaStrings get s => widget.strings;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_refresh);
  }

  @override
  void dispose() {
    _focus
      ..removeListener(_refresh)
      ..dispose();
    super.dispose();
  }

  void _refresh() => setState(() {});

  /// The counter only shows near the limit: until then it is noise.
  Widget? _counter(
    BuildContext context, {
    required int currentLength,
    required bool isFocused,
    required int? maxLength,
  }) {
    if (maxLength == null || currentLength < maxLength * 0.8) return null;
    return Text('$currentLength / $maxLength');
  }

  @override
  Widget build(BuildContext context) {
    final pointed = widget.pointed;
    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
            child: SizedBox(
              height: 44,
              child: Stack(
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: RoundButton(
                      icon: Icons.arrow_back,
                      tooltip: s.back,
                      onPressed: widget.onBack,
                      glass: false,
                    ),
                  ),
                  const Align(child: StepDots(step: 1)),
                  if (_focus.hasFocus)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: _focus.unfocus,
                        child: Text(
                          s.done,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _Thumbnail(
                      capture: widget.capture,
                      annotations: widget.annotations,
                      label: s.editDrawing,
                      onTap: widget.onBack,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: KindPicker(
                        strings: s,
                        value: widget.kind,
                        onChanged: widget.onKind,
                      ),
                    ),
                  ],
                ),
                if (pointed != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: PointedChip(
                        strings: s,
                        element: pointed,
                        onClear: widget.onClearPoint,
                      ),
                    ),
                  ),
                const SizedBox(height: 16),
                TextField(
                  controller: widget.note,
                  focusNode: _focus,
                  maxLength: maxNoteLength,
                  minLines: 3,
                  maxLines: 8,
                  keyboardType: TextInputType.multiline,
                  textCapitalization: TextCapitalization.sentences,
                  buildCounter: _counter,
                  onTapOutside: (_) => _focus.unfocus(),
                  decoration: InputDecoration(
                    hintText: s.notePlaceholder,
                    filled: true,
                    fillColor: FlowTokens.night800,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: FlowTokens.night500),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: FlowTokens.night500),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(
                        color: FlowTokens.accent,
                        width: 1.5,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                _SentCard(strings: s, summary: widget.summary),
                if (widget.light case final light?)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: _LightChoice(strings: s, light: light),
                  ),
                if (widget.sent case final sent?)
                  MyReportsButton(strings: s, load: sent),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: widget.onSend,
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(52),
                ),
                child: Text(s.send),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Turns the light of the performance on or off. It is not part of the
/// report, so it sits below everything that is.
class _LightChoice extends StatelessWidget {
  const _LightChoice({required this.strings, required this.light});

  final NabrilaStrings strings;
  final LightSwitch light;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: light,
    builder: (context, on, _) => SwitchListTile(
      value: on,
      onChanged: (value) =>
          unawaited(SdkGuard.runAsync('light', () => light.choose(value))),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      title: Text(
        strings.liveShow,
        style: Theme.of(context).textTheme.titleSmall,
      ),
      subtitle: Text(
        strings.liveShowHint,
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: FlowTokens.textSoft),
      ),
    ),
  );
}

/// The marked screenshot, small. A tap goes back to the drawing.
class _Thumbnail extends StatelessWidget {
  const _Thumbnail({
    required this.capture,
    required this.annotations,
    required this.label,
    required this.onTap,
  });

  final ScreenCapture capture;
  final List<Annotation> annotations;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final logical = capture.logicalSize;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 72, maxHeight: 160),
        child: AspectRatio(
          aspectRatio: logical.width / logical.height,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Stack(
              fit: StackFit.expand,
              children: [
                RawImage(image: capture.image, fit: BoxFit.fill),
                CustomPaint(painter: AnnotationPainter(annotations)),
                Material(
                  type: MaterialType.transparency,
                  child: InkWell(onTap: onTap),
                ),
                const Positioned(
                  right: 4,
                  bottom: 4,
                  child: IgnorePointer(
                    child: CircleAvatar(
                      radius: 12,
                      backgroundColor: FlowTokens.accent,
                      child: Icon(
                        Icons.edit_outlined,
                        size: 14,
                        color: FlowTokens.ink,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// What gets sent, in short lines with an icon each. A tap opens the full
/// list.
class _SentCard extends StatelessWidget {
  const _SentCard({required this.strings, required this.summary});

  final NabrilaStrings strings;
  final ReportSummary summary;

  @override
  Widget build(BuildContext context) {
    final soft = Theme.of(context).textTheme.bodyMedium
        ?.copyWith(color: FlowTokens.textSoft);
    return Material(
      color: FlowTokens.night800,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: FlowTokens.night600),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showIncluded(context, strings, summary),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      strings.included,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Flexible: at 200 % text the link wraps instead of
                  // pushing the row past the card.
                  Flexible(
                    child: Text(
                      '${strings.seeDetails} ›',
                      textAlign: TextAlign.end,
                      style: const TextStyle(color: FlowTokens.accent),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              for (final (icon, line) in summary.glance(strings))
                _line(icon, line, soft),
              const Divider(height: 16, color: FlowTokens.night600),
              _line(Icons.lock_outline, strings.sendsEncrypted, soft),
            ],
          ),
        ),
      ),
    );
  }

  Widget _line(IconData icon, String text, TextStyle? style) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: FlowTokens.accent),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: style)),
      ],
    ),
  );
}
