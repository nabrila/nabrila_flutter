import Darwin
import Foundation

/// What the app has used of the phone since it started. Nil is what the system does not say.
struct Usage: Equatable {
  /// Processor time, all its threads together.
  var cpuMicros: Int64?

  /// Memory the system counts against the app: past its limit, iOS closes it.
  var memoryBytes: Int64?

  /// How long ago the process started. Nil when iOS started it ahead of time, before anybody
  /// opened the app: that wait is nobody's.
  var ageMicros: Int64?
}

/// Reads `Usage` from the system. Every read is best effort.
enum ProcessUsage {
  static func read() -> Usage {
    Usage(cpuMicros: cpuMicros(), memoryBytes: memoryBytes(), ageMicros: ageMicros())
  }

  private static func cpuMicros() -> Int64? {
    var used = rusage()
    guard getrusage(RUSAGE_SELF, &used) == 0 else { return nil }
    return micros(used.ru_utime) + micros(used.ru_stime)
  }

  private static func memoryBytes() -> Int64? {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    return result == KERN_SUCCESS ? Int64(info.phys_footprint) : nil
  }

  private static func ageMicros() -> Int64? {
    if ProcessInfo.processInfo.environment["ActivePrewarm"] == "1" { return nil }
    var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    var process = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    guard sysctl(&name, UInt32(name.count), &process, &size, nil, 0) == 0 else { return nil }
    var now = timeval()
    gettimeofday(&now, nil)
    let age = micros(now) - micros(process.kp_proc.p_starttime)
    return age > 0 ? age : nil
  }

  private static func micros(_ time: timeval) -> Int64 {
    Int64(time.tv_sec) * 1_000_000 + Int64(time.tv_usec)
  }
}
