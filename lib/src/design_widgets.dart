// Apps written before Flutter 3.50 build their screens with the Material and
// Cupertino libraries bundled in Flutter; newer apps use the `material_ui` and
// `cupertino_ui` packages. Both define the same widgets as different types,
// so a `TextField` from one is not a `TextField` from the other. The SDK
// reads the app's widget tree, so it has to know both. Its own screens use
// only the packages.
//
// Delete the two bundled imports once Flutter removes those libraries.
// ignore_for_file: deprecated_member_use
import 'package:cupertino_ui/cupertino_ui.dart' as cupertino;
import 'package:flutter/cupertino.dart' as bundled_cupertino;
import 'package:flutter/material.dart' as bundled;
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' as material;

/// A field where a person types: what is in it is never read.
bool isTextField(Widget widget) =>
    widget is EditableText ||
    widget is material.TextField ||
    widget is bundled.TextField ||
    widget is cupertino.CupertinoTextField ||
    widget is bundled_cupertino.CupertinoTextField;

/// The words a developer wrote to name the field [widget]: its label, else its
/// placeholder. Never what a person typed in it. Null for widgets that are
/// not fields or fields with no such words.
String? fieldLabel(Widget widget) {
  final words = switch (widget) {
    material.TextField(:final decoration) =>
      decoration?.labelText ?? decoration?.hintText,
    bundled.TextField(:final decoration) =>
      decoration?.labelText ?? decoration?.hintText,
    cupertino.CupertinoTextField(:final placeholder) => placeholder,
    bundled_cupertino.CupertinoTextField(:final placeholder) => placeholder,
    _ => null,
  };
  final trimmed = words?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

/// Material paints the ink of its descendants behind their layout.
bool isMaterialInk(Object? object) =>
    object is material.MaterialInkController ||
    object is bundled.MaterialInkController;

/// Material pieces every button is built from: their names tell nothing.
bool isMaterialPlumbing(Widget widget) =>
    widget is material.InkResponse ||
    widget is bundled.InkResponse ||
    widget is material.Material ||
    widget is bundled.Material;

/// An `InkWell` or `InkResponse`: the tap area of most hand-made buttons,
/// named by the text inside it.
bool isInkResponse(Widget widget) =>
    widget is material.InkResponse || widget is bundled.InkResponse;

/// Material widgets a person taps, as named in a tap's hint.
bool isMaterialTapTarget(Widget widget) =>
    widget is material.ButtonStyleButton ||
    widget is bundled.ButtonStyleButton ||
    widget is material.IconButton ||
    widget is bundled.IconButton ||
    widget is material.FloatingActionButton ||
    widget is bundled.FloatingActionButton ||
    widget is material.ListTile ||
    widget is bundled.ListTile ||
    widget is material.Chip ||
    widget is bundled.Chip ||
    widget is material.Tab ||
    widget is bundled.Tab ||
    widget is material.BottomNavigationBar ||
    widget is bundled.BottomNavigationBar ||
    widget is material.NavigationDestination ||
    widget is bundled.NavigationDestination ||
    widget is material.InkResponse ||
    widget is bundled.InkResponse;

/// Material widgets that stand for one control when a person points at it.
bool isMaterialControl(Widget widget) =>
    widget is material.ButtonStyleButton ||
    widget is bundled.ButtonStyleButton ||
    widget is material.IconButton ||
    widget is bundled.IconButton ||
    widget is material.FloatingActionButton ||
    widget is bundled.FloatingActionButton ||
    widget is material.ListTile ||
    widget is bundled.ListTile ||
    widget is material.Chip ||
    widget is bundled.Chip ||
    widget is material.InkWell ||
    widget is bundled.InkWell ||
    widget is material.Switch ||
    widget is bundled.Switch ||
    widget is material.Checkbox ||
    widget is bundled.Checkbox;

/// A dialog or a sheet: a screen the app builds and shows over another, unlike
/// the menu that a control brings with it.
bool isDialogOrSheet(Route<dynamic> route) =>
    route is RawDialogRoute ||
    route is material.ModalBottomSheetRoute ||
    route is bundled.ModalBottomSheetRoute ||
    route is cupertino.CupertinoModalPopupRoute ||
    route is bundled_cupertino.CupertinoModalPopupRoute;

/// The message of a Material `Tooltip`, or null for any other widget.
String? tooltipMessage(Widget widget) => switch (widget) {
  material.Tooltip(:final message) => message,
  bundled.Tooltip(:final message) => message,
  _ => null,
};

/// The opaque or translucent color [widget] paints behind its child, or null
/// when it paints none that can be read (gradients, themed defaults).
Color? backgroundOf(Widget widget) => switch (widget) {
  ColoredBox(:final color) => color,
  DecoratedBox(decoration: BoxDecoration(:final color)) => color,
  PhysicalModel(:final color) => color,
  PhysicalShape(:final color) => color,
  material.Material(:final color, :final type)
      when type != material.MaterialType.transparency =>
    color,
  bundled.Material(:final color, :final type)
      when type != bundled.MaterialType.transparency =>
    color,
  _ => null,
};

/// The decoration of a Material `Ink` (it paints on the Material behind, not
/// in its own subtree), or null for any other widget.
Decoration? inkDecoration(Widget widget) => switch (widget) {
  material.Ink(:final decoration) => decoration,
  bundled.Ink(:final decoration) => decoration,
  _ => null,
};
