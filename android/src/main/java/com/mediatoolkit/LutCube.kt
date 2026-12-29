package com.margelo.nitro.com.mediatoolkit

/** Colours of a 3D LUT, indexed by input red, green and blue level. Free of Android types so it can be unit tested. */
internal class LutCube private constructor(val size: Int, private val colors: Array<Array<IntArray>>) {

    /** ARGB cube as `[red][green][blue]`, the layout Media3's SingleColorLut.createFromCube expects. */
    fun toArray(): Array<Array<IntArray>> = colors

    /** Maps an opaque 0-255 colour to the nearest LUT entry. */
    fun lookup(red: Int, green: Int, blue: Int): Int {
        val max = size - 1
        return colors[(red * max + 127) / 255][(green * max + 127) / 255][(blue * max + 127) / 255]
    }

    /** Where each colour of a cube with [size] levels per channel sits in a LUT image. */
    class Layout internal constructor(val size: Int, internal val index: (Int, Int, Int) -> Int)

    companion object {
        private const val MAX_SIZE = 64

        /**
         * Picks the layout from the image size, or returns null if it isn't a supported LUT:
         * - HALD: T^3 x T^3 pixels in T x T tiles, one tile per blue level, red along x and
         *   green along y. The documented 512 x 512 image has 8 x 8 tiles and 64 levels.
         * - Media3's own: N x N^2 pixels, one tile per red level, blue along x and green along y.
         */
        fun layoutFor(width: Int, height: Int): Layout? {
            if (width == height) {
                val tiles = (2..8).firstOrNull { it * it * it == width } ?: return null
                val size = tiles * tiles
                return Layout(size) { r, g, b -> ((b / tiles) * size + g) * width + (b % tiles) * size + r }
            }
            if (width in 2..MAX_SIZE && height == width * width) {
                return Layout(width) { r, g, b -> (r * width + g) * width + b }
            }
            return null
        }

        fun fromPixels(pixels: IntArray, layout: Layout): LutCube {
            val n = layout.size
            return LutCube(n, Array(n) { r -> Array(n) { g -> IntArray(n) { b -> pixels[layout.index(r, g, b)] } } })
        }
    }
}
