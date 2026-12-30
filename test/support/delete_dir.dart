import 'dart:io';

/// Deletes [dir], again if a file was being written in it: the SDK shows the
/// link of a report before it ends its list of the ones sent, and a folder
/// that gets a file while it is deleted is "not empty".
void deleteDir(Directory dir) {
  for (var tries = 1; ; tries++) {
    try {
      return dir.deleteSync(recursive: true);
    } on FileSystemException {
      if (tries == 20) rethrow;
      // What is being written ends on a thread of its own.
      sleep(const Duration(milliseconds: 10));
    }
  }
}
