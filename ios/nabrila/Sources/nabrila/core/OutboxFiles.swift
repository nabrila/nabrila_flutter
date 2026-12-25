import Foundation

/// The folder where sealed reports wait until the server confirms them. Files
/// are written to a temporary name and renamed, so a process killed mid-write
/// never leaves half a report under its real name. Names are plain file names
/// (no folders).
struct OutboxFiles {
  let directory: URL
  private static let tempSuffix = ".tmp"
  private static let folder = "nabrila-outbox"

  init(directory: URL) {
    self.directory = directory
  }

  /// Application Support (never purged by the system, unlike Caches or tmp),
  /// excluded from backups. Nil when the system will not give the folder.
  static func inAppSupport() -> OutboxFiles? {
    appSupportFolder(folder).map { OutboxFiles(directory: $0) }
  }

  static func appSupportFolder(_ folder: String) -> URL? {
    guard
      var url = try? FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    else { return nil }
    url.appendPathComponent(folder, isDirectory: true)
    do {
      #if os(iOS)
        // Readable after the first unlock since boot, so a launch in the
        // background (prewarming, a push) can still send what waits here.
        let attributes: [FileAttributeKey: Any] = [
          .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
        ]
        try FileManager.default.createDirectory(
          at: url, withIntermediateDirectories: true, attributes: attributes)
        try? FileManager.default.setAttributes(attributes, ofItemAtPath: url.path)
      #else
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      #endif
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try url.setResourceValues(values)
    } catch {
      return nil
    }
    return url
  }

  /// Writes `bytes` as `name` in one step; replaces what was there.
  func write(_ name: String, _ bytes: Data) throws {
    try Self.writeAtomically(bytes, to: file(name))
  }

  static func writeAtomically(_ bytes: Data, to target: URL) throws {
    let directory = target.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let temp = directory.appendingPathComponent(target.lastPathComponent + Self.tempSuffix)
    do {
      #if os(iOS)
        try bytes.write(to: temp, options: .completeFileProtectionUntilFirstUserAuthentication)
      #else
        try bytes.write(to: temp)
      #endif
      if FileManager.default.fileExists(atPath: target.path) {
        _ = try FileManager.default.replaceItemAt(target, withItemAt: temp)
      } else {
        try FileManager.default.moveItem(at: temp, to: target)
      }
    } catch {
      try? FileManager.default.removeItem(at: temp)
      throw error
    }
  }

  /// Complete files, by name; temporary files and directories are never listed.
  func list() -> [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return names.filter { name in
      guard !name.hasSuffix(Self.tempSuffix) else { return false }
      var isDir: ObjCBool = false
      let path = directory.appendingPathComponent(name).path
      return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
    }.sorted()
  }

  /// The bytes of `name`, or nil when it is not there.
  func read(_ name: String) throws -> Data? {
    let url = try file(name)
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue
    else { return nil }
    return try Data(contentsOf: url)
  }

  /// True when `name` existed as a regular file.
  @discardableResult
  func delete(_ name: String) throws -> Bool {
    let url = try file(name)
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue
    else { return false }
    try FileManager.default.removeItem(at: url)
    return true
  }

  /// Deletes the temporary files a killed process left behind.
  func deleteLeftovers() {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    for name in names where name.hasSuffix(Self.tempSuffix) {
      try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }
  }

  private func file(_ name: String) throws -> URL {
    if name.isEmpty || name.contains("/") || name.contains("\\") || name.contains("\0")
      || name == "." || name == ".." || name.hasSuffix(Self.tempSuffix)
    {
      throw NativeError(code: "outbox_name", message: name)
    }
    return directory.appendingPathComponent(name)
  }
}
