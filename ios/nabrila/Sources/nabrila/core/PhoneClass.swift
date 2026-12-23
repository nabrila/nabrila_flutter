import Foundation

/// How strong a phone is. It says where the replay begins and gives a report some context; how
/// long the captures take decides everything after that.
enum PhoneClass: String {
  case low, normal, high

  /// By memory, which tells one iPhone from another without a list of models to keep up: 2 GB up
  /// to the iPhone 8, 3 GB in the X and the XR, and 4 GB or more in the XS and everything since
  /// the 11 but the second SE.
  static func of(memoryBytes: UInt64) -> PhoneClass {
    let gib = Double(memoryBytes) / 1_073_741_824
    if gib < 2.5 { return .low }
    return gib < 3.5 ? .normal : .high
  }

  static func read() -> PhoneClass { of(memoryBytes: ProcessInfo.processInfo.physicalMemory) }
}
