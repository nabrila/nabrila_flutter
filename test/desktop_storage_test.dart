import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/delivery.dart';

// Desktop has no native side: the outbox goes to the user's application
// support folder, never to the shared temporary folder.

void main() {
  test('macOS: Application Support of the user', () {
    final dir = desktopStorageDir({'HOME': '/Users/ana'}, 'macos');
    expect(dir?.path, '/Users/ana/Library/Application Support/nabrila-outbox');
  });

  test('Linux: XDG_DATA_HOME, then ~/.local/share', () {
    expect(
      desktopStorageDir({
        'HOME': '/home/ana',
        'XDG_DATA_HOME': '/data',
      }, 'linux')?.path,
      '/data/nabrila-outbox',
    );
    expect(
      desktopStorageDir({'HOME': '/home/ana'}, 'linux')?.path,
      '/home/ana/.local/share/nabrila-outbox',
    );
  });

  test('Windows: LOCALAPPDATA, then APPDATA', () {
    expect(
      desktopStorageDir({
        'LOCALAPPDATA': r'C:\L',
        'APPDATA': r'C:\A',
      }, 'windows')?.path,
      r'C:\L/nabrila-outbox',
    );
    expect(
      desktopStorageDir({'APPDATA': r'C:\A'}, 'windows')?.path,
      r'C:\A/nabrila-outbox',
    );
  });

  test('no home: no folder, never a shared one', () {
    expect(desktopStorageDir({}, 'macos'), isNull);
    expect(desktopStorageDir({'HOME': ''}, 'linux'), isNull);
    expect(desktopStorageDir({}, 'windows'), isNull);
  });
}
