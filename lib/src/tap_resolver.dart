import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'design_widgets.dart';
import 'events.dart' show clip;
import 'mask.dart';
import 'masking/mask_routes.dart';
import 'masking/mask_zones.dart';

const int _maxHintLength = 80;

/// Material 3 builds an `IconButton` about 60 levels above its glyph.
const int _maxAncestors = 80;
const int _maxTextDepth = 8;

/// A hard stop under [_maxTextDepth], counting every layer.
const int _maxTextLayers = 48;

/// What a tap touched: a short text, whether it landed inside a
/// [NabrilaMask] or on what one shows somewhere else (then there is never a
/// hint, and the tap keeps no coordinates) and whether it landed on a text field (then the way of the
/// finger is not kept: it goes over what was typed).
typedef TapTarget = ({String? hint, bool masked, bool field});

/// Works out what a tap touched, as a short text. Returns null when nothing
/// useful can be said, and always null inside a [NabrilaMask]. A text field is
/// named by the words its developer wrote for it (its label or placeholder,
/// see [fieldLabel]), or "TextField" without them: the typed value is never
/// read.
///
/// Release builds can minify widget type names, so a type fallback may look
/// like `Xa`; labels from `Semantics`, `Text` and tooltips are always exact.
///
/// With [typeFallback] false it only returns real text (a label, a tooltip,
/// a visible text), never a widget type name.
String? resolveTapHint(
  Element root,
  List<RenderObject> hitPath, {
  bool typeFallback = true,
}) => resolveTap(root, hitPath, typeFallback: typeFallback).hint;

/// What walking the elements under a tap found: the element that owns each
/// render object of the hit path, whether any of them is inside a
/// [NabrilaMask], and whether any is inside a text field (with the words of the
/// outermost one, if it has any).
typedef TapScan = ({
  Map<RenderObject, Element> found,
  bool masked,
  bool textField,
  String? label,
});

/// [resolveTapHint], also telling whether the tap was inside a mask.
TapTarget resolveTap(
  Element root,
  List<RenderObject> hitPath, {
  bool typeFallback = true,
}) {
  if (hitPath.isEmpty) return (hint: null, masked: false, field: false);
  return describeTap(
    scanTap(root, hitPath),
    hitPath,
    typeFallback: typeFallback,
  );
}

/// Walks the elements under [root] once to find the owner of each render
/// object of [hitPath], and where it sits (see [TapScan]).
@visibleForTesting
TapScan scanTap(Element root, List<RenderObject> hitPath) {
  final wanted = hitPath.toSet();
  // The hit path and every render object above it.
  final chain = <RenderObject>{};
  for (final object in hitPath) {
    for (
      RenderObject? up = object;
      up != null && chain.add(up);
      up = up.parent
    ) {}
  }
  // What can be found under [root]: the render objects above it (the view,
  // the widgets that wrap the app) are in the hit path but own no element
  // below it.
  final reachable = {...wanted};
  for (
    RenderObject? above = root.renderObject?.parent;
    above != null;
    above = above.parent
  ) {
    reachable.remove(above);
  }

  final found = <RenderObject, Element>{};
  var masked = false;
  var textField = false;
  String? label;
  var pending = {...reachable};

  // [field] is null outside a text field, and inside one the words of the
  // outermost field ('' when it has none). With [prune], a render object that
  // is neither hit nor above a hit one hides nothing wanted below it.
  void visit(Element element, bool inMask, String? field, bool prune) {
    // Every render object that can be found is: the rest of the tree owns
    // none of them.
    if (pending.isEmpty) return;
    final widget = element.widget;
    final mask =
        inMask ||
        widget is NabrilaMask ||
        MaskRoutes.holds(element) ||
        (widget is CompositedTransformFollower && MaskZones.ties(widget.link));
    final inField =
        field ?? (isTextField(widget) ? fieldLabel(widget) ?? '' : null);
    // Only a RenderObjectElement owns its render object: on any other
    // element `renderObject` walks down to the first one below it.
    if (element is RenderObjectElement) {
      final object = element.renderObject;
      if (prune && !chain.contains(object)) return;
      if (wanted.contains(object)) {
        found.putIfAbsent(object, () => element);
        pending.remove(object);
        if (mask) masked = true;
        if (inField != null) {
          textField = true;
          if (inField.isNotEmpty) label ??= inField;
        }
      }
    }
    element.visitChildElements((child) => visit(child, mask, inField, prune));
  }

  visit(root, false, null, true);
  if (pending.isNotEmpty) {
    // Some render object hangs from somewhere else than its element's
    // parent (an `OverlayPortal`, a nested view, a layer drawn over its
    // siblings): look at every element, as there is no shortcut to take.
    found.clear();
    masked = false;
    textField = false;
    label = null;
    pending = {...reachable};
    visit(root, false, null, false);
  }
  return (found: found, masked: masked, textField: textField, label: label);
}

