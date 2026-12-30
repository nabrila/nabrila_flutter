import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:http/testing.dart';
import 'package:nabrila/src/delivery.dart';
import 'package:nabrila/src/early_link.dart';
import 'package:nabrila/src/outbox.dart';
import 'package:nabrila/src/remote_config.dart';
import 'package:nabrila/src/report_types.dart';
import 'package:nabrila/src/uploader.dart';

// The link shown while the report is still being sent (D57).

const _pieces = 5;

/// Several pieces of 16 KB, so an upload can stop in the middle.
final _sealed = SealedReport(
  envelope: Uint8List.fromList(
    List<int>.generate(_pieces * 16 * 1024, (i) => (i * 31) % 251),
  ),
  key: Uint8List.fromList(List<int>.generate(32, (i) => i + 200)),
);
final _id = reportIdOf(_sealed.envelope);
final _key = base64Url.encode(_sealed.key).replaceAll('=', '');

/// A server that takes a report piece by piece, as the test lets it.
class _Slow {
  /// Pieces the server may take; more are let in with [let].
  int _room = 0;
  Completer<void> _more = Completer<void>();
  bool cut = false;

  /// What it answers once it has the whole report.
  int status = 201;
  Map<String, Object?>? body;
  final answer = Completer<void>();
  int bytes = 0;
  int posts = 0;
  final List<http.BaseRequest> requests = [];

  void let(int pieces) {
    _room += pieces;
    _more.complete();
    _more = Completer<void>();
  }

  void cutNow() {
    cut = true;
    let(0);
  }

  late final http.Client client = MockClient.streaming((request, sent) async {
    requests.add(request);
    posts++;
    final body = StreamIterator(sent);
    var own = 0;
    while (true) {
      while (_room == 0 && !cut) {
        await _more.future;
      }
      if (cut) throw const SocketException('cut');
      if (!await body.moveNext()) break;
      _room--;
      bytes += body.current.length;
      own += body.current.length;
      if (own == _sealed.envelope.length) break;
    }
    // Asks once more, as a connection does to know the body ended.
    unawaited(body.moveNext());
    if (!answer.isCompleted) await answer.future;
    return http.StreamedResponse(
      Stream.value(
        utf8.encode(jsonEncode(this.body ?? {'id': _id, 'keyCustody': 'none'})),
      ),
      status,
    );
  });
}

