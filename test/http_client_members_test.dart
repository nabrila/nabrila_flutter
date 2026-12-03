import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The network hook wraps `HttpClient` and `HttpClientRequest` of `dart:io`
/// member by member. A member a newer Dart adds would not reach the app's
/// client (the wrapper falls back to `noSuchMethod`), so this test reads the
/// Dart SDK the tests run on and fails while a member is missing. The CI of
/// the package runs it on the newest stable Flutter too.
void main() {
  final root = _flutterRoot();

  test('the wrappers hand on every member of HttpClient', () {
    final sdk = _read('$root/bin/cache/dart-sdk/lib/_http/http.dart');
    final members = _members(sdk, 'HttpClient');
    expect(members, contains('openUrl'), reason: 'the parser found nothing');
    final ours = _overrides('lib/src/recording_http_client.dart');
    expect(members.difference(ours), isEmpty);
  });

  test('the wrappers hand on every member of HttpClientRequest', () {
    final sdk = _read('$root/bin/cache/dart-sdk/lib/_http/http.dart');
    final sink = _read('$root/bin/cache/dart-sdk/lib/io/io_sink.dart');
    final members = {
      ..._members(sdk, 'HttpClientRequest'),
      ..._members(sink, 'IOSink'),
    };
    expect(members, contains('close'), reason: 'the parser found nothing');
    final ours = _overrides('lib/src/recording_request.dart');
    expect(members.difference(ours), isEmpty);
  });
}

String _flutterRoot() {
  final fromEnv = Platform.environment['FLUTTER_ROOT'];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
  // `flutter_tester` lives in `<root>/bin/cache/artifacts/engine/<host>/`.
  var dir = File(Platform.resolvedExecutable).parent;
  while (dir.parent.path != dir.path) {
    if (Directory('${dir.path}/bin/cache/dart-sdk').existsSync()) {
      return dir.path;
    }
    dir = dir.parent;
  }
  throw StateError('Flutter SDK not found from ${Platform.resolvedExecutable}');
}

String _read(String path) => File(path).readAsStringSync();

/// The name a declaration declares: the last word before its parameters,
/// its initializer, its arrow or its body. `Duration get idleTimeout =>` and
/// `set idleTimeout(Duration value)` both give `idleTimeout`.
String? _declared(String declaration) {
  final cut = declaration.indexOf(RegExp(r'[(={;]'));
  final head = cut < 0 ? declaration : declaration.substring(0, cut);
  final words = RegExp(r'[a-zA-Z_$][\w$]*').allMatches(head).toList();
  return words.isEmpty ? null : words.last.group(0);
}

/// The public instance members declared in the body of [type]: methods,
/// getters, setters and fields, without statics, factories or constructors.
Set<String> _members(String source, String type) {
  // Whole comment lines go first: their examples have braces of their own.
  final code = source
      .split('\n')
      .where((line) => !line.trimLeft().startsWith('//'))
      .join('\n');
  final start = RegExp(
    r'^abstract interface class ' + type + r'\b[^{]*\{',
    multiLine: true,
  ).firstMatch(code);
  if (start == null) throw StateError('$type not found in the SDK');
  // The class body cut into declarations: each one ends with `;` or with
  // the closing brace of its own body, which is skipped.
  final declarations = <String>[];
  final current = StringBuffer();
  var depth = 1;
  for (var i = start.end; i < code.length && depth > 0; i++) {
    final c = code[i];
    if (c == '{') {
      if (depth == 1) {
        declarations.add(current.toString());
        current.clear();
      }
      depth++;
      continue;
    }
    if (c == '}') {
      depth--;
      continue;
    }
    if (depth > 1) continue;
    if (c == ';') {
      declarations.add(current.toString());
      current.clear();
    } else {
      current.write(c);
    }
  }
  final names = <String>{};
  for (final raw in declarations) {
    final declaration = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (declaration.isEmpty ||
        declaration.startsWith('static ') ||
        declaration.startsWith('factory ') ||
        declaration.startsWith('const ')) {
      continue;
    }
    final name = _declared(declaration);
    if (name == null || name == type || name.startsWith('_')) continue;
    names.add(name);
  }
  return names;
}

/// The names of the members [path] overrides.
Set<String> _overrides(String path) => {
  for (final chunk in _read(path).split('@override').skip(1))
    ?_declared(chunk.trim()),
};
