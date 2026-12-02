import 'package:flutter/widgets.dart';

import 'annotations.dart';
import 'capture.dart';
import 'flow_tokens.g.dart';

/// [point] marks the one spot the report is about; it is not drawn on the
/// picture, the viewer shows it.
enum AnnotationTool { pen, block, point }

/// Most a person can zoom into the screenshot.
const double maxCanvasZoom = 5;

/// The frozen screenshot with a layer to draw strokes or opaque blocks on it.
///
/// One finger draws (or, with [AnnotationTool.point], a tap marks a spot);
/// two fingers zoom and move the picture, and never leave a line behind.
/// Coordinates are always kept on the picture, `0..1`, whatever the zoom.
class AnnotationCanvas extends StatefulWidget {
  const AnnotationCanvas({
    super.key,
    required this.capture,
    required this.annotations,
    required this.tool,
    required this.onChanged,
    this.pointed,
    this.onPoint,
    this.onBusy,
  });

  final ScreenCapture capture;
  final List<Annotation> annotations;
  final AnnotationTool tool;
  final VoidCallback onChanged;

  /// The marked spot, `0..1`.
  final Offset? pointed;
  final ValueChanged<Offset>? onPoint;

  /// True while a finger draws or moves the picture, so the screen can step
  /// its controls out of the way.
  final ValueChanged<bool>? onBusy;

  @override
  State<AnnotationCanvas> createState() => _AnnotationCanvasState();
}

class _AnnotationCanvasState extends State<AnnotationCanvas> {
  double _scale = 1;
  Offset _pan = Offset.zero;

  Annotation? _active;
  Offset? _start;
  Offset? _lastScreen;

  /// Fingers on the picture right now, and the mark the first of them made
  /// since they came down. A second finger turns that mark into the start
  /// of a pinch, so it goes away.
  int _fingers = 0;
  Annotation? _madeThisTouch;

  /// Two fingers came down: this gesture moves the picture until all lift.
  bool _moving = false;
  double _baseScale = 1;
  double _gestureScale = 1;
  Offset _basePan = Offset.zero;
  Offset _baseFocal = Offset.zero;

  /// Where on the picture (`0..1`) a spot of the box lands.
  Offset _toPicture(Offset local, Size size) {
    final inside = (local - _pan) / _scale;
    return Offset(
      (inside.dx / size.width).clamp(0.0, 1.0),
      (inside.dy / size.height).clamp(0.0, 1.0),
    );
  }

  void _onStart(ScaleStartDetails d, Size size) {
    widget.onBusy?.call(true);
    if (d.pointerCount > 1) {
      // Flutter ends the one-finger gesture and starts a new one when the
      // second finger lands: the line it left was not meant.
      _dropTouchMark();
      _beginMove(d.localFocalPoint, 1);
      return;
    }
    if (_scale > 1 && widget.tool == AnnotationTool.point) {
      // Zoomed in, one finger on the point tool moves the picture.
      _beginMove(d.localFocalPoint, 1);
      return;
    }
    if (widget.tool == AnnotationTool.point) return;
    final point = _toPicture(d.localFocalPoint, size);
    _start = point;
    _lastScreen = d.localFocalPoint;
    _active = widget.tool == AnnotationTool.pen
        ? Stroke([point])
        : Block(Rect.fromPoints(point, point));
    widget.annotations.add(_active!);
    _madeThisTouch = _active;
    widget.onChanged();
  }

  void _dropTouchMark() {
    final made = _madeThisTouch;
    if (made != null && widget.annotations.remove(made)) widget.onChanged();
    _madeThisTouch = null;
    _active = null;
    _start = null;
    _lastScreen = null;
  }

  void _beginMove(Offset focal, double gestureScale) {
    _moving = true;
    _baseScale = _scale;
    _gestureScale = gestureScale;
    _basePan = _pan;
    _baseFocal = focal;
  }