/// Turns a [TapScan] into what the tap touched.
@visibleForTesting
TapTarget describeTap(
  TapScan scan,
  List<RenderObject> hitPath, {
  bool typeFallback = true,
}) {
  if (scan.masked) return (hint: null, masked: true, field: scan.textField);
  if (scan.textField) {
    return (
      hint: clip(scan.label ?? 'TextField', _maxHintLength),
      masked: false,
      field: true,
    );
  }

  for (final object in hitPath) {
    final element = scan.found[object];
    if (element == null) continue;
    final named = _hintFor(element, typeFallback);
    final hint = named.hint;
    if (hint != null) {
      return (hint: clip(hint, _maxHintLength), masked: false, field: false);
    }
    // Landed on a piece of the framework: the render objects further up
    // would only name some unrelated screen, so the tap keeps its position.
    if (named.internal) break;
  }
  return (hint: null, masked: false, field: false);
}

/// Subtrees whose text never names a tap: masked content and what a person
/// typed.
bool _isProtected(Widget widget) =>
    widget is NabrilaMask || isTextField(widget);

({String? hint, bool internal}) _hintFor(Element start, bool typeFallback) {
  String? label = _directLabel(start.widget);
  if (label != null) return (hint: label, internal: false);

  String? fallback;
  String? actionable;
  var steps = 0;
  // The tap landed on a piece of the framework (the dim layer of a dialog):
  // no type name, only a label if one is found on the way up.
  var internal = _isFrameworkInternal(start.widget);
  start.visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    // A dialog's barrier is above the tap and says nothing about it.
    if (_isBarrier(widget)) internal = true;
    label = _directLabel(widget);
    if (label == null && _isActionable(widget)) {
      label = firstText(ancestor);
      // `IconButton` says more than the `RawGestureDetector` inside it.
      if (actionable == null &&
          _isNamedWidget(widget) &&
          !_isPlumbing(widget)) {
        actionable = _typeName(widget);
      }
    }
    if (label == null &&
        fallback == null &&
        _isNamedWidget(widget) &&
        !_isPlumbing(widget) &&
        !_isFrameworkInternal(widget)) {
      // Nothing with a name of its own between the tap and what holds the
      // screens: a bare page, or one that was still on its way in.
      if (widget is Navigator || widget is Overlay) {
        internal = true;
      } else if (!_isHelper(widget)) {
        fallback = _typeName(widget);
      }
    }
    steps++;
    return label == null &&
        actionable == null &&
        !internal &&
        steps < _maxAncestors;
  });
  if (label != null || !typeFallback) return (hint: label, internal: false);
  if (actionable != null) return (hint: actionable, internal: false);
  if (internal) return (hint: null, internal: true);
  return (hint: fallback, internal: false);
}

/// Types of Flutter that sit behind or around the app's screens (the dim
/// layer of a dialog, the animation of a sheet) and are never what a person
/// touched: a tap on them keeps only its position. By name, because the same
/// widgets live in the framework and in the bundled Material and Cupertino
/// packages.
const Set<String> _frameworkInternals = {
  'ModalBarrier',
  'AnimatedModalBarrier',
  'Scrim',
  'AnimatedPhysicalModel',
  'PhysicalModel',
  'PhysicalShape',
  'AnimatedOpacity',
  'AnimatedDefaultTextStyle',
  'FadeTransition',
  'ScaleTransition',
  'SlideTransition',
};

bool _isBarrier(Widget widget) => switch (_typeName(widget)) {
  'ModalBarrier' || 'AnimatedModalBarrier' || 'Scrim' => true,
  _ => false,
};

bool _isFrameworkInternal(Widget widget) =>
    _frameworkInternals.contains(_typeName(widget));

/// Widgets every button and every list is built from: their names tell
/// nothing.
bool _isPlumbing(Widget widget) =>
    isMaterialPlumbing(widget) ||
    widget is Scrollable ||
    widget is ListenableBuilder ||
    widget is StretchEffect ||
    widget is StretchingOverscrollIndicator ||
    widget is GlowingOverscrollIndicator ||
    widget is RawScrollbar ||
    widget is GestureDetector ||
    widget is RawGestureDetector ||
    widget is Listener ||
    widget is MouseRegion ||
    widget is Semantics ||
    widget is Focus ||
    widget is Actions ||
    widget is Shortcuts ||
    widget is DefaultTextStyle ||
    widget is IconTheme;

/// Widgets that place, move, build or watch what the app wrote. A tap on a
/// bare spot of theirs is named after the app's own widget around them
/// (`PlanCard`, not the `Container` in it): that is what leads to the code.
bool _isHelper(Widget widget) {
  final name = _typeName(widget);
  return _helpers.contains(name) || _helperEnding.hasMatch(name);
}

