import 'dart:async';
import 'dart:io';

import 'package:http/testing.dart';
import 'package:nabrila/src/runtime.dart';

/// No test reaches a real server: a runtime made without a client gets one
/// that says "no network" (the scope asks for the remote config after the
/// first frame).
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  NabrilaRuntime.debugClientFactory = () =>
      MockClient((_) async => throw const SocketException('no network (test)'));
  await testMain();
}
