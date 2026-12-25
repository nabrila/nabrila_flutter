package com.nabrila.core

import android.content.Context
import java.io.File
import java.io.FileOutputStream
import java.io.IOException

/**
 * The folder where sealed reports wait until the server confirms them. Files
 * are written to a temporary name and renamed, so a process killed mid-write
 * never leaves half a report under its real name. Names are plain file names
 * (no folders).
 */
internal class OutboxFiles(val dir: File) {
  /** Writes [bytes] as [name] in one step; replaces what was there. */
  fun write(name: String, bytes: ByteArray) {
    writeAtomically(fileOf(name), name, bytes)
  }

  /** Complete files, oldest name first; temporary files and directories are never listed. */
  fun list(): List<String> =
    dir.listFiles { f -> f.isFile && !f.name.endsWith(TEMP_SUFFIX) }?.map { it.name }?.sorted()
      ?: emptyList()

  /** The bytes of [name], or null when it is not there. */
  fun read(name: String): ByteArray? = fileOf(name).takeIf { it.isFile }?.readBytes()

  /** True when [name] existed as a regular file. */
  fun delete(name: String): Boolean = fileOf(name).takeIf { it.isFile }?.delete() == true

  /** Deletes the temporary files a killed process left behind. */
  fun deleteLeftovers() {
    dir.listFiles { f -> f.name.endsWith(TEMP_SUFFIX) }?.forEach { it.delete() }
  }

  private fun fileOf(name: String): File {
    require(
      name.isNotEmpty() &&
        !name.contains('/') &&
        !name.contains('\\') &&
        !name.contains('\u0000') &&
        name != "." &&
        name != "..",
    ) {
      "not a plain file name: $name"
    }
    require(!name.endsWith(TEMP_SUFFIX)) { "reserved suffix: $name" }
    return File(dir, name)
  }

  companion object {
    private const val TEMP_SUFFIX = ".tmp"
    private const val FOLDER = "nabrila-outbox"

    fun writeAtomically(target: File, name: String, bytes: ByteArray) {
      target.parentFile?.mkdirs()
      val temp = File(target.parentFile, target.name + TEMP_SUFFIX)
      try {
        FileOutputStream(temp).use { out ->
          out.write(bytes)
          out.fd.sync()
        }
        if (!temp.renameTo(target)) throw IOException("could not rename $name")
      } finally {
        temp.delete()
      }
    }

    /** Private to the app and kept out of backups and device transfers. */
    fun inside(context: Context) = OutboxFiles(File(context.noBackupFilesDir, FOLDER))
  }
}
