import 'native_api.g.dart';
import 'native_channel.dart';

/// How strong this phone is, as its system tells it: by its memory, and on
/// Android also by what its maker declares (`PhoneClass` of the shared native
/// core). It says where the replay begins and gives the report some context.
/// What decides how the replay goes on is how long its captures take.
enum PhoneClass {
  low,
  normal,
  high;

  /// Asks the native side; null without one (widget tests, desktop).
  static Future<PhoneClass?> read() async {
    try {
      return switch (await nativeApi.phoneClass()) {
        NativePhoneClass.low => low,
        NativePhoneClass.normal => normal,
        NativePhoneClass.high => high,
      };
    } on Object {
      return null;
    }
  }
}
