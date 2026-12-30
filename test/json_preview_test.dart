import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/dio.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/events.dart' show clip;
import 'package:nabrila/src/redaction.dart';
import 'package:nabrila/src/runtime.dart';

/// The JSON of [data], stopping past 200,000 characters: what the preview of a
/// decoded body has to match, once [sanitizeBody] has read it.
String encodeHead(Object? data) {
  final out = StringBuffer();
  final parents = Set<Object>.identity();
  void write(Object? value) {
    if (value is String) {
      out.write(jsonEncode(clip(value, maxParsedBody)));
    } else if (value == null || value is num || value is bool) {
      out.write(jsonEncode(value));
    } else if (value is! List && value is! Map) {
      write((value as dynamic).toJson());
    } else {
      if (!parents.add(value)) throw JsonCyclicError(value);
      if (value is List) {
        out.write('[');
        for (var i = 0; i < value.length && out.length <= maxParsedBody; i++) {
          if (i > 0) out.write(',');
          write(value[i]);
        }
        out.write(']');
      } else {
        out.write('{');
        var comma = '';
        for (final entry in (value as Map).entries) {
          if (out.length > maxParsedBody) break;
          out.write('$comma${jsonEncode(entry.key as String)}:');
          comma = ',';
          write(entry.value);
        }
        out.write('}');
      }
      parents.remove(value);
    }
  }

  write(data);
  return out.toString();
}

String? reference(Object? data) {
  try {
    return sanitizeBody(encodeHead(data));
  } on Object {
    return null;
  }
}

class Row {
  Row(this.value);
  final Object? value;
  static int written = 0;
  Object? toJson() {
    written++;
    return value;
  }
}

