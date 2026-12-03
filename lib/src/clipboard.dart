import 'package:flutter/services.dart';

import 'native_channel.dart';

/// Copies a link that carries a report key. Android 13 and later mark it
/// as sensitive, so it is hidden from the clipboard preview and keyboard
/// suggestions; iOS keeps it off the person's other devices (no Universal
/// Clipboard). Without the native side it is a plain copy.
Future<void> copySecret(String text) async {
  try {
    if (await nativeApi.copySensitive(text)) return;
  } on Object {
    // Older native side, desktop or tests: a plain copy below.
  }
  await Clipboard.setData(ClipboardData(text: text));
}
