package com.nabrila.core

import java.io.File
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class OutboxFilesTest {
  @get:Rule val tmp = TemporaryFolder()

  private fun outbox() = OutboxFiles(File(tmp.root, "outbox"))

  @Test
  fun writesReadsListsAndDeletes() {
    val outbox = outbox()
    outbox.write("b.nbr", byteArrayOf(2))
    outbox.write("a.nbr", byteArrayOf(1, 1))
    assertEquals(listOf("a.nbr", "b.nbr"), outbox.list())
    assertArrayEquals(byteArrayOf(1, 1), outbox.read("a.nbr"))
    assertTrue(outbox.delete("a.nbr"))
    assertFalse(outbox.delete("a.nbr"))
    assertNull(outbox.read("a.nbr"))
    assertEquals(listOf("b.nbr"), outbox.list())
  }

  @Test
  fun writingAgainReplacesAndLeavesNoTemporaryFile() {
    val outbox = outbox()
    outbox.write("a.nbr", byteArrayOf(1))
    outbox.write("a.nbr", byteArrayOf(9, 9))
    assertArrayEquals(byteArrayOf(9, 9), outbox.read("a.nbr"))
    assertEquals(listOf("a.nbr"), outbox.dir.list()!!.toList())
  }

  @Test
  fun aLeftoverTemporaryFileIsNeitherListedNorKept() {
    val outbox = outbox()
    outbox.write("a.nbr", byteArrayOf(1))
    File(outbox.dir, "half.nbr.tmp").writeBytes(byteArrayOf(7))
    assertEquals(listOf("a.nbr"), outbox.list())
    outbox.deleteLeftovers()
    assertEquals(listOf("a.nbr"), outbox.dir.list()!!.toList())
  }

  @Test
  fun anEmptyFolderListsNothing() = assertEquals(emptyList<String>(), outbox().list())

  @Test
  fun namesWithPathsAreRejected() {
    for (bad in listOf("../x", "a/b", "", "..", "x.tmp")) {
      try {
        outbox().write(bad, byteArrayOf(1))
        fail("expected IllegalArgumentException for '$bad'")
      } catch (_: IllegalArgumentException) {}
    }
  }
}
