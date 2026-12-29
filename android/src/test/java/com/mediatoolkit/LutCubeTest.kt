package com.margelo.nitro.com.mediatoolkit

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class LutCubeTest {
  /** 512x512 LUT with 8x8 tiles: blue selects the tile, red runs along x, green along y. */
  private fun tiled(map: (Int, Int, Int) -> Int): IntArray {
    val pixels = IntArray(512 * 512)
    for (b in 0..63) for (g in 0..63) for (r in 0..63) {
      pixels[((b / 8) * 64 + g) * 512 + (b % 8) * 64 + r] = map(r, g, b)
    }
    return pixels
  }

  private fun argb(r: Int, g: Int, b: Int) =
    (0xFF shl 24) or ((r * 255 / 63) shl 16) or ((g * 255 / 63) shl 8) or (b * 255 / 63)

  private fun read(pixels: IntArray, width: Int, height: Int) =
    LutCube.fromPixels(pixels, LutCube.layoutFor(width, height)!!)

  @Test
  fun readsTheDocumentedLayoutForMedia3() {
    val cube = read(tiled(::argb), 512, 512).toArray()
    assertEquals(64, cube.size)
    for ((r, g, b) in listOf(Triple(0, 0, 0), Triple(63, 0, 0), Triple(0, 63, 0), Triple(0, 0, 63), Triple(12, 34, 56))) {
      assertEquals("$r,$g,$b", argb(r, g, b), cube[r][g][b])
    }
  }

  @Test
  fun looksUpColours() {
    val lut = read(tiled { r, g, b -> argb(63 - r, g, b) }, 512, 512)
    assertEquals(argb(63, 0, 0), lut.lookup(0, 0, 0))
    assertEquals(argb(0, 63, 63), lut.lookup(255, 255, 255))
  }

  @Test
  fun stillReadsMedia3sOwnLayout() {
    val pixels = IntArray(64 * 4096)
    for (r in 0..63) for (g in 0..63) for (b in 0..63) pixels[(r * 64 + g) * 64 + b] = argb(r, g, b)
    assertEquals(argb(12, 34, 56), read(pixels, 64, 4096).toArray()[12][34][56])
  }

  @Test
  fun readsSmallerHaldImages() {
    // 64x64 pixels: 4x4 tiles with 16 levels per channel.
    val pixels = IntArray(64 * 64)
    for (b in 0..15) for (g in 0..15) for (r in 0..15) pixels[((b / 4) * 16 + g) * 64 + (b % 4) * 16 + r] = argb(r, g, b)
    val lut = read(pixels, 64, 64)
    assertEquals(16, lut.size)
    assertEquals(argb(3, 7, 11), lut.toArray()[3][7][11])
  }

  @Test
  fun rejectsOtherSizes() {
    assertNull(LutCube.layoutFor(128, 128))
    assertNull(LutCube.layoutFor(512, 256))
    assertNull(LutCube.layoutFor(1, 1))
  }
}
