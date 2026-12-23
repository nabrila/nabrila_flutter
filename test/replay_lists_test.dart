// ignore_for_file: implementation_imports
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';

import 'support/replay_rig.dart';

// Lists inside lists: a row of offers that goes by on its own, in a page that
// scrolls. The viewer slides the row, so it has to know what of it was on view
// and which list takes it along. And lists that count from another place.

void main() {
  late ReplayRig rig;
  late PageController offers;
  late ScrollController page;

  setUp(() {
    offers = PageController();
    page = ScrollController();
  });

  tearDown(() {
    Nabrila.debugSetRuntime(null);
    offers.dispose();
    page.dispose();
  });

  /// 600 points high: a bar of 60 and, at the top of the page below it, a row
  /// of offers of 150.
  Future<void> open(WidgetTester tester, {bool pinned = false}) async {
    rig = ReplayRig(tester);
    await rig.open(
      Scaffold(
        body: Column(
          children: [
            if (!pinned) const SizedBox(height: 60, child: Text('Shop')),
            Expanded(
              child: CustomScrollView(
                controller: page,
                slivers: [
                  if (pinned)
                    const SliverPersistentHeader(
                      pinned: true,
                      delegate: _Bar(),
                    ),
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 150,
                      child: PageView(
                        controller: offers,
                        children: [
                          for (var i = 0; i < 4; i++) Text('Offer $i'),
                        ],
                      ),
                    ),
                  ),
                  SliverList.builder(
                    itemCount: 60,
                    itemBuilder: (_, i) =>
                        SizedBox(height: 80, child: Text('Row $i')),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> nextOffer() async {
    offers.nextPage(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
    await rig.play(700);
  }

  testWidgets('a row says which list takes it along, and what of it shows', (
    tester,
  ) async {
    await open(tester);
    await rig.drag(const Offset(400, 500), const Offset(0, -120));
    await rig.play(400);
    final gone = page.offset;
    expect(gone, inExclusiveRange(60, 130));
    await nextOffer();

    final [down, across] = rig.scrolls();
    expect([down['axis'], across['axis']], ['y', 'x']);
    expect(down.containsKey('in'), isFalse);
    expect(across['in'], down['id']);
    final [x, y, width, height] = across['box']! as List<int>;
    expect([x, width], [0, 10000]);
    expect(y, 1000, reason: 'the bar covers the rest');
    expect(height / 10000 * 600, closeTo(150 - gone, 0.2));
  });

  testWidgets('a row that starts while the page flies is where it was then', (
    tester,
  ) async {
    await open(tester);
    final pageAt = <int, double>{};
    page.animateTo(
      600,
      duration: const Duration(milliseconds: 480),
      curve: Curves.linear,
    );
    void look() => pageAt[rig.now] = page.offset;
    await rig.play(64, look);
    // Between two frames, as the timer of a carousel does.
    offers.nextPage(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
    await rig.play(800, look);

    final row = rig.scrolls().singleWhere((list) => list['axis'] == 'x');
    final began = (row['points']! as List<int>).first;
    final gone = pageAt[began];
    expect(gone, inExclusiveRange(10, 126), reason: 'on the way, on a frame');
    final height = (row['box']! as List<int>)[3] / 10000 * 600;
    expect(height, closeTo(150 - gone!, 0.2));
  });

  testWidgets('a row under the bar is not on view: nothing is said of it', (
    tester,
  ) async {
    await open(tester);
    await rig.drag(const Offset(400, 500), const Offset(0, -240));
    await rig.play(400);
    // Still in the tree: the page keeps a little of what went by.
    expect(find.byType(PageView, skipOffstage: false), findsOneWidget);
    expect(page.offset, greaterThan(150));
    await nextOffer();

    expect(rig.scrolls().single['axis'], 'y');
    expect(rig.recorder.motion.scrolling, isFalse);
  });

  testWidgets('a bar the page pins at its top covers the row too', (
    tester,
  ) async {
    await open(tester, pinned: true);
    await rig.drag(const Offset(400, 500), const Offset(0, -90));
    await rig.play(400);
    await nextOffer();

    final [_, y, _, height] = rig.scrolls().last['box']! as List<int>;
    expect(y, 1000);
    expect(height / 10000 * 600, closeTo(150 - page.offset, 0.2));
  });

  testWidgets('a page that never moved takes nothing along', (tester) async {
    await open(tester);
    await nextOffer();

    final row = rig.scrolls().single;
    expect(row.containsKey('in'), isFalse);
    expect(row['box'], [0, 1000, 10000, 2500]);
  });

  group('rows that change', () {
    late ScrollController list;
    late ValueNotifier<(int, double)> rows;
    late Map<String, double> before;
    late double went;
    late Map<int, double> seen;

    setUp(() {
      list = ScrollController();
      rows = ValueNotifier((200, 60));
    });

    tearDown(() => list.dispose());

    /// So many rows of 60 points, but for the first six, on a screen of 600.
    Future<void> openRows(WidgetTester tester) async {
      rig = ReplayRig(tester);
      await rig.open(
        Scaffold(
          body: ValueListenableBuilder(
            valueListenable: rows,
            builder: (_, value, _) => ListView.builder(
              controller: list,
              itemCount: value.$1,
              itemBuilder: (_, i) => SizedBox(
                height: i < 6 ? value.$2 : 60,
                child: Text('Row $i'),
              ),
            ),
          ),
        ),
      );
      before = {};
      went = 0;
      seen = {};
    }

    /// How far the rows went on the screen, by the ones that are still there.
    void look() {
      final now = {
        for (final row in find.byType(Text).evaluate())
          (row.widget as Text).data!: (row.renderObject! as RenderBox)
              .localToGlobal(Offset.zero)
              .dy,
      };
      if (before.isNotEmpty) {
        final row = now.keys.firstWhere(before.containsKey);
        went += before[row]! - now[row]!;
      }
      before = now;
      seen[rig.now] = went;
    }

    void expectTold() {
      final points = rig.scrolls().last['points'];
      final from = pointsOf(points, 1).first[1];
      for (final MapEntry(key: t, value: far) in seen.entries) {
        expect(
          // Told in whole milliseconds, and a list goes far in one.
          [for (var off = -1; off < 2; off++) valueAt(points, 1, 0, t + off)],
          contains(closeTo(from + far / 600 * 10000, 5)),
          reason: 'at $t ms',
        );
      }
    }

    testWidgets('while nobody sees them do not make the list jump', (
      tester,
    ) async {
      await openRows(tester);
      list.jumpTo(1800);
      await rig.play(600);
      rows.value = (200, 130);
      await rig.play(600);
      look();
      list.animateTo(
        0,
        duration: const Duration(milliseconds: 1200),
        curve: Curves.linear,
      );
      await rig.play(1500, look);
      expect(list.offset, 0);
      expect(went, lessThan(-2100), reason: 'the rows are 420 points taller');
      expectTold();

      // The next time it goes on from there.
      final rested = pointsOf(rig.scrolls().last['points'], 1).last[1];
      await rig.drag(const Offset(400, 500), const Offset(0, -120));
      await rig.play(400);
      expect(pointsOf(rig.scrolls().last['points'], 1).first[1], rested);
    });

    testWidgets('under a finger do not either', (tester) async {
      await openRows(tester);
      list.jumpTo(480);
      await rig.play(600);
      rows.value = (200, 20);
      await rig.play(600);
      look();
      final finger = await tester.startGesture(const Offset(400, 100));
      for (var i = 0; i < 24; i++) {
        await finger.moveBy(const Offset(0, 20));
        await rig.play(16, look);
      }
      await rig.play(300, look);
      expectTold();
      await finger.up();
      await rig.play(600);
    });

    testWidgets('and make it shorter do move it', (tester) async {
      await openRows(tester);
      rows.value = (40, 60);
      await rig.play(32);
      list.jumpTo(1500);
      await rig.play(600);
      look();
      final finger = await tester.startGesture(const Offset(400, 300));
      await finger.moveBy(const Offset(0, -30));
      await rig.play(16, look);
      await finger.moveBy(const Offset(0, -10));
      await rig.play(32, look);
      final longer = went;
      rows.value = (32, 60);
      await rig.play(100, look);
      expect(list.offset, 32 * 60 - 600);
      expect(went, lessThan(longer - 100));
      expectTold();
      await finger.up();
      await rig.play(600);
    });
  });
}

class _Bar extends SliverPersistentHeaderDelegate {
  const _Bar();

  @override
  double get maxExtent => 60;

  @override
  double get minExtent => 60;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlaps) =>
      const SizedBox.expand(
        child: ColoredBox(color: Color(0xFFFFFFFF), child: Text('Shop')),
      );

  @override
  bool shouldRebuild(_Bar old) => false;
}
