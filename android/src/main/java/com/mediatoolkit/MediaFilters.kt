package com.margelo.nitro.com.mediatoolkit

import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import androidx.media3.common.util.UnstableApi

@UnstableApi
internal object MediaFilters {

    fun getColorMatrix(filterName: String?): FloatArray? {
        if (filterName == null) return null
        
        return when (filterName) {
            "bw" -> floatArrayOf(
                0.33f, 0.59f, 0.11f, 0f, 0f,
                0.33f, 0.59f, 0.11f, 0f, 0f,
                0.33f, 0.59f, 0.11f, 0f, 0f,
                0f, 0f, 0f, 1f, 0f
            )
            "vintage" -> floatArrayOf(
                0.393f, 0.769f, 0.189f, 0f, 0f,
                0.349f, 0.686f, 0.168f, 0f, 0f,
                0.272f, 0.534f, 0.131f, 0f, 0f,
                0f, 0f, 0f, 1f, 0f
            )
            "bright_pink" -> {
                // Brightness/contrast boost with slight pink tint
                // Boost R and B
                val contrast = 1.1f
                val brightness = 15f // offsets
                
                floatArrayOf(
                    1.15f * contrast, 0f, 0f, 0f, brightness, // R slightly boosted
                    0f, 1.0f * contrast, 0f, 0f, brightness,  // G normal
                    0f, 0f, 1.1f * contrast, 0f, brightness,  // B slightly boosted
                    0f, 0f, 0f, 1f, 0f
                )
            }
            else -> null
        }
    }
    
    fun getColorFilter(filterName: String?): ColorMatrixColorFilter? {
        val matrixArray = getColorMatrix(filterName) ?: return null
        return ColorMatrixColorFilter(ColorMatrix(matrixArray))
    }
    
    fun getMedia3Effect(filterName: String?): androidx.media3.common.Effect? {
        val matrixArray = getColorMatrix(filterName) ?: return null
        
        // RgbMatrix in Media3 expects a 4x4 matrix, but ColorMatrix is 4x5.
        // We extract the 4x4 scale part, omitting translation.
        return androidx.media3.effect.RgbMatrix { presentationTimeUs, useHdr ->
            floatArrayOf(
                matrixArray[0], matrixArray[1], matrixArray[2], matrixArray[3],
                matrixArray[5], matrixArray[6], matrixArray[7], matrixArray[8],
                matrixArray[10], matrixArray[11], matrixArray[12], matrixArray[13],
                matrixArray[15], matrixArray[16], matrixArray[17], matrixArray[18]
            )
        }
    }

    /**
     * Loads a LUT image. Throws instead of returning null, so a LUT that can't be loaded
     * fails the operation rather than producing an ungraded result.
     */
    fun loadLut(context: android.content.Context, lutUri: String): LutCube {
        val bmp = try {
            UriHelper.open(context, lutUri).use { android.graphics.BitmapFactory.decodeStream(it) }
        } catch (e: Exception) {
            // For an HTTP error the message is only the URL again, so name the exception instead.
            val reason = e.message?.takeUnless { it == lutUri } ?: e.javaClass.simpleName
            throw MediaToolkitException.InvalidInput("Cannot load LUT: $lutUri ($reason)")
        } ?: throw MediaToolkitException.InvalidInput("LUT is not a readable image: $lutUri")
        try {
            val layout = LutCube.layoutFor(bmp.width, bmp.height)
                ?: throw MediaToolkitException.InvalidInput("LUT must be a 512x512 image, got ${bmp.width}x${bmp.height}: $lutUri")
            val pixels = IntArray(bmp.width * bmp.height)
            bmp.getPixels(pixels, 0, bmp.width, 0, 0, bmp.width, bmp.height)
            return LutCube.fromPixels(pixels, layout)
        } finally {
            bmp.recycle()
        }
    }

    fun getLutEffect(lut: LutCube): androidx.media3.common.Effect =
        androidx.media3.effect.SingleColorLut.createFromCube(lut.toArray())

    fun applyLUTToBitmap(src: android.graphics.Bitmap, lut: LutCube): android.graphics.Bitmap {
        val width = src.width
        val height = src.height
        val pixels = IntArray(width * height)
        src.getPixels(pixels, 0, width, 0, 0, width, height)

        for (i in pixels.indices) {
            val color = pixels[i]
            val mapped = lut.lookup((color shr 16) and 0xFF, (color shr 8) and 0xFF, color and 0xFF)
            pixels[i] = (color and 0xFF000000.toInt()) or (mapped and 0x00FFFFFF)
        }

        val outBmp = android.graphics.Bitmap.createBitmap(width, height, src.config ?: android.graphics.Bitmap.Config.ARGB_8888)
        outBmp.setPixels(pixels, 0, width, 0, 0, width, height)
        return outBmp
    }
}