/// By convention, in Flutter and in the packages apps are written with
/// (`BlocBuilder`, `Consumer`, `MultiProvider`).
final RegExp _helperEnding = RegExp(
  r'(?:Builder|Consumer|Listener|Observer|Provider|Scope|Selector|Transition)$',
);

const Set<String> _helpers = {
  'AnimatedAlign',
  'AnimatedContainer',
  'AnimatedCrossFade',
  'AnimatedFractionallySizedBox',
  'AnimatedPadding',
  'AnimatedPositioned',
  'AnimatedPositionedDirectional',
  'AnimatedRotation',
  'AnimatedScale',
  'AnimatedSize',
  'AnimatedSlide',
  'AnimatedSwitcher',
  'AnimatedTheme',
  'AutofillGroup',
  'AutomaticKeepAlive',
  'CallbackShortcuts',
  'Container',
  'CupertinoPageScaffold',
  'CupertinoScrollbar',
  'CupertinoTabScaffold',
  'CupertinoTabView',
  'CupertinoTheme',
  'CustomScrollView',
  'DefaultTabController',
  'Dismissible',
  'DisplayFeatureSubScreen',
  'DragTarget',
  'Draggable',
  'FocusTraversalGroup',
  'FocusableActionDetector',
  'Form',
  'FormField',
  'GridView',
  'Hero',
  'Ink',
  'InteractiveViewer',
  'KeyedSubtree',
  'ListView',
  'LongPressDraggable',
  'NestedScrollView',
  'PageStorage',
  'PageView',
  'PreferredSize',
  'RefreshIndicator',
  'ReorderableListView',
  'SafeArea',
  'Scaffold',
  'ScaffoldMessenger',
  'Scrollbar',
  'SelectableRegion',
  'SelectionArea',
  'SingleChildScrollView',
  'TabBarView',
  'TextSelectionGestureDetector',
  'Theme',
  'TickerMode',
  'Visibility',
};

/// `Foo<Bar>` → `Foo`.
String _typeName(Widget widget) {
  final name = widget.runtimeType.toString();
  final generic = name.indexOf('<');
  return generic > 0 ? name.substring(0, generic) : name;
}

bool _isActionable(Widget widget) =>
    isMaterialTapTarget(widget) || isInkResponse(widget);

bool _isNamedWidget(Widget widget) =>
    (widget is StatelessWidget || widget is StatefulWidget) &&
    !widget.runtimeType.toString().startsWith('_');

String? _directLabel(Widget widget) {
  String? value;
  if (widget is Semantics) {
    value = widget.properties.label ?? widget.properties.tooltip;
  } else if (widget is Text) {
    value = widget.data ?? widget.textSpan?.toPlainText();
  } else if (widget is RichText) {
    value = widget.text.toPlainText();
  } else if (tooltipMessage(widget) case final message?) {
    value = message;
  } else if (widget is Icon) {
    value = widget.semanticLabel;
  }
  // Icon fonts draw their glyphs from the Private Use Area: an icon's
  // "text" is a character nobody can read.
  final trimmed = value?.replaceAll(_privateUse, '').trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

final RegExp _privateUse = RegExp(
  '[\u{E000}-\u{F8FF}\u{F0000}-\u{FFFFD}\u{100000}-\u{10FFFD}]',
  unicode: true,
);

/// The first visible text under [element], never inside a [NabrilaMask]
/// or a text field: a button with a masked card number in it is named by
/// its other text, or not at all.
///
/// [depth] counts only the widgets an app writes: an `InkWell` builds a
/// dozen private and plumbing layers before its child, and those do not
/// use up the search.
@visibleForTesting
String? firstText(Element element, [int depth = 0, int layers = 0]) {
  final widget = element.widget;
  if (depth > _maxTextDepth || layers > _maxTextLayers) return null;
  if (_isProtected(widget)) return null;
  final own = _directLabel(widget);
  if (own != null) return own;
  final next = _isFrameworkLayer(widget) ? depth : depth + 1;
  String? result;
  element.visitChildElements((child) {
    result ??= firstText(child, next, layers + 1);
  });
  return result;
}

/// A layer the framework adds around what the app wrote: a private widget
/// or plumbing.
bool _isFrameworkLayer(Widget widget) =>
    widget.runtimeType.toString().startsWith('_') || _isPlumbing(widget);

/// Hit-tests [position] (in the root coordinate space) and returns the render
/// objects under it, deepest first.
List<RenderObject> hitRenderObjects(int viewId, Offset position) {
  final result = HitTestResult();
  GestureBinding.instance.hitTestInView(result, position, viewId);
  return [
    for (final entry in result.path)
      if (entry.target is RenderObject) entry.target as RenderObject,
  ];
}
