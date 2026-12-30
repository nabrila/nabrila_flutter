package com.nabrila.core

import java.nio.ByteBuffer
import kotlin.random.Random
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class YuvWriterTest {
  /** A plane that counts how many times the encoder's memory is written. */
  private class Counted(bytes: ByteBuffer, rowStride: Int, pixelStride: Int) : YuvPlane(bytes, rowStride, pixelStride) {
    var writes = 0

    override fun put(at: Int, sample: Byte) {
      writes++
      super.put(at, sample)
    }

    override fun put(at: Int, from: ByteArray, start: Int, count: Int) {
      writes++
      super.put(at, from, start, count)
    }
  }

  private class View(val at: Int, val size: Int, val rowStride: Int, val pixelStride: Int)

  /** Where an encoder keeps the three planes, all in one memory of [size] bytes. */
  private class Layout(val name: String, val byRows: Boolean, val size: Int, val y: View, val u: View, val v: View)

  /**
   * One sample at a time into the encoder's buffers: what the SDK did up to
   * 0.8.0, kept as it was to say what every byte has to be.
   */
  private fun oneByOne(argb: IntArray, width: Int, height: Int, planes: List<Pair<ByteBuffer, View>>) {
    val (yBuf, y) = planes[0]
    for (row in 0 until height) {
      val base = row * y.rowStride
      for (col in 0 until width) {
        val p = argb[row * width + col]
        yBuf.put(base + col * y.pixelStride, Bt709.y((p shr 16) and 0xff, (p shr 8) and 0xff, p and 0xff).toByte())
      }
    }
    val (uBuf, u) = planes[1]
    val (vBuf, v) = planes[2]
    for (row in 0 until height / 2) {
      for (col in 0 until width / 2) {
        var r = 0
        var g = 0
        var b = 0
        for (dy in 0..1) for (dx in 0..1) {
          val p = argb[(row * 2 + dy) * width + col * 2 + dx]
          r += (p shr 16) and 0xff
          g += (p shr 8) and 0xff
          b += p and 0xff
        }
        r = r shr 2
        g = g shr 2
        b = b shr 2
        uBuf.put(row * u.rowStride + col * u.pixelStride, Bt709.u(r, g, b).toByte())
        vBuf.put(row * v.rowStride + col * v.pixelStride, Bt709.v(r, g, b).toByte())
      }
    }
  }

  /** How long an encoder makes a row of so many bytes. */
  private class Stride(val name: String, val of: (Int) -> Int)

  private fun aligned(to: Int) = Stride("aligned to $to") { (it + to - 1) / to * to }

  private val strides = listOf(Stride("exact") { it }, Stride("7 more") { it + 7 }, Stride("odd") { it + 10 or 1 }) +
    listOf(16, 32, 64, 128).map(::aligned)

  /** [short]: every buffer ends at its last sample. */
  private fun layouts(width: Int, height: Int, stride: Stride, short: Boolean): List<Layout> {
    val half = width / 2
    val rows = height / 2
    fun view(at: Int, stride: Int, step: Int, columns: Int, lines: Int): View {
      val end = if (columns < 1 || lines < 1) 0 else (lines - 1) * stride + (columns - 1) * step + 1
      return View(at, if (short) end else maxOf(end, lines * stride), stride, step)
    }
    fun layout(name: String, byRows: Boolean, y: View, u: View, v: View) =
      Layout(name, byRows, listOf(y, u, v).maxOf { it.at + it.size } + 5, y, u, v)
    val y = view(3, stride.of(width), 1, width, height)
    val after = y.at + height * y.rowStride + 11
    val small = stride.of(half)
    val pair = stride.of(half * 2)
    val triple = stride.of(half * 3)
    val gap = rows * maxOf(small, pair, triple) * 2 + 9 * rows + 16
    val first = view(after, pair, 2, half, rows)
    // Two views of one memory: the second ends where the memory of both does.
    val second = View(after + 1, if (short) first.size else maxOf(0, first.size - 1), pair, 2)
    return listOf(
      layout("planar", true, y, view(after, small, 1, half, rows), view(after + gap, small, 1, half, rows)),
      layout("planar, V first", true, y, view(after + gap, small, 1, half, rows), view(after, small, 1, half, rows)),
      layout("planar, rows by turns", true, y, view(after, small * 2, 1, half, rows), view(after + small, small * 2, 1, half, rows)),
      layout("planar, strides of their own", true, y, view(after, small, 1, half, rows), view(after + gap, small + 9, 1, half, rows)),
      layout("NV12", true, y, first, second),
      layout("NV21", true, y, second, first),
      layout("apart with a pixel stride of 2", false, y, view(after, pair, 2, half, rows), view(after + gap, pair, 2, half, rows)),
      layout("pixel stride of 3", false, y, view(after, triple, 3, half, rows), view(after + gap, triple, 3, half, rows)),
      layout("one plane of each kind", false, y, view(after, small, 1, half, rows), view(after + gap, pair, 2, half, rows)),
      layout(
        "Y with a pixel stride of 2", false, view(3, stride.of(width * 2), 2, width, height),
        view(after * 3, small, 1, half, rows), view(after * 3 + gap, small, 1, half, rows),
      ),
    )
  }

  private fun buffer(memory: ByteBuffer, view: View): ByteBuffer {
    val all = memory.duplicate()
    all.limit(view.at + view.size)
    all.position(view.at)
    return all.slice()
  }

  private fun memory(noise: ByteArray, direct: Boolean): ByteBuffer {
    val made = if (direct) ByteBuffer.allocateDirect(noise.size) else ByteBuffer.allocate(noise.size)
    made.put(noise)
    made.clear()
    return made
  }

  private fun bytes(memory: ByteBuffer) = ByteArray(memory.capacity()).also { memory.duplicate().get(it) }

  /** The picture inside the one of the encoder, which can say that its own starts at [left], [top]. */
  private fun compare(width: Int, height: Int, left: Int, top: Int, stride: Stride, short: Boolean, random: Random) {
    for (layout in layouts(left + width, top + height, stride, short)) for (direct in listOf(false, true)) {
      val name = "${layout.name} ${width}x$height at $left, $top, stride ${stride.name} short=$short direct=$direct"
      val noise = random.nextBytes(layout.size)
      val views = listOf(layout.y, layout.u, layout.v)
      val expected = memory(noise, direct)
      val got = memory(noise, direct)
      val buffers = views.map { buffer(got, it) }
      // An encoder may hand its buffers over in any position.
      buffers.forEach { it.position(it.limit() / 3) }
      val writer = YuvWriter(width, height)
      writer.checkRoom(left + width, top + height, left, top)
      // Twice: the second picture finds the rows of the first in the arrays and in the memory.
      repeat(2) {
        val argb = IntArray(width * height) { random.nextInt() }
        // The old loop knows no start: its buffers begin there.
        val cut = views.mapIndexed { i, view ->
          val each = if (i == 0) 1 else 2
          val start = minOf(view.size, top / each * view.rowStride + left / each * view.pixelStride)
          View(view.at + start, view.size - start, view.rowStride, view.pixelStride)
        }
        oneByOne(argb, width, height, cut.map { buffer(expected, it) to it })
        val (y, u, v) = buffers.zip(views).mapIndexed { i, (bytes, view) ->
          val each = if (i == 0) 1 else 2
          YuvPlane(bytes, view.rowStride, view.pixelStride, left / each, top / each)
        }
        writer.write(argb, y, u, v)
        // The whole memory: also what is between the planes, around them and at the end of each row.
        assertArrayEquals(name, bytes(expected), bytes(got))
      }
      buffers.zip(views).forEach { (bytes, view) ->
        assertEquals(name, view.size / 3, bytes.position())
        assertEquals(name, view.size, bytes.limit())
      }
    }
  }

  @Test
  fun `writes the same bytes as one sample at a time, whatever the layout`() {
    val random = Random(709)
    val sizes = listOf(1 to 1, 1 to 4, 2 to 1, 2 to 2, 2 to 6, 3 to 3, 3 to 2, 5 to 4, 6 to 5, 16 to 16, 17 to 33, 64 to 48, 97 to 61)
    for ((width, height) in sizes) for (stride in strides) for (short in listOf(false, true)) {
      compare(width, height, 0, 0, stride, short, random)
    }
  }

  @Test
  fun `writes where the encoder says that its picture starts`() {
    val random = Random(2)
    for ((width, height) in listOf(2 to 2, 16 to 16, 34 to 18, 33 to 19)) {
      for ((left, top) in listOf(2 to 0, 0 to 2, 8 to 4, 16 to 32)) for (stride in strides) for (short in listOf(false, true)) {
        compare(width, height, left, top, stride, short, random)
      }
    }
  }

  @Test
  fun `leaves nothing of the picture before in what is encoded`() {
    val (width, height) = 34 to 18
    val pictures = List(2) { seed -> IntArray(width * height) { Random(seed * 7919 + it).nextInt() } }
    for (stride in strides) for (layout in layouts(width, height, stride, short = false)) {
      val views = listOf(layout.y, layout.u, layout.v)
      /** Every sample the encoder reads after [shown] went in, one after the other. */
      fun samples(noise: Int, shown: List<IntArray>): List<Byte> {
        val memory = memory(Random(noise).nextBytes(layout.size), direct = true)
        val writer = YuvWriter(width, height)
        for (argb in shown) {
          val (y, u, v) = views.map { YuvPlane(buffer(memory, it), it.rowStride, it.pixelStride) }
          writer.write(argb, y, u, v)
        }
        return views.flatMapIndexed { i, view ->
          val each = if (i == 0) 1 else 2
          val bytes = buffer(memory, view)
          (0 until height / each).flatMap { row ->
            (0 until width / each).map { col -> bytes.get(row * view.rowStride + col * view.pixelStride) }
          }
        }
      }
      assertEquals("${layout.name}, ${stride.name}", samples(1, pictures.takeLast(1)), samples(2, pictures))
    }
  }

  private fun refused(what: String, write: () -> Unit) {
    try {
      write()
    } catch (_: IllegalStateException) {
      return
    }
    throw AssertionError("$what was taken for good")
  }

  @Test
  fun `refuses planes that write over each other`() {
    val (width, height) = 64 to 48
    val argb = IntArray(width * height) { Random(it).nextInt() }
    val memory = ByteBuffer.allocateDirect(width * height * 4)
    fun plane(at: Int, stride: Int, step: Int) = YuvPlane(buffer(memory, View(at, memory.capacity() - at, stride, step)), stride, step)
    val y = plane(0, width, 1)
    val end = width * height
    val layouts = mapOf(
      "U and V in one place" to listOf(y, plane(end, 32, 1), plane(end, 32, 1)),
      "U and V in one place, by turns" to listOf(y, plane(end, 64, 2), plane(end, 64, 2)),
      "V on the second half of U" to listOf(y, plane(end, 32, 1), plane(end + 32 * 12, 32, 1)),
      "U on the last rows of Y" to listOf(y, plane(end - 2 * width, 32, 1), plane(end * 2, 32, 1)),
      "rows shorter than the picture" to listOf(plane(0, width / 2, 1), plane(end, 32, 1), plane(end * 2, 32, 1)),
      "every sample in one byte" to listOf(plane(0, width, 0), plane(end, 32, 1), plane(end * 2, 32, 1)),
    )
    for ((name, planes) in layouts) {
      refused(name) { YuvWriter(width, height).write(argb, planes[0], planes[1], planes[2]) }
    }
  }

  @Test
  fun `refuses a picture that does not fit in the one of the encoder`() {
    val writer = YuvWriter(32, 16)
    writer.checkRoom(32, 16, 0, 0)
    writer.checkRoom(64, 32, 32, 16)
    for ((across, down, left, top) in listOf(
      listOf(31, 16, 0, 0), listOf(32, 15, 0, 0), listOf(40, 16, 10, 0), listOf(32, 20, 0, 6),
      listOf(64, 32, 1, 0), listOf(64, 32, 0, 3), listOf(64, 32, -2, 0), listOf(64, 32, 0, -2),
    )) refused("$left, $top of ${across}x$down") { writer.checkRoom(across, down, left, top) }
  }

  @Test
  fun `writes a row at a time into the layouts it knows`() {
    val (width, height) = 64 to 48
    for (stride in strides) for (short in listOf(false, true)) {
      for (layout in layouts(width, height, stride, short).filter { it.byRows }) {
        val memory = memory(Random(1).nextBytes(layout.size), direct = true)
        val planes = listOf(layout.y, layout.u, layout.v).map { Counted(buffer(memory, it), it.rowStride, it.pixelStride) }
        YuvWriter(width, height).write(IntArray(width * height), planes[0], planes[1], planes[2])
        assertEquals("${layout.name}: rows of Y", height, planes[0].writes)
        // A row of each and, where U and V share memory, up to four writes to find out.
        val chroma = planes[1].writes + planes[2].writes
        assertTrue("${layout.name}: $chroma writes for ${height / 2} rows of U and V", chroma in height..height + 4)
      }
    }
  }

  @Test
  fun `fails like before when a plane has no room for the picture`() {
    val argb = IntArray(16 * 16)
    fun plane(size: Int, stride: Int) = YuvPlane(ByteBuffer.allocate(size), stride, 1)
    for (sizes in listOf(listOf(255, 64, 64), listOf(256, 63, 64), listOf(256, 64, 63))) {
      val (y, u, v) = sizes.zip(listOf(16, 8, 8), ::plane)
      try {
        YuvWriter(16, 16).write(argb, y, u, v)
      } catch (_: IndexOutOfBoundsException) {
        continue
      }
      throw AssertionError("$sizes took a picture that does not fit")
    }
  }
}
