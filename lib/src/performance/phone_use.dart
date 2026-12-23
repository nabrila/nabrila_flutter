import '../native_channel.dart';

/// What the app has used of the phone since it started. Null is what the
/// system does not say.
class PhoneUse {
  const PhoneUse({this.cpuMicros, this.memoryBytes, this.ageMicros});

  /// Processor time, all its threads together.
  final int? cpuMicros;

  /// Memory the system counts against the app.
  final int? memoryBytes;

  /// How long ago its process started. Null when the system started it ahead
  /// of time, before anybody opened the app.
  final int? ageMicros;

  /// Asks the native side; empty without one (widget tests, desktop).
  static Future<PhoneUse> read() async {
    try {
      final use = await nativeApi.usage();
      return PhoneUse(
        cpuMicros: use.cpuMicros,
        memoryBytes: use.memoryBytes,
        ageMicros: use.ageMicros,
      );
    } on Object {
      return const PhoneUse();
    }
  }
}