/// Lets what is running go on for a moment. With [until], as long as that takes:
/// the hash of a report runs in another isolate, slow to start on a busy machine.
Future<void> _settle({bool Function()? until}) async {
  final waited = Stopwatch()..start();
  for (var i = 0; i < 40 || !(until?.call() ?? true); i++) {
    if (waited.elapsed > const Duration(seconds: 20)) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

void main() {
  late Directory dir;
  late DateTime now;
  late List<void Function()> timers;
  late List<String> logs;
  final printer = debugPrint;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('nabrila-early-test');
    now = DateTime.utc(2026, 12, 30, 12);
    timers = [];
    logs = [];
    debugPrint = (message, {wrapWidth}) => logs.add('$message');
  });
  tearDown(() {
    debugPrint = printer;
    dir.deleteSync(recursive: true);
  });

  /// The second passes for every upload that waits for it.
  void second() {
    final due = [...timers];
    timers.clear();
    for (final then in due) {
      then();
    }
  }

  ReportDelivery delivery(
    _Slow server, {
    Future<bool> Function()? linkAtSend,
    Future<Directory?> Function()? storageDir,
  }) => ReportDelivery(
    client: server.client,
    endpoint: 'https://nabrila.com',
    appKey: 'nbr_test',
    storageDir: storageDir ?? () async => dir,
    clock: () => now,
    sleep: (_) async {},
    linkAtSend: linkAtSend ?? () async => true,
    startTimer: (_, then) {
      timers.add(then);
      return Timer(Duration.zero, () {});
    },
  );

  Future<List<PendingReport>> saved() =>
      ReportOutbox(dir, clock: () => now).pending();

  test('the id is the one the server works out from the same bytes', () {
    // The same vector as the server, the TypeScript core and the native side.
    final bytes = Uint8List.fromList(List<int>.generate(256, (i) => i));
    expect(reportIdOf(bytes), 'QK_y6dLYki5Hr9RkjmlnSQ');
  });

  group('the config allows it', () {
    RemoteConfig config() => RemoteConfig(
      client: MockClient((_) async => http.Response('', 500)),
      endpoint: 'https://nabrila.com',
      appKey: 'nbr_test',
      storageDir: () async => dir,
      deviceModel: () async => '',
      clock: () => now,
    );
    void keep(Map<String, Object?> change) {
      final file = File('${dir.path}/loop/config.json')
        ..parent.createSync(recursive: true);
      file.writeAsStringSync(
        jsonEncode({
          'appKey': 'nbr_test',
          'linkAtSend': true,
          'refreshAfterSeconds': 86400,
          'fetchedAt': now
              .subtract(const Duration(hours: 23, minutes: 59))
              .toIso8601String(),
          ...change,
        }),
      );
    }

    test('only with an explicit yes, less than a day old', () async {
      expect(await config().linkAtSend(), isFalse);
      keep({});
      expect(await config().linkAtSend(), isTrue);
      for (final change in <Map<String, Object?>>[
        {'linkAtSend': false},
        {'linkAtSend': null},
        {'linkAtSend': 'true'},
        {'appKey': 'nbr_other'},
        {'fetchedAt': null},
        {'refreshAfterSeconds': 3600},
        for (final far in const [Duration(days: 1), Duration(days: -1)])
          {
            'fetchedAt': now.subtract(far).toIso8601String(),
            'refreshAfterSeconds': 7 * 86400,
          },
      ]) {
        keep(change);
        expect(await config().linkAtSend(), isFalse, reason: '$change');
      }
      File('${dir.path}/loop/config.json').writeAsStringSync('{broken');
      expect(await config().linkAtSend(), isFalse);
    });

    test('what the server says is kept', () async {
      for (final (said, kept) in [
        (true, true),
        (false, false),
        (null, false),
      ]) {
        await RemoteConfig(
          client: MockClient(
            (_) async => http.Response(jsonEncode({'linkAtSend': said}), 200),
          ),
          endpoint: 'https://nabrila.com',
          appKey: 'nbr_test',
          storageDir: () async => dir,
          deviceModel: () async => '',
          clock: () => now,
        ).apply(() {});
        expect(await config().linkAtSend(), kept, reason: '$said');
        now = now.add(const Duration(days: 2));
      }
    });
  });

  group('the upload is on its way', () {
    late int told;
    late UploadGoing going;
    setUp(() {
      told = 0;
      going = UploadGoing(
        () => told++,
        startTimer: (_, then) {
          timers.add(then);
          return Timer(Duration.zero, () {});
        },
      );
    });

    test('still moving after a second', () {
      going.took(last: false);
      going.took(last: false);
      second();
      expect(told, 0, reason: 'nothing moved since the second passed');
      going.took(last: false);
      going.took(last: true);
      expect(told, 1);
    });

    test('the connection holds all of it when the second passes', () {
      going.took(last: true);
      expect(told, 0);
      second();
      expect(told, 1);
    });

    test('a failed attempt starts over and an answer ends it', () {
      going.took(last: false);
      going.restart();
      expect(told, 0);
      going.took(last: false);
      expect(timers, hasLength(2));
      going.stop();
      going.took(last: true);
      expect(told, 0);
    });

    test('a server that never finishes the handshake takes nothing', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((socket) => socket.listen((_) {}, onError: (_) {}));
      final client = IOClient(HttpClient());
      var took = 0;
      await expectLater(
        uploadReport(
          client: client,
          endpoint: 'https://127.0.0.1:${server.port}',
          appKey: 'nbr_test',
          sealed: _sealed,
          idle: const Duration(milliseconds: 300),
          onTook: ({required last}) => took++,
        ),
        throwsA(isA<UploadException>()),
      );
      expect(took, 0);
      client.close();
      await server.close();
    });

    test('an open connection takes the report to its last piece', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        await request.drain<void>();
        request.response.statusCode = 201;
        request.response.write(jsonEncode({'id': _id, 'keyCustody': 'none'}));
        await request.response.close();
      });
      final client = IOClient(HttpClient());
      final took = <bool>[];
      await uploadReport(
        client: client,
        endpoint: 'http://127.0.0.1:${server.port}',
        appKey: 'nbr_test',
        sealed: _sealed,
        onTook: ({required last}) => took.add(last),
      );
      expect(took, [for (var i = 1; i <= _pieces; i++) i == _pieces]);
      client.close();
      await server.close(force: true);
    });
  });

  test('the link comes before the answer, and the report goes once', () async {
    final server = _Slow();
    final shipment = ReportShipment();
    final links = <EarlyLink>[];
    final sending = delivery(server)
        .send(shipment, () async => _sealed, onEarlyLink: links.add);
    await _settle();
    expect(links, isEmpty);
    server.let(2);
    await _settle(until: () => timers.isNotEmpty);
    second();
    server.let(1);
    await _settle(until: () => links.isNotEmpty);

    final at = now.millisecondsSinceEpoch ~/ 1000;
    expect(links.single.link, 'https://nabrila.com/r/$_id#k=$_key&at=$at');
    // It was on disk before anybody saw it.
    expect((await saved()).single.earlyId, _id);

    server.let(9);
    server.answer.complete();
    final outcome = await sending;
    expect(outcome.result!.id, _id);
    expect(server.posts, 1);
    expect(server.bytes, _sealed.envelope.length);
    expect(await saved(), isEmpty);

    // The key, the link and its time go nowhere.
    final request = server.requests.single;
    final told = '${request.url} ${request.headers} ${logs.join(' ')}';
    for (final secret in [_key, '$at', _id, base64Encode(_sealed.key)]) {
      expect(told, isNot(contains(secret)));
    }
  });

  group('today\'s flow, with no early link', () {
    Future<void> expectNone(
      ReportDelivery d,
      _Slow server, {
      bool saved = false,
    }) async {
      final links = <EarlyLink>[];
      final sending = d.send(
        ReportShipment(),
        () async => _sealed,
        onEarlyLink: links.add,
      );
      await _settle();
      server.let(1);
      await _settle();
      second();
      server.let(99);
      await _settle();
      second();
      await _settle();
      server.answer.complete();
      await sending;
      expect(links, isEmpty);
      expect(server.posts, 1);
    }

    test('the config says no', () async {
      final server = _Slow();
      await expectNone(delivery(server, linkAtSend: () async => false), server);
    });

    test('the disk refuses the report', () async {
      final server = _Slow();
      await expectNone(delivery(server, storageDir: () async => null), server);
    });

    test('the plan holds another report of this phone', () async {
      final server = _Slow();
      final d = delivery(server);
      final other = (await ReportOutbox(dir, clock: () => now).add(
        SealedReport(envelope: Uint8List(64), key: _sealed.key),
        appKey: 'nbr_test',
        endpoint: 'https://nabrila.com',
      ));
      await other.failed(
        waitsForPlan: true,
        retryAfter: const Duration(days: 1),
      );
      await d.drain();
      await expectNone(d, server);
      d.dispose();
    });

    test('no network: three tries, saved, never a link', () async {
      final server = _Slow()..cut = true;
      final links = <EarlyLink>[];
      final outcome = await delivery(server)
          .send(ReportShipment(), () async => _sealed, onEarlyLink: links.add);
      second();
      await _settle();
      expect((outcome.failure, outcome.saved), (UploadFailure.network, true));
      expect(links, isEmpty);
      expect((await saved()).single.earlyId, isNull);
    });

    test('it stops in its first second', () async {
      final server = _Slow();
      final links = <EarlyLink>[];
      final sending = delivery(server)
          .send(ReportShipment(), () async => _sealed, onEarlyLink: links.add);
      server.let(2);
      await _settle();
      second();
      await _settle();
      expect(links, isEmpty);
      server.cutNow();
      expect((await sending).saved, isTrue);
      expect(links, isEmpty);
    });
  });

  group('closed in the middle', () {
    /// Sends until the link is there and closes the flow.
    Future<(ReportDelivery, Future<DeliveryOutcome>)> closed(
      _Slow server, {
      bool linkTaken = true,
    }) async {
      final d = delivery(server);
      final shipment = ReportShipment();
      final links = <EarlyLink>[];
      final sending = d.send(
        shipment,
        () async => _sealed,
        onEarlyLink: links.add,
      );
      await _settle();
      server.let(2);
      await _settle(until: () => timers.isNotEmpty);
      second();
      server.let(1);
      await _settle(until: () => links.isNotEmpty);
      expect(links, hasLength(1));
      d.close(shipment, linkTaken: linkTaken);
      // The app goes to the background and comes back, and a round runs.
      await d.wake();
      await d.drain();
      await _settle();
      return (d, sending);
    }

    /// The report gets there; with [told], until the app hears of it.
    Future<void> arrives(
      _Slow server,
      Future<DeliveryOutcome> sending, {
      ReportDelivery? told,
    }) async {
      server.let(99);
      server.answer.complete();
      await sending;
      await _settle(until: () => told?.delivered.value.isNotEmpty ?? true);
    }

    test('it is sent once, and nobody is told of a link they have', () async {
      final server = _Slow();
      final (d, sending) = await closed(server);
      expect(server.posts, 1);
      await arrives(server, sending);
      expect(server.posts, 1);
      expect(server.bytes, _sealed.envelope.length);
      expect(d.delivered.value, isEmpty);
      expect(await saved(), isEmpty);
      d.dispose();
    });

    test('without the early link too it is sent once', () async {
      final server = _Slow();
      final d = delivery(server, linkAtSend: () async => false);
      final shipment = ReportShipment();
      final sending = d.send(shipment, () async => _sealed);
      server.let(2);
      await _settle(until: () => server.posts == 1);
      d.close(shipment, linkTaken: false);
      await _settle();
      await arrives(server, sending, told: d);
      expect(server.posts, 1);
      expect(d.delivered.value.single.id, _id);
      d.dispose();
    });

    test('before it was saved: they are told, and it is sent once', () async {
      final server = _Slow();
      final d = delivery(server);
      final shipment = ReportShipment();
      final making = Completer<SealedReport>();
      final links = <EarlyLink>[];
      final sending = d.send(
        shipment,
        () => making.future,
        onEarlyLink: links.add,
      );
      d.close(shipment, linkTaken: false);
      making.complete(_sealed);
      await _settle(until: () => server.posts == 1);
      await d.wake();
      await arrives(server, sending, told: d);
      expect(links, isEmpty);
      expect(server.posts, 1);
      expect(d.delivered.value.single.id, _id);
      d.dispose();
    });

    test('whoever left without the link is told', () async {
      final server = _Slow();
      final (d, sending) = await closed(server, linkTaken: false);
      await arrives(server, sending, told: d);
      expect(d.delivered.value.single.linkChanged, isFalse);
      d.dispose();
    });

    test('another id: they are told the link changed', () async {
      final server = _Slow()..body = {'id': 'other', 'keyCustody': 'none'};
      final (d, sending) = await closed(server);
      await arrives(server, sending, told: d);
      final told = d.delivered.value.single;
      expect((told.id, told.linkChanged), ('other', true));
      d.dispose();
      // And after a restart.
      final next = delivery(_Slow());
      await next.drain();
      expect(next.delivered.value.single.linkChanged, isTrue);
      next.dispose();
    });

    test('held by the team: they are told', () async {
      final server = _Slow()
        ..body = {'id': _id, 'keyCustody': 'none', 'held': true};
      final (d, sending) = await closed(server);
      await arrives(server, sending, told: d);
      expect(d.delivered.value.single.held, isTrue);
      d.dispose();
    });

    test('a discard wins', () async {
      final server = _Slow();
      final (d, sending) = await closed(server);
      await d.discardAll();
      await arrives(server, sending);
      expect(await saved(), isEmpty);
      expect(d.delivered.value, isEmpty);
      d.dispose();
    });
  });

  test('cut after the link: the same link on a retry and a restart', () async {
    final server = _Slow();
    final d = delivery(server);
    final shipment = ReportShipment();
    final links = <String>[];
    Future<DeliveryOutcome> send() => d.send(
      shipment,
      () async => _sealed,
      onEarlyLink: (early) => links.add(early.link),
    );
    Future<DeliveryOutcome> untilCut() async {
      server.cut = false;
      server._room = 0;
      final before = links.length;
      final sending = send();
      await _settle();
      server.let(2);
      await _settle(until: () => timers.isNotEmpty);
      second();
      server.let(1);
      await _settle(until: () => links.length > before);
      server.cutNow();
      return sending;
    }

    expect((await untilCut()).saved, isTrue);
    now = now.add(const Duration(minutes: 5));
    expect((await untilCut()).saved, isTrue);
    expect(links, hasLength(2));
    expect(links.toSet(), hasLength(1));
    d.dispose();

    // The app was closed: the next start sends it, and says nothing new.
    now = now.add(const Duration(hours: 1));
    final up = _Slow()
      ..let(99)
      ..answer.complete();
    final next = delivery(up);
    await next.drain();
    expect(up.bytes, _sealed.envelope.length);
    expect(next.delivered.value, isEmpty);
    expect(await saved(), isEmpty);
    next.dispose();
  });

  test('the month is used up after the link: it waits with its link', () async {
    final server = _Slow()
      ..status = 429
      ..body = {'error': 'quota'};
    final links = <EarlyLink>[];
    final sending = delivery(server)
        .send(ReportShipment(), () async => _sealed, onEarlyLink: links.add);
    await _settle();
    server.let(2);
    await _settle(until: () => timers.isNotEmpty);
    second();
    server.let(99);
    await _settle(until: () => links.isNotEmpty);
    server.answer.complete();
    final outcome = await sending;
    expect(links, hasLength(1));
    expect((outcome.failure, outcome.saved), (UploadFailure.quota, true));
    final waiting = (await saved()).single;
    expect((waiting.waitsForPlan, waiting.earlyId), (true, _id));
  });

  test('a report saved by an older SDK still loads', () async {
    final outbox = ReportOutbox(dir, clock: () => now);
    final report = await outbox.add(
      _sealed,
      appKey: 'nbr_test',
      endpoint: 'https://nabrila.com',
    );
    final file = File('${dir.path}/${report.name}.json');
    expect(jsonDecode(file.readAsStringSync()), isNot(contains('earlyId')));
    final loaded = (await outbox.pending()).single;
    expect(loaded.earlyId, isNull);
    await loaded.keepEarlyId(_id);
    expect((await outbox.pending()).single.earlyId, _id);
  });
}