  void _onUpdate(ScaleUpdateDetails d, Size size) {
    if (!_moving && d.pointerCount > 1) {
      // The second finger came after the first one started a line: that
      // line was the start of a pinch, not a drawing.
      _dropTouchMark();
      _beginMove(d.localFocalPoint, d.scale);
    }
    if (_moving) {
      _move(d, size);
      return;
    }
    final active = _active;
    final start = _start;
    if (active == null || start == null) return;
    // Points closer than a pixel on screen add nothing but weight.
    final last = _lastScreen;
    if (last != null && (d.localFocalPoint - last).distance < 1.5) return;
    _lastScreen = d.localFocalPoint;
    final point = _toPicture(d.localFocalPoint, size);
    final next = switch (active) {
      Stroke(:final points) => Stroke([...points, point]),
      Block() => Block(Rect.fromPoints(start, point)),
    };
    widget.annotations[widget.annotations.length - 1] = next;
    _active = next;
    _madeThisTouch = next;
    widget.onChanged();
  }

  void _move(ScaleUpdateDetails d, Size size) {
    final ratio = _gestureScale == 0 ? 1.0 : d.scale / _gestureScale;
    final scale = (_baseScale * ratio).clamp(1.0, maxCanvasZoom);
    // The spot of the picture under the fingers stays under them.
    final anchor = (_baseFocal - _basePan) / _baseScale;
    final pan = d.localFocalPoint - anchor * scale;
    setState(() {
      _scale = scale;
      _pan = Offset(
        pan.dx.clamp(size.width * (1 - scale), 0.0),
        pan.dy.clamp(size.height * (1 - scale), 0.0),
      );
    });
  }

  void _onEnd() {
    final active = _active;
    // A block too small to see hides nothing: it was a slip.
    if (active is Block &&
        (active.rect.width < 0.01 || active.rect.height < 0.005)) {
      _dropActive();
    }
    _active = null;
    _start = null;
    _lastScreen = null;
    _moving = false;
    widget.onBusy?.call(false);
  }

  void _dropActive() {
    final active = _active;
    if (active != null &&
        widget.annotations.isNotEmpty &&
        identical(widget.annotations.last, active)) {
      widget.annotations.removeLast();
      widget.onChanged();
    }
    _active = null;
    _start = null;
    _lastScreen = null;
  }

  @override
  Widget build(BuildContext context) {
    final logical = widget.capture.logicalSize;
    return Center(
      child: AspectRatio(
        aspectRatio: logical.width / logical.height,
        child: LayoutBuilder(
          builder: (context, box) {
            final size = box.biggest;
            final pointing = widget.tool == AnnotationTool.point;
            final pointed = widget.pointed;
            return Listener(
              onPointerDown: (_) => _fingers++,
              onPointerUp: (_) => _lift(),
              onPointerCancel: (_) => _lift(),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: pointing
                    ? (d) => widget.onPoint?.call(
                        _toPicture(d.localPosition, size),
                      )
                    : null,
                onScaleStart: (d) => _onStart(d, size),
                onScaleUpdate: (d) => _onUpdate(d, size),
                onScaleEnd: (_) => _onEnd(),
                child: ClipRect(
                  child: Transform(
                    transform: Matrix4.identity()
                      ..translateByDouble(_pan.dx, _pan.dy, 0, 1)
                      ..scaleByDouble(_scale, _scale, 1, 1),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        RawImage(image: widget.capture.image, fit: BoxFit.fill),
                        CustomPaint(
                          painter: AnnotationPainter(widget.annotations),
                        ),
                        if (pointed != null)
                          CustomPaint(painter: _PointPainter(pointed)),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _lift() {
    _fingers = (_fingers - 1).clamp(0, 10);
    if (_fingers == 0) _madeThisTouch = null;
  }
}

/// The light on the marked spot.
const Color _pointColor = FlowTokens.light;

/// A target ring on the marked spot.
class _PointPainter extends CustomPainter {
  _PointPainter(this.point);

  final Offset point;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(point.dx * size.width, point.dy * size.height);
    canvas
      ..drawCircle(center, 18, Paint()..color = FlowTokens.lightGlow)
      ..drawCircle(
        center,
        18,
        Paint()
          ..color = _pointColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      )
      ..drawCircle(center, 4, Paint()..color = _pointColor);
  }

  @override
  bool shouldRepaint(_PointPainter old) => old.point != point;
}