void main() {
  late NabrilaRuntime runtime;
  final interceptor = NabrilaDioInterceptor(captureBodies: true);

  setUp(
    () => Nabrila.debugSetRuntime(runtime = NabrilaRuntime(appKey: 'nbr_test')),
  );
  tearDown(() => Nabrila.debugSetRuntime(null));

  /// What a report keeps of [data], as the answer or as what was sent.
  String? preview(Object? data, {bool sent = false}) {
    final options = RequestOptions(
      path: 'https://api.example.com/x',
      contentType: 'application/json',
      data: sent ? data : null,
    );
    interceptor
      ..onRequest(options, RequestInterceptorHandler())
      ..onResponse(
        Response<Object?>(
          requestOptions: options,
          statusCode: 200,
          data: sent ? null : data,
        ),
        ResponseInterceptorHandler(),
      );
    return runtime.buffer.toJson().last['${sent ? 'req' : 'res'}BodyPreview']
        as String?;
  }

  void same(Object? data) {
    final expected = reference(data);
    expect(preview(data), expected);
    expect(preview(data, sent: true), expected);
  }

  List<Object?> rows(int count) => [
    for (var i = 0; i < count; i++) {'id': i, 'name': 'Product $i'},
  ];

  test('a huge body is read only as far as its preview needs', () {
    final body = {
      'items': [for (final row in rows(50000)) Row(row)],
    };
    for (final sent in [false, true]) {
      Row.written = 0;
      expect(preview(body, sent: sent), hasLength(8000));
      // 12,096 characters, at 28 or more for each row.
      expect(Row.written, inInclusiveRange(1, 450));
    }
    expect(preview(body), reference(body));
  });

  test('a huge value hidden by its name keeps what comes after it', () {
    final body = {'session': rows(50000), 'items': rows(400)};
    expect(preview({...body, 'session': rows(1000)}), contains('Product 1'));
    same({...body, 'session': rows(1000)});
    same(body);
  });

  test('an email or a token used as a key stays hidden in a huge body', () {
    final body = {
      'ana@example.com': 1,
      'eyJhbGciOi.eyJzdWIi.abc': 2,
      'items': rows(20000),
    };
    final shown = preview(body)!;
    expect(shown, startsWith('{"[REDACTED]":1,"[REDACTED]":2,"items":['));
    same(body);
    same({...body, 'items': rows(1000)});
  });

  test('values are written as jsonEncode writes them', () {
    same({
      'numbers': [0, -0.0, 1.0, 1e21, 1e-7, 5e-324, 0.1, 1 << 62, -5, null],
      'text': ['\u0000\u001f\u007f\u2028"\\/', '\uD83D', '\uDE00x', 'ñ 🎉'],
      'secrets': ['Bearer abcdefgh12345', '\nana@example.com', 'token=abc'],
      'nested': '{"password":"a b","n":1}',
      'user': {
        'access_token': {'deep': Row(rows(3))},
        'pin': 1234,
        'shipping': true,
      },
      'object': Row(Row({'cvv': '123', 'at': 'x'})),
      'bytes': Uint8List(20),
      'empty': [<Object?>[], <String, Object?>{}, ''],
      'na"me\n\uD83D': 1,
    });
    same(<Object?>[]);
    same(<String, Object?>{});
    expect(preview(Uint8List(20)), isNull);
  });

  test('a body that is not JSON has no preview', () {
    final loop = <Object?>[];
    loop.add({'again': loop});
    for (final bad in [
      loop,
      {1: 'a'},
      {null: 'a'},
      [double.nan],
      [double.infinity],
      [DateTime(2026)],
      {
        'password': [double.nan],
      },
    ]) {
      expect(preview(bad), isNull);
      same(bad);
    }
    final shared = {'a': 1};
    same([shared, shared]);
  });

  test('past the preview, what is not JSON no longer hides the rest', () {
    final body = [
      ...rows(1000),
      {'price': double.infinity},
    ];
    expect(reference(body), isNull);
    expect(preview(body), reference(rows(1000)));
  });

  test('a name that is there twice keeps its last value', () {
    final body = LinkedHashMap<String, Object?>.identity()
      ..[String.fromCharCodes('ab'.codeUnits)] = 'first'
      ..[String.fromCharCodes('ab'.codeUnits)] = 'last';
    expect(preview(body), '{"ab":"last"}');
    same(body);
    same({'twice': body, 'items': rows(1000)});
  });

  test('a secret on the edge of the preview is not shown in part', () {
    for (var pad = 7900; pad < 8010; pad += 3) {
      for (final secret in [
        {'password': 'hunter2-hunter2'},
        {'note': 'mail ana@example.com or Bearer abcdefgh12345'},
        {'note': '🎉🎉🎉🎉 eyJhbGciOi.eyJzdWIi.sig'},
      ]) {
        same(['p' * pad, secret]);
        same(['p' * pad, secret, rows(500)]);
        same(['p' * pad, secret, rows(9000)]);
      }
    }
  });

  test('bodies around the 200,000 limit, and long texts', () {
    for (var size = maxParsedBody - 3; size <= maxParsedBody + 3; size++) {
      final fill = 'word ' * 40000;
      final head = {'ana@example.com': 1, 'pin': 2, 'rows': rows(20)};
      final used = jsonEncode({...head, 'z': ''}).length;
      same({...head, 'z': fill.substring(0, size - used)});
    }
    for (final length in [7995, 8000, 12096, 199995, 200000, 300000]) {
      same(['a' * length, 'b']);
      same({'token': 'a' * length, 'b': 1});
      same(['token=${'a' * length}', rows(300)]);
    }
  });

  group('the shared redaction cases, through Dio', () {
    dynamic fixture(String name) =>
        jsonDecode(File('test/fixtures/$name.json').readAsStringSync());
    final cases = fixture('redaction') as Map<String, dynamic>;
    final fuzz = (fixture('redaction-fuzz') as List)
        .cast<Map<String, dynamic>>();
    Iterable<String> inputs(String group) =>
        (cases[group] as List).map((c) => (c as Map)['in']).whereType<String>();

    // Read one way by its own and another inside a longer text, once.
    const odd = [
      'Bearer\u00a0abcdefgh12345', 'basic\u2028abcdefgh12345', //
      'data%3aimage/svg%2c<svg a>', 'dAta:image/png;base64,AAAABBBB',
      "token: '",
      'token: "',
      "token: ' ]",
      'token: " ]',
      'token:',
      'token= ',
      'token=[',
      'token={',
      'authorization:', 'cookie=a;', r'token: \', ':x', '= x', "'",
      '{"password":"a b","n":[1', r'{\"token\":\"abc\"}', '\uD83D', '',
    ];

    /// Every place a text can have in a body.
    List<Object> bodiesOf(String text) => [
      // Next to nothing else that makes the walk read on.
      {'a': text, 'b': "it's"},
      {'a': text, "it's": "'", 'data': 'Bearer data: ata%3 eyJ @ = :'},
      {text: 1, 'b': '"', 'c': "']}"},
      [
        {
          'deep': [text, 'next'],
        },
        jsonEncode({'text': text}),
        '$text$text',
        "it's",
      ],
    ];

    /// The same body on each side of every limit: whole, stopped early under
    /// 200,000 characters, and over it.
    Iterable<Object> sizesOf(Object body) sync* {
      final fill = rows(320);
      yield body;
      yield {'body': body, 'rows': fill};
      yield {'body': body, 'rows': fill, 'z': 'z' * maxParsedBody};
      // The first cut goes through it.
      yield {'z': 'z' * 7960, 'body': body, 'rows': fill};
      yield {'z': 'z' * 7960, 'body': body, 'rows': fill, 'y': 'y' * 200000};
    }

    test('read the same as an object and as text', () {
      final texts = {
        ...odd,
        for (final group in ['text', 'body', 'url', 'name']) ...inputs(group),
        for (final name in inputs('name')) '$name: x, y',
        for (final c in fuzz) c['in'] as String,
      };
      expect(texts.length, greaterThan(300));
      for (final text in texts) {
        for (final body in bodiesOf(text).expand(sizesOf)) {
          expect(preview(body), reference(body), reason: jsonEncode(text));
        }
      }
    });

    test('bodies already decoded give the answer both SDKs share', () {
      var seen = 0;
      for (final c in cases['body'] as List) {
        final Object? body;
        try {
          body = jsonDecode((c as Map)['in'] as String);
        } on Object {
          continue;
        }
        if (body is! Map && body is! List) continue;
        seen++;
        expect(preview(body), c['out'], reason: '${c['in']}');
      }
      expect(seen, greaterThan(5));
    });

    test('nothing an earlier version hid is shown', () {
      for (final c in fuzz) {
        for (final size in [0, maxParsedBody]) {
          final shown = preview({
            'text': c['in'],
            'rows': rows(320),
            'z': 'z' * size,
          });
          for (final mark in (c['hidden'] as List).cast<String>()) {
            expect(shown, isNot(contains(mark)), reason: '${c['in']}');
          }
        }
      }
    });
  });

  test('a token after a no-break space is hidden in a huge body', () {
    const text = 'Bearer\u00a0abcdefgh12345';
    final body = {'a': text, text: 1, 'rows': rows(20000)};
    expect(preview(body), startsWith('{"a":"Bearer [REDACTED]","Bearer [RED'));
    expect(preview(body), isNot(contains('abcdefgh')));
    same(body);
  });

  test('random bodies give the same preview', () {
    final random = Random(7);
    const texts = [
      'word word word ', 'ana@example.com', '\nana@example.com', //
      'Bearer abcdefgh12345', 'bearer\nabcdefgh1234', 'token=abc; x',
      'Authorization: Token abc', 'eyJhbGciOi.eyJzdWIi.sig', '\uD83D', '"',
      r'\', '\u0001', '{"token":"a', 'Cookie: a=b; sid=z', 'ñ🎉', '',
    ];
    const names = [
      'id', 'name', 'items', 'note', 'price', 'password', 'pin', //
      'access_token', 'ana@example.com', 'a"b', '\npin', 'token=abc',
    ];
    Object? any(int depth) => switch (random.nextInt(depth > 4 ? 5 : 9)) {
      0 => random.nextInt(100000),
      1 => random.nextDouble() * 1000,
      2 => random.nextBool(),
      3 || 4 => [
        for (var i = random.nextInt(4); i > 0; i--)
          texts[random.nextInt(texts.length)],
      ].join(),
      5 => Row(any(depth + 1)),
      6 => [for (var i = random.nextInt(8); i > 0; i--) any(depth + 1)],
      _ => {
        for (var i = random.nextInt(8); i > 0; i--)
          names[random.nextInt(names.length)]: any(depth + 1),
      },
    };
    for (var i = 0; i < 1500; i++) {
      final count = switch (i % 50) {
        0 => 6000,
        < 20 => 200,
        _ => 12,
      };
      final body = [for (var j = random.nextInt(count); j > 0; j--) any(0)];
      expect(preview(body), reference(body), reason: 'body $i');
    }
  });
}
