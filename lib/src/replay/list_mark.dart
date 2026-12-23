import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Where a list is, as it was seen. A list may find on the way back that the
/// rows above are not as tall as they were: it then puts all of them somewhere
/// else along its axis and changes its offset by as much, and nothing moves on
/// the screen. It tells nobody of that change, while it does tell whatever
/// scrolls it; and the rows on view go along with it.
class ListMark {
  ListMark(this.id);

  /// The same list keeps its number from one gesture to the next.
  final int id;

  /// A row on view, and where in the list it was when it was last looked at.
  RenderBox? _row;
  double _rowAt = 0;

  /// The offset by then, and how far the list said it went since.
  double _pixels = 0;
  double _told = 0;

  /// All that the offset changed with nothing moving, since the list is known.
  double _unseen = 0;

  /// It starts to move, from [pixels].
  void begin(double pixels) {
    _pixels = pixels;
    _told = 0;
  }

  /// The list says that it went this far.
  void scrolled(double by) => _told += by;

  /// Where [list], the box of a list at [position], is.
  double read(ScrollPosition position, RenderBox list) {
    final untold = position.pixels - _pixels - _told;
    begin(position.pixels);
    final at = _placeOf(_row);
    if (at != null) {
      final went = at - _rowAt;
      _rowAt = at;
      if ((went - untold).abs() < untold.abs() / 2) _unseen += went;
    }
    if (position.hasViewportDimension) {
      // Another one before it is out of view: rows are let go there.
      final half = position.viewportDimension / 2;
      final middle = position.pixels + half;
      if (at == null || (at - middle).abs() > half) _look(list, middle);
    }
    return position.pixels - _unseen;
  }

  /// Lets go of the row: nothing of a page that closed stays in memory.
  void rest() => _row = null;

  /// Along the axis, from where the list starts. Null for a row that is gone.
  static double? _placeOf(RenderBox? row) {
    final rows = row?.parent;
    if (row == null || !row.attached || rows is! RenderSliverMultiBoxAdaptor) {
      return null;
    }
    final data = row.parentData;
    if (data is! SliverMultiBoxAdaptorParentData || data.keptAlive) return null;
    final offset = data.layoutOffset;
    if (offset == null) return null;
    final constraints = rows.constraints;
    final at = constraints.precedingScrollExtent + offset;
    return constraints.growthDirection == GrowthDirection.forward ? at : -at;
  }

  /// Finds the row closest to the [middle] of what shows.
  void _look(RenderBox list, double middle) {
    _row = null;
    void rowsOf(RenderSliverMultiBoxAdaptor rows) {
      for (var row = rows.firstChild; row != null; row = rows.childAfter(row)) {
        final at = _placeOf(row);
        if (at == null) continue;
        if (_row == null || (at - middle).abs() < (_rowAt - middle).abs()) {
          _row = row;
          _rowAt = at;
        }
      }
    }

    // The slivers of the list and no further: a row may hold another list.
    void look(RenderObject child) {
      if (child is RenderSliverMultiBoxAdaptor) return rowsOf(child);
      if (child is RenderSliver) child.visitChildren(look);
    }

    RenderObject? view = list;
    while (view != null && view is! RenderAbstractViewport) {
      RenderObject? next;
      view.visitChildren((child) => next ??= child);
      view = next;
    }
    view?.visitChildren(look);
  }
}
