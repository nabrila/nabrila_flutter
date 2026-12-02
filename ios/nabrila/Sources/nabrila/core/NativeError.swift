/// A native step that failed: a short `code` and, when the system gave one, its
/// `message`. Each SDK turns it into its own error type (the report then goes
/// out without the replay).
struct NativeError: Error, Equatable {
  let code: String
  var message: String? = nil
}
