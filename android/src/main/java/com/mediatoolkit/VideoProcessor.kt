package com.margelo.nitro.com.mediatoolkit

import android.content.Context
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.net.Uri
import android.os.Build
import android.util.Log
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.EncoderSelector
import androidx.media3.transformer.EncoderUtil
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import androidx.media3.effect.Presentation
import androidx.media3.effect.ScaleAndRotateTransformation
import androidx.media3.effect.SpeedChangeEffect
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.common.util.UnstableApi
import com.google.common.collect.ImmutableList
import java.io.File
import java.util.UUID
import java.util.concurrent.CountDownLatch

/**
 * Video trim, crop, compress using Jetpack Media3 Transformer.
 * All operations block the calling thread (call from bg thread/coroutine).
 */
@UnstableApi
internal object VideoProcessor {
  private const val TAG = "VideoProcessor"
  private const val MAX_GIF_TOTAL_PIXELS = 40_000_000L

  // ─── TRIM ────────────────────────────────────────────────────────────────

  fun trimVideo(
    context: Context,
    uri: String,
    startMs: Long,
    endMs: Long,
    outputPath: String?,
    onProgress: (Int) -> Unit
  ): Map<String, Any> {
    val out = outputPath ?: tempPath()
    val mediaUri = toAndroidUri(uri)

    val clippingConfig = androidx.media3.common.MediaItem.ClippingConfiguration.Builder()
      .setStartPositionMs(startMs)
      .setEndPositionMs(endMs)
      .build()

    val mediaItem = MediaItem.Builder()
      .setUri(mediaUri)
      .setClippingConfiguration(clippingConfig)
      .build()

    return runTransform(context, mediaItem, effects = Effects.EMPTY, out, onProgress)
  }

  // ─── CROP ────────────────────────────────────────────────────────────────

  fun cropVideo(
    context: Context,
    uri: String,
    x: Float,
    y: Float,
    width: Float,
    height: Float,
    outputPath: String?,
    onProgress: (Int) -> Unit
  ): Map<String, Any> {
    val out = outputPath ?: tempPath()
    val mediaUri = toAndroidUri(uri)
    val mediaItem = MediaItem.Builder().setUri(mediaUri).build()

    // x, y, width, height are in [0,1] relative to original frame.
    // Media3 Crop uses Normalized Device Coordinates (NDC) [-1, 1], where (-1, -1) is bottom-left.
    val left = x * 2.0f - 1.0f
    val right = (x + width) * 2.0f - 1.0f
    val top = 1.0f - y * 2.0f
    val bottom = 1.0f - (y + height) * 2.0f

    val cropEffect = androidx.media3.effect.Crop(left, right, bottom, top)
    val effects = Effects(emptyList(), listOf(cropEffect))

    return runTransform(context, mediaItem, effects, out, onProgress)
  }

  // ─── TRIM + CROP (single pass) ───────────────────────────────────────────

  fun trimAndCropVideo(
    context: Context,
    uri: String,
    startMs: Long,
    endMs: Long,
    x: Float,
    y: Float,
    width: Float,
    height: Float,
    outputPath: String?,
    onProgress: (Int) -> Unit
  ): Map<String, Any> {
    val out = outputPath ?: tempPath()

    val clippingConfig = androidx.media3.common.MediaItem.ClippingConfiguration.Builder()
      .setStartPositionMs(startMs)
      .setEndPositionMs(endMs)
      .build()

    val mediaItem = MediaItem.Builder()
      .setUri(toAndroidUri(uri))
      .setClippingConfiguration(clippingConfig)
      .build()

    // Media3 Crop uses Normalized Device Coordinates (NDC) [-1, 1], where (-1, -1) is bottom-left.
    val left = x * 2.0f - 1.0f
    val right = (x + width) * 2.0f - 1.0f
    val top = 1.0f - y * 2.0f
    val bottom = 1.0f - (y + height) * 2.0f

    val cropEffect = androidx.media3.effect.Crop(left, right, bottom, top)
    val effects = Effects(emptyList(), listOf(cropEffect))

    // Must re-encode for crop, but only ONE pass (faster than trim then crop)
    return runTransform(context, mediaItem, effects, out, onProgress)
  }

  // ─── PROCESS (Trim + Crop + Flip + Rotate) ───────────────────────────────

  fun processVideo(
    context: Context,
    uri: String,
    startMs: Long,
    endMs: Long,
    cropX: Float,
    cropY: Float,
    cropWidth: Float,
    cropHeight: Float,
    flip: String?,
    rotation: Double,
    lutUri: String?,
    outputPath: String?,
    onProgress: (Int) -> Unit
  ): Map<String, Any> {
    val out = outputPath ?: tempPath()

    val clippingConfig = if (startMs > 0 || endMs > 0) {
      androidx.media3.common.MediaItem.ClippingConfiguration.Builder()
        .setStartPositionMs(startMs)
        .setEndPositionMs(if (endMs > 0) endMs else Long.MIN_VALUE) // Using default end behavior
        .build()
    } else {
      androidx.media3.common.MediaItem.ClippingConfiguration.UNSET
    }

    val mediaItem = MediaItem.Builder()
      .setUri(toAndroidUri(uri))
      .setClippingConfiguration(clippingConfig)
      .build()

    val effectList = mutableListOf<androidx.media3.common.Effect>()

    // 1. Crop
    if (cropWidth > 0 && cropHeight > 0) {
      val left = cropX * 2.0f - 1.0f
      val right = (cropX + cropWidth) * 2.0f - 1.0f
      val top = 1.0f - cropY * 2.0f
      val bottom = 1.0f - (cropY + cropHeight) * 2.0f
      effectList.add(androidx.media3.effect.Crop(left, right, bottom, top))
    }

    // 2. Transform (Flip/Rotate)
    if (!flip.isNullOrEmpty() || rotation != 0.0) {
      val scaleX = if (flip == "horizontal") -1f else 1f
      val scaleY = if (flip == "vertical") -1f else 1f
      effectList.add(
        ScaleAndRotateTransformation.Builder()
          .setScale(scaleX, scaleY)
          .setRotationDegrees(rotation.toFloat())
          .build()
      )
    }

    // 3. LUT
    if (!lutUri.isNullOrEmpty()) {
        effectList.add(MediaFilters.getLutEffect(MediaFilters.loadLut(context, lutUri)))
    }

    val effects = Effects(emptyList(), effectList)

    // processVideo always re-encodes. Without an explicit bitrate,
    // Media3 Transformer picks a very low default, causing severe blur.
    // 4 Mbps balances quality vs file size — locket clips are short (2-5s) so this
    // keeps video sharp enough while not inflating size before compressVideo.
    return runTransform(context, mediaItem, effects, out, onProgress, targetBitrate = 4_000_000, toneMapHdr = true)
  }

  // ─── ROTATE ──────────────────────────────────────────────────────────────

  fun rotateVideo(
    context: Context,
    uri: String,
    degrees: Double,
    outputPath: String?,
    onProgress: (Int) -> Unit
  ): Map<String, Any> {
    val out = outputPath ?: tempPath()
    val mediaUri = toAndroidUri(uri)
    val mediaItem = MediaItem.Builder().setUri(mediaUri).build()

    val rotateEffect = ScaleAndRotateTransformation.Builder().setRotationDegrees(degrees.toFloat()).build()
    val effects = Effects(emptyList(), listOf(rotateEffect))

    return runTransform(context, mediaItem, effects, out, onProgress)
  }

  // ─── FLIP ────────────────────────────────────────────────────────────────

  fun flipVideo(
    context: Context,
    uri: String,
    direction: String,
    outputPath: String?,
    onProgress: (Int) -> Unit
  ): Map<String, Any> {
    val out = outputPath ?: tempPath()
    val mediaUri = toAndroidUri(uri)
    val mediaItem = MediaItem.Builder().setUri(mediaUri).build()

    val scaleX = if (direction == "horizontal") -1f else 1f
    val scaleY = if (direction == "vertical") -1f else 1f
    val flipEffect = ScaleAndRotateTransformation.Builder().setScale(scaleX, scaleY).build()
    val effects = Effects(emptyList(), listOf(flipEffect))

    return runTransform(context, mediaItem, effects, out, onProgress)
  }

  // ─── CHANGE SPEED ────────────────────────────────────────────────────────
  fun changeVideoSpeed(
    context: Context,
    uri: String,
    speed: Double,
    outputPath: String?,
    onProgress: (Int) -> Unit
  ): Map<String, Any> {
    val out = outputPath ?: tempPath()
    val mediaUri = toAndroidUri(uri)
    val mediaItem = MediaItem.Builder().setUri(mediaUri).build()

    val sonicAudioProcessor = SonicAudioProcessor()
    sonicAudioProcessor.setSpeed(speed.toFloat())
    sonicAudioProcessor.setPitch(1.0f)

    val speedEffect = SpeedChangeEffect(speed.toFloat())
    val effects = Effects(listOf(sonicAudioProcessor), listOf(speedEffect))

    return runTransform(context, mediaItem, effects, out, onProgress)
  }

  // ─── EXTRACT AUDIO ───────────────────────────────────────────────────────
  fun extractAudio(
    context: Context,
    uri: String,
    outputPath: String?,
    onProgress: (Int) -> Unit
  ): Map<String, Any> {
    val out = outputPath ?: tempPath("m4a")
    val mediaUri = toAndroidUri(uri)
    val mediaItem = MediaItem.Builder().setUri(mediaUri).build()

    return runTransform(context, mediaItem, Effects.EMPTY, out, onProgress, removeVideo = true)
  }

  // ─── GENERATE PREVIEW (GIF) ──────────────────────────────────────────────
  fun generateVideoPreview(
    context: Context,
    uri: String,
    fps: Int,
    durationMs: Int,
    maxWidth: Int,
    quality: Int,
    outputPath: String?
  ): Map<String, Any> {
    val retriever = android.media.MediaMetadataRetriever()
    try {
      retriever.setDataSource(context, toAndroidUri(uri))
      
      val actualDuration = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
      val captureDuration = minOf(actualDuration, durationMs.toLong())
      var sourceWidth = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
      var sourceHeight = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
      val sourceRotation = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
      if (sourceRotation == 90 || sourceRotation == 270) {
        val tmp = sourceWidth
        sourceWidth = sourceHeight
        sourceHeight = tmp
      }
      
      val framesToCapture = (captureDuration / 1000.0 * fps).toInt()
      if (framesToCapture <= 0) throw MediaToolkitException.ProcessingFailed("Video is too short for preview")

      val plannedSize = scaledSize(sourceWidth, sourceHeight, maxWidth)
      val totalPixels = plannedSize.first.toLong() * plannedSize.second.toLong() * framesToCapture.toLong()
      if (plannedSize.first > 0 && plannedSize.second > 0 && totalPixels > MAX_GIF_TOTAL_PIXELS) {
        throw MediaToolkitException.InvalidInput(
          "GIF is too large: ${plannedSize.first}x${plannedSize.second} x $framesToCapture frames. Use maxWidth 320/540/720 or a shorter duration."
        )
      }

      val out = outputPath ?: tempPath("gif")
      
      val encoder = AnimatedGifEncoder()
      encoder.start(out)
      encoder.setDelay(1000 / fps)
      encoder.setRepeat(0) // 0 = infinite loop
      
      // Quality mapping: 1 is best, 20 is fast/lower. Default is 10.
      val q = quality.coerceIn(0, 100)
      val mappedQuality = maxOf(1, 21 - (q / 5)) 
      encoder.setQuality(mappedQuality)

      var outWidth = 0
      var outHeight = 0
      
      for (i in 0 until framesToCapture) {
        val timeMs = (i.toDouble() / fps * 1000.0).toLong()
        val bitmap = retriever.getFrameAtTime(timeMs * 1000L, android.media.MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
        if (bitmap != null) {
          val scaledBitmap = if (maxWidth > 0 && bitmap.width > maxWidth) {
            val scale = maxWidth.toFloat() / bitmap.width
            val newH = (bitmap.height * scale).toInt()
            android.graphics.Bitmap.createScaledBitmap(bitmap, maxWidth, newH, true)
              .also { if (it !== bitmap) bitmap.recycle() }
          } else bitmap

          if (outWidth == 0) {
             outWidth = scaledBitmap.width
             outHeight = scaledBitmap.height
          }
          encoder.addFrame(scaledBitmap)
          scaledBitmap.recycle()
        }
      }
      encoder.finish()

      if (outWidth == 0 || outHeight == 0) {
        val bounds = android.graphics.BitmapFactory.Options().apply {
          inJustDecodeBounds = true
        }
        android.graphics.BitmapFactory.decodeFile(out, bounds)
        if (bounds.outWidth > 0 && bounds.outHeight > 0) {
          outWidth = bounds.outWidth
          outHeight = bounds.outHeight
        }
      }

      if (outWidth == 0 || outHeight == 0) {
        val scaled = scaledSize(sourceWidth, sourceHeight, maxWidth)
        outWidth = scaled.first
        outHeight = scaled.second
      }
      
      val outFile = File(out)
      return mapOf(
        "uri"      to "file://$out",
        "size"     to outFile.length(),
        "width"    to outWidth,
        "height"   to outHeight,
        "duration" to captureDuration,
        "mime"     to "image/gif"
      )
    } catch (e: Exception) {
      if (e is MediaToolkitException) throw e
      throw MediaToolkitException.ProcessingFailed("Failed to generate preview: ${e.message}")
    } finally {
      retriever.release()
    }
  }

  // ─── COMPRESS ────────────────────────────────────────────────────────────

  fun compressVideo(
    context: Context,
    uri: String,
    startMs: Double?,      // null = from the start
    endMs: Double?,        // null = to the end
    quality: String,
    bitrate: Int,          // 0 = use quality preset (matches iOS behaviour)
    targetSizeInMB: Double,
    minResolution: Double,
    maxWidth: Int,
    muteAudio: Boolean,
    outputPath: String?,
    onProgress: (Int) -> Unit
  ): Map<String, Any> {
    val out = outputPath ?: tempPath()
    val mediaUri = toAndroidUri(uri)
    // Get duration and dimensions using MediaMetadataRetriever
    var durationMs = 0L
    var videoW = 0
    var videoH = 0
    var origBitrate = 0
    var origSizeMB = 0.0
    try {
        val retriever = android.media.MediaMetadataRetriever()
        val pathStr: String = if (mediaUri.scheme == "file") mediaUri.path ?: uri else uri
        
        val f = java.io.File(pathStr)
        if (f.exists()) origSizeMB = f.length() / (1024.0 * 1024.0)
        
        if (mediaUri.scheme == "content") {
            try {
                context.contentResolver.query(mediaUri, null, null, null, null)?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val sizeIndex = cursor.getColumnIndex(android.provider.OpenableColumns.SIZE)
                        if (sizeIndex != -1) {
                            val size = cursor.getLong(sizeIndex)
                            if (size > 0) origSizeMB = size / (1024.0 * 1024.0)
                        }
                    }
                }
                if (origSizeMB <= 0) {
                    context.contentResolver.openFileDescriptor(mediaUri, "r")?.use { pfd ->
                        origSizeMB = pfd.statSize / (1024.0 * 1024.0)
                    }
                }
            } catch (ignored: Exception) {}
            retriever.setDataSource(context, mediaUri)
        } else {
            retriever.setDataSource(pathStr)
        }
        
        durationMs = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
        videoW = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
        videoH = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
        
        val rotation = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
        
        android.util.Log.d("VideoProcessor", "Original Metadata: w=\${videoW}, h=\${videoH}, rot=\${rotation}")
        
        if (rotation == 90 || rotation == 270) {
            val tmp = videoW
            videoW = videoH
            videoH = tmp
        }
        
        origBitrate = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_BITRATE)?.toIntOrNull() ?: 0
        retriever.release()
    } catch (e: Exception) {
        android.util.Log.e("VideoProcessor", "Metadata extraction failed", e)
    }

    val trimRange = try {
      VideoTrimRange.resolve(startMs, endMs, durationMs)
    } catch (e: IllegalArgumentException) {
      throw MediaToolkitException.InvalidInput(e.message ?: "Invalid trim range")
    }
    val trimRequested = trimRange != null
    // Validate before creating Media3's clipping configuration so all invalid
    // ranges reject as InvalidInput, including reversed and out-of-bounds ranges.
    val mediaItemBuilder = MediaItem.Builder().setUri(mediaUri)
    if (trimRange != null) {
        mediaItemBuilder.setClippingConfiguration(
          MediaItem.ClippingConfiguration.Builder()
            .setStartPositionMs(trimRange.startMs)
            .setEndPositionMs(trimRange.endMs)
            .build()
        )
        val trimDurationMs = trimRange.endMs - trimRange.startMs
        // Budget the trimmed range, not the whole source.
        origSizeMB = origSizeMB * trimDurationMs / durationMs
        durationMs = trimDurationMs
    }
    val mediaItem = mediaItemBuilder.build()

    var computedBitrate = 0
    var finalWidth = videoW
    var finalHeight = videoH

    if (targetSizeInMB > 0 && durationMs > 0) {
        val durationSecs = durationMs / 1000.0
        val shortEdge = minOf(videoW, videoH).toDouble()

        // --- Impossible Compression Rejection Logic ---
        val minRequiredBitrate = 400_000 + if (muteAudio) 0 else 96_000
        val minRequiredMB = (durationSecs * minRequiredBitrate) / (8.0 * 1024 * 1024)
        if (targetSizeInMB < minRequiredMB) {
            val reqMBStr = String.format("%.1f", minRequiredMB)
            throw MediaToolkitException.InvalidInput("Target size (${targetSizeInMB}MB) is impossible for a ${durationSecs.toInt()}s video. Minimum required limit is ~${reqMBStr}MB to prevent corruption.")
        }
        // A trimmed range's size is only an estimate; encode it rather than reject.
        if (!trimRequested && origSizeMB > 0 && targetSizeInMB >= origSizeMB) {
            val reqMBStr = String.format("%.1f", origSizeMB)
            throw MediaToolkitException.InvalidInput("Target size (${targetSizeInMB}MB) must be smaller than the original video size (${reqMBStr}MB).")
        }
        // ----------------------------------------------

        // ── Smart Resolution + Bitrate (consistent budget) ────────────────
        // Use a SINGLE budget margin for both resolution and bitrate to avoid
        // the "double-down" problem (resolution sized for 100% but bitrate
        // slashed to 65% → over-compressed + blurry output).
        //
        // 85% margin accounts for:
        //   • ~5%  MP4 container overhead (moov atom, headers, padding)
        //   • ~10% H.264 hardware encoder variance (overshoot)
        val BUDGET_MARGIN = 0.85
        val TARGET_BPPPS = 4.5  // bits per pixel per second — empirical H.264 sweet spot
        val AUDIO_BITRATE = 128_000.0

        // Step 1: Calculate video bitrate budget
        var videoBudget = (targetSizeInMB * BUDGET_MARGIN * 1024 * 1024 * 8) / durationSecs
        if (!muteAudio) videoBudget -= AUDIO_BITRATE
        if (videoBudget < 100_000) videoBudget = 100_000.0

        // Step 2: Calculate optimal resolution that matches this budget
        val targetPixels = videoBudget / TARGET_BPPPS
        val currentPixels = videoW.toDouble() * videoH.toDouble()

        var scale = Math.sqrt(targetPixels / currentPixels)
        if (scale > 1.0) scale = 1.0 // Never upscale

        var computedShortEdge = shortEdge * scale

        if (minResolution > 0 && minResolution > shortEdge) {
            throw MediaToolkitException.InvalidInput("minResolution (${minResolution.toInt()}p) exceeds video's actual resolution (${shortEdge.toInt()}p). Cannot upscale beyond original.")
        }

        // Calculate a safe minimum resolution floor to prevent extreme pixelation.
        // We ensure resolution never drops below ~33% of original, with a hard floor of 240p.
        val autoMinRes = maxOf(240.0, shortEdge * 0.33)
        
        // Use user's minResolution if valid, otherwise use the safe auto floor.
        val effectiveMinRes = if (minResolution > 0) minResolution.toDouble() else minOf(autoMinRes, shortEdge)

        if (computedShortEdge < effectiveMinRes) {
            if (minResolution > 0) {
                throw MediaToolkitException.InvalidInput("Conflict: To reach target size ${targetSizeInMB}MB, resolution must drop to ~${computedShortEdge.toInt()}p, which violates your minResolution (${minResolution}p). Please increase targetSize or decrease minResolution.")
            } else {
                // No minResolution was explicitly provided — use the safe auto floor.
                // File may overshoot target size (expected trade-off to avoid pixelation).
                android.util.Log.w("VideoProcessor", "Target size ${targetSizeInMB}MB requires ${computedShortEdge.toInt()}p, but capping at auto safe minimum ${effectiveMinRes.toInt()}p. File may overshoot target size.")
                computedShortEdge = effectiveMinRes
                scale = computedShortEdge / shortEdge
            }
        }

        finalWidth = (videoW * scale).toInt()
        finalHeight = (videoH * scale).toInt()
        if (finalWidth % 2 != 0) finalWidth -= 1
        if (finalHeight % 2 != 0) finalHeight -= 1
        // Step 3: Calculate bitrate matched to ACTUAL output resolution.
        // This ensures resolution and bitrate are always in harmony.
        // If minResolution clamped resolution UP, pixelMatchedBitrate will
        // exceed the budget — we cap at budget (file may overshoot, expected).
        val finalPixels = finalWidth.toDouble() * finalHeight.toDouble()
        val pixelMatchedBitrate = (finalPixels * TARGET_BPPPS).toInt()
        computedBitrate = minOf(pixelMatchedBitrate, videoBudget.toInt())

        if (computedBitrate > 20_000_000) computedBitrate = 20_000_000
        if (computedBitrate < 200_000) computedBitrate = 200_000

        // Never exceed original bitrate (prevents inflation for mild compression)
        if (origBitrate > 0 && computedBitrate > (origBitrate * 0.85).toInt()) {
            computedBitrate = (origBitrate * 0.85).toInt()
        }

        android.util.Log.d("VideoProcessor", "Smart Compress Plan: budget=${String.format("%.0f", videoBudget)}bps, res=${finalWidth}x${finalHeight}, bitrate=${computedBitrate}bps, bpp=${String.format("%.1f", computedBitrate.toDouble() / finalPixels)}")
    } else {
        computedBitrate = when {
          bitrate > 0 -> bitrate
          quality == "low"  -> 1_000_000
          quality == "high" -> 8_000_000
          else              -> 4_000_000
        }
    }

    if (maxWidth > 0 && finalWidth > maxWidth) {
        val mwScale = maxWidth.toDouble() / finalWidth
        finalWidth = maxWidth
        finalHeight = (finalHeight * mwScale).toInt()
        if (finalWidth % 2 != 0) finalWidth -= 1
        if (finalHeight % 2 != 0) finalHeight -= 1

        // Re-match bitrate to the reduced resolution (only in smart compress mode)
        if (targetSizeInMB > 0) {
            val reducedPixels = finalWidth.toDouble() * finalHeight.toDouble()
            val reducedBitrate = (reducedPixels * 4.5).toInt()
            computedBitrate = minOf(computedBitrate, reducedBitrate)
            if (computedBitrate < 200_000) computedBitrate = 200_000
        }
    }

    val effects: Effects = if (finalWidth != videoW || finalHeight != videoH) {
      val presentation = Presentation.createForWidthAndHeight(finalWidth, finalHeight, Presentation.LAYOUT_SCALE_TO_FIT)
      Effects(emptyList(), listOf(presentation))
    } else {
      Effects.EMPTY
    }

    val result = runTransform(context, mediaItem, effects, out, onProgress, targetBitrate = computedBitrate, removeAudio = muteAudio, toneMapHdr = true)

    // Post-compression validation and fallback
    val outFile = File(out)
    if (outFile.exists()) {
        val finalSizeMB = outFile.length() / (1024.0 * 1024.0)

        if (targetSizeInMB > 0) {
            val pct = (finalSizeMB / targetSizeInMB * 100).toInt()
            android.util.Log.d("VideoProcessor", "Smart Compress Result: target=${targetSizeInMB}MB, actual=${String.format("%.2f", finalSizeMB)}MB (${pct}%)")
        }

        // Fallback: If hardware encoder inflates the file beyond original size,
        // revert to original to prevent making it worse.
        if (!trimRequested && origSizeMB > 0 && !muteAudio && finalSizeMB > origSizeMB) {
            android.util.Log.w("VideoProcessor", "Hardware encoder inflated file from ${String.format("%.1f", origSizeMB)}MB to ${String.format("%.1f", finalSizeMB)}MB. Reverting to original file.")
            if (mediaUri.scheme == "content") {
                context.contentResolver.openInputStream(mediaUri)?.use { input ->
                    outFile.outputStream().use { output ->
                        input.copyTo(output)
                    }
                }
            } else {
                val srcPath: String = if (mediaUri.scheme == "file") mediaUri.path ?: uri else uri
                java.io.File(srcPath).copyTo(outFile, overwrite = true)
            }
        }
    }

    return result
  }

  // ─── CONCAT (passthrough, no re-encode) ─────────────────────────────────

  /**
   * Concatenate multiple local video files into a single output. Builds a
   * Media3 [Composition] with no effects so the Transformer takes the
   * passthrough path (no re-encode), the Android counterpart of
   * AVAssetExportPresetPassthrough on iOS.
   *
   * Returns the sum of input durations in seconds. Audio tracks are
   * carried through silently if missing on a clip.
   */
  fun concatVideos(
    context: Context,
    clipPaths: Array<String>,
    outputPath: String
  ): Double {
    if (clipPaths.isEmpty()) {
      throw MediaToolkitException.InvalidInput("concatVideos: clipPaths is empty")
    }

    val outFile = File(outputPath)
    outFile.parentFile?.mkdirs()
    if (outFile.exists()) outFile.delete()

    data class ClipMeta(val durationMs: Long, val hasAudio: Boolean)
    val clipMetas = ArrayList<ClipMeta>(clipPaths.size)
    var totalDurationMs = 0L

    val retriever = android.media.MediaMetadataRetriever()
    try {
      for (path in clipPaths) {
        val normalized = if (path.startsWith("file://")) path.removePrefix("file://") else path
        val file = File(normalized)
        if (!file.exists()) {
          throw MediaToolkitException.InvalidInput("concatVideos: file not found: $path")
        }
        try {
          retriever.setDataSource(normalized)
        } catch (e: Exception) {
          throw MediaToolkitException.InvalidInput("concatVideos: cannot read $path: ${e.message}")
        }
        val durationMs = retriever
          .extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DURATION)
          ?.toLongOrNull()
          ?: throw MediaToolkitException.InvalidInput("concatVideos: cannot read duration: $path")
        if (durationMs <= 0) {
          throw MediaToolkitException.InvalidInput("concatVideos: invalid duration for: $path")
        }
        val hasAudio = retriever.extractMetadata(
          android.media.MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO
        ) != null
        totalDurationMs += durationMs
        clipMetas.add(ClipMeta(durationMs, hasAudio))
      }
    } finally {
      retriever.release()
    }

    // EditedMediaItemSequence requires all items to share the same track layout.
    // Strip audio from every clip when any clip lacks an audio track so the
    // sequence is homogeneous.
    val stripAudio = clipMetas.any { !it.hasAudio }

    val editedItems = ArrayList<EditedMediaItem>(clipPaths.size)
    for (path in clipPaths) {
      val mediaItem = MediaItem.Builder()
        .setUri(toAndroidUri(path))
        .build()
      // No effects -> Media3 picks passthrough automatically.
      val itemBuilder = EditedMediaItem.Builder(mediaItem)
      if (stripAudio) itemBuilder.setRemoveAudio(true)
      editedItems.add(itemBuilder.build())
    }

    val sequence = EditedMediaItemSequence.Builder(editedItems).build()
    val composition = Composition.Builder(listOf(sequence)).build()

    val latch = CountDownLatch(1)
    var exportError: Exception? = null

    val transformer = Transformer.Builder(context)
      .addListener(object : Transformer.Listener {
        override fun onCompleted(composition: Composition, result: ExportResult) {
          latch.countDown()
        }
        override fun onError(
          composition: Composition,
          result: ExportResult,
          exception: ExportException
        ) {
          exportError = exception
          latch.countDown()
        }
      })
      .build()

    val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
    mainHandler.post {
      try {
        transformer.start(composition, outputPath)
      } catch (e: Exception) {
        exportError = e
        latch.countDown()
      }
    }

    latch.await()

    exportError?.let {
      throw MediaToolkitException.ProcessingFailed("concatVideos failed: ${it.message}")
    }

    return totalDurationMs / 1000.0
  }

  // ─── Core ────────────────────────────────────────────────────────────────

  // A device whose hardware encoder rejects the export (Samsung SM-A526B, OMX.qcom.video.encoder.avc:
  // OMX_ErrorHardware on the first surface frame for some clips, regardless of output size,
  // orientation, colour tags or performance hints) reports the fallback through the result's
  // `encoder` field and the VideoProcessor logcat lines.
  private enum class EncoderAttempt {
    DEFAULT,
    // Media3's default selector only offers hardware encoders when the device has any.
    SOFTWARE_ENCODER,
  }

  private fun runTransform(
    context: Context,
    mediaItem: MediaItem,
    effects: Effects,
    outputPath: String,
    onProgress: (Int) -> Unit,
    targetBitrate: Int = 0,        // 0 = let Media3 decide
    removeAudio: Boolean = false,  // true = strip audio track
    removeVideo: Boolean = false,  // true = strip video track
    toneMapHdr: Boolean = false    // true = HDR input becomes SDR H.264 (see outputConfigsFor)
  ): Map<String, Any> {
    val outFile = File(outputPath)
    outFile.parentFile?.mkdirs()

    val failures = mutableListOf<String>()
    val configs = outputConfigsFor(toneMapHdr, targetBitrate)
    configs@ for ((index, config) in configs.withIndex()) {
      for (attempt in EncoderAttempt.values()) {
        if (outFile.exists()) outFile.delete()
        val label = "${attempt.name.lowercase()}/${config.label}"
        try {
          val encoderName = export(context, mediaItem, effects, outputPath, onProgress, targetBitrate, removeAudio, removeVideo, attempt, config)
          val encoder = "${attempt.name.lowercase()}:${encoderName ?: "none"}"
          if (failures.isEmpty()) {
            Log.i(TAG, "Export used $encoder (${config.label})")
          } else {
            Log.w(TAG, "Export used $encoder (${config.label}) after: ${failures.joinToString(" || ")}")
          }
          return buildResult(outputPath, 0) + ("encoder" to encoder)
        } catch (e: ExportException) {
          failures += "$label: ${describe(e)}"
          if (isVideoEncoderFailure(e)) {
            Log.w(TAG, "Video encoder failed, trying the next encoder: ${failures.last()}")
            continue
          }
          if (index < configs.lastIndex && isOutputConfigFailure(e)) {
            Log.w(TAG, "Output configuration failed, trying the next one: ${failures.last()}")
            continue@configs
          }
          break@configs
        } catch (e: Exception) {
          failures += "$label: ${e.javaClass.simpleName}: ${e.message}"
          break@configs
        }
      }
      // Every encoder failed: a different HDR mode won't help.
      break
    }
    if (outFile.exists()) outFile.delete()
    throw MediaToolkitException.ProcessingFailed("Transform failed: ${failures.joinToString(" || ")}")
  }

  /** Runs one export and returns the name of the video encoder Media3 used, if any. */
  private fun export(
    context: Context,
    mediaItem: MediaItem,
    effects: Effects,
    outputPath: String,
    onProgress: (Int) -> Unit,
    targetBitrate: Int,
    removeAudio: Boolean,
    removeVideo: Boolean,
    attempt: EncoderAttempt,
    config: OutputConfig
  ): String? {
    val latch = CountDownLatch(1)
    var exportError: Exception? = null
    var videoEncoderName: String? = null

    val editedItemBuilder = EditedMediaItem.Builder(mediaItem)
      .setEffects(effects)
    if (removeAudio) {
      editedItemBuilder.setRemoveAudio(true)
    }
    if (removeVideo) {
      editedItemBuilder.setRemoveVideo(true)
    }
    val editedItem = editedItemBuilder.build()
    val composition = Composition.Builder(EditedMediaItemSequence.Builder(editedItem).build())
      .setHdrMode(config.hdrMode)
      .build()

    val transformerBuilder = Transformer.Builder(context)
      .addListener(object : Transformer.Listener {
        override fun onCompleted(composition: Composition, result: ExportResult) {
          videoEncoderName = result.videoEncoderName
          latch.countDown()
        }
        override fun onError(composition: Composition, result: ExportResult, exception: ExportException) {
          exportError = exception
          latch.countDown()
        }
      })
      // Use H.264: more mature encoders on Android, better bitrate compliance than HEVC.
      .setVideoMimeType(MimeTypes.VIDEO_H264)
      .setEncoderFactory(buildEncoderFactory(context, targetBitrate, attempt, config.cbr))
    val transformer = transformerBuilder.build()

    // Run on main thread (Media3 requirement), then wait
    val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
    val progressHolder = ProgressHolder()

    val progressRunnable = object : Runnable {
      override fun run() {
        if (latch.count == 0L) {
          onProgress(100)
          return
        }
        try {
          transformer.getProgress(progressHolder)
          onProgress(progressHolder.progress)
        } catch (e: Exception) {}
        mainHandler.postDelayed(this, 150)
      }
    }

    mainHandler.post {
      try {
        transformer.start(composition, outputPath)
        mainHandler.postDelayed(progressRunnable, 150)
      } catch (e: Exception) {
        exportError = e
        latch.countDown()
      }
    }

    latch.await()

    exportError?.let { throw it }
    return videoEncoderName
  }

  /** HDR mode and bitrate mode for one export; tried in order until one works. */
  private data class OutputConfig(val hdrMode: Int, val cbr: Boolean, val label: String)

  // Kept as HDR, the output can't be H.264, so Media3 picks a 10-bit HEVC encoder instead, and
  // some of those ignore the bitrate (c2.exynos.hevc.encoder: ~49 Mbps for a 4.2 Mbps request).
  // Tone-mapping keeps the output H.264. Media3 can tone-map with OpenGL from API 29 and in the
  // decoder from API 31; below API 29 HDR input stays HDR. Not every device can run either path,
  // so the last configuration is the pre-tone-mapping behaviour: keep HDR, VBR.
  //
  // In VBR, Android asks encoders that support it for a minimum quality, which overrides the
  // bitrate (c2.exynos.h264.encoder: ~5.6 Mbps for any lower request on a 4K60 source), so
  // bitrate-targeted exports ask for CBR.
  private fun outputConfigsFor(toneMapHdr: Boolean, targetBitrate: Int): List<OutputConfig> {
    val keepHdrVbr = OutputConfig(Composition.HDR_MODE_KEEP_HDR, cbr = false, label = "keep-hdr")
    if (!toneMapHdr) return listOf(keepHdrVbr.copy(cbr = targetBitrate > 0))
    val configs = mutableListOf<OutputConfig>()
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
      configs += OutputConfig(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL, cbr = true, label = "tone-map-gl")
    }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
      configs += OutputConfig(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_MEDIACODEC, cbr = true, label = "tone-map-codec")
    }
    if (configs.isEmpty()) {
      configs += keepHdrVbr.copy(cbr = true, label = "keep-hdr-cbr")
    }
    configs += keepHdrVbr
    return configs
  }

  // Failures a different OutputConfig can avoid: OpenGL tone-mapping (frame processing), decoder
  // tone-mapping or 10-bit decoder output (decoder init / format), and no encoder left after
  // Media3 drops those without CBR support (encoding format).
  private fun isOutputConfigFailure(e: ExportException): Boolean = e.errorCode in setOf(
    ExportException.ERROR_CODE_VIDEO_FRAME_PROCESSING_FAILED,
    ExportException.ERROR_CODE_DECODER_INIT_FAILED,
    ExportException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED,
    ExportException.ERROR_CODE_ENCODING_FORMAT_UNSUPPORTED,
  )

  private fun buildEncoderFactory(context: Context, targetBitrate: Int, attempt: EncoderAttempt, cbr: Boolean): DefaultEncoderFactory {
    val selector = if (attempt == EncoderAttempt.SOFTWARE_ENCODER) softwareVideoEncoderSelector else EncoderSelector.DEFAULT
    val settings = VideoEncoderSettings.Builder()
    if (targetBitrate > 0) {
      settings.setBitrate(targetBitrate)
      // DefaultEncoderFactory drops every encoder that doesn't support the requested mode, so only
      // ask for CBR when the encoder it would otherwise pick supports it.
      if (cbr && preferredEncoderSupportsCbr(selector)) {
        settings.setBitrateMode(MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR)
      }
    }
    return DefaultEncoderFactory.Builder(context)
      .setRequestedVideoEncoderSettings(settings.build())
      .setVideoEncoderSelector(selector)
      .build()
  }

  private fun preferredEncoderSupportsCbr(selector: EncoderSelector): Boolean {
    val encoder = selector.selectEncoderInfos(MimeTypes.VIDEO_H264).firstOrNull() ?: return false
    val supported = EncoderUtil.isBitrateModeSupported(
      encoder, MimeTypes.VIDEO_H264, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CBR
    )
    if (!supported) Log.i(TAG, "${encoder.name} doesn't support CBR, using VBR")
    return supported
  }

  private val softwareVideoEncoderSelector = EncoderSelector { mimeType ->
    ImmutableList.copyOf(
      EncoderUtil.getSupportedEncoders(mimeType).filterNot { EncoderUtil.isHardwareAccelerated(it, mimeType) }
    )
  }

  // Covers init failures and errors MediaCodec reports asynchronously once running
  // (ERROR_CODE_ENCODING_FAILED), e.g. OMX_ErrorHardware on the first input frame.
  private fun isVideoEncoderFailure(e: ExportException): Boolean {
    val codec = e.codecInfo ?: return false
    return codec.isVideo && !codec.isDecoder
  }

  private fun describe(e: ExportException): String {
    val cause = e.cause
    val causeDetails = when (cause) {
      null -> null
      is MediaCodec.CodecException ->
        "CodecException(errorCode=${cause.errorCode}, transient=${cause.isTransient}, " +
          "recoverable=${cause.isRecoverable}, diagnostic=${cause.diagnosticInfo}): ${cause.message}"
      else -> "${cause.javaClass.simpleName}: ${cause.message}"
    }
    return listOfNotNull(ExportException.getErrorCodeName(e.errorCode), e.message, causeDetails).joinToString(" | ")
  }


  // ─── THUMBNAIL ──────────────────────────────────────────────────────────────

  fun getThumbnail(
    context: Context,
    uri: String,
    timeMs: Long,
    quality: Int,
    maxWidth: Int,
    cornerRadius: Double,
    outputPath: String?
  ): Map<String, Any> {
    val retriever = android.media.MediaMetadataRetriever()
    try {
      val uriParsed = if (uri.startsWith("file://") || uri.startsWith("content://"))
        android.net.Uri.parse(uri) else android.net.Uri.fromFile(java.io.File(uri))

      try {
        if (uri.startsWith("content://")) {
           retriever.setDataSource(context, uriParsed)
        } else {
           val filePath = if (uri.startsWith("file://")) uri.removePrefix("file://") else uri
           retriever.setDataSource(filePath)
        }
      } catch (e: Exception) {
        throw MediaToolkitException.InvalidInput("Cannot load video: $uri")
      }

      // getFrameAtTime takes microseconds
      val bitmap = retriever.getFrameAtTime(
        timeMs * 1000L,
        android.media.MediaMetadataRetriever.OPTION_CLOSEST_SYNC
      ) ?: throw MediaToolkitException.ProcessingFailed("Could not extract frame at ${timeMs}ms")

      // Source video dimensions (rotation-corrected) — NOT the scaled thumbnail dims
      var srcW = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: bitmap.width
      var srcH = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: bitmap.height
      val rotation = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
      if (rotation == 90 || rotation == 270) { val tmp = srcW; srcW = srcH; srcH = tmp }

      // Downscale thumbnail image if requested
      var scaledBitmap = if (maxWidth > 0 && bitmap.width > maxWidth) {
        val scale = maxWidth.toFloat() / bitmap.width
        val newH = (bitmap.height * scale).toInt()
        android.graphics.Bitmap.createScaledBitmap(bitmap, maxWidth, newH, true)
          .also { if (it !== bitmap) bitmap.recycle() }
      } else bitmap

      if (cornerRadius != 0.0) {
        val rounded = applyCornerRadius(scaledBitmap, cornerRadius.toFloat())
        if (rounded !== scaledBitmap) {
            scaledBitmap.recycle()
            scaledBitmap = rounded
        }
      }

      val forcePng = cornerRadius != 0.0
      val ext = if (forcePng) "png" else "jpg"
      val compressFormat = if (forcePng) android.graphics.Bitmap.CompressFormat.PNG else android.graphics.Bitmap.CompressFormat.JPEG

      val q = quality.coerceIn(0, 100)
      val out = outputPath ?: (System.getProperty("java.io.tmpdir") + "/" + java.util.UUID.randomUUID() + "." + ext)
      val written = java.io.FileOutputStream(out).use { fos ->
        scaledBitmap.compress(compressFormat, q, fos)
      }
      if (!written) throw MediaToolkitException.ProcessingFailed("Failed to encode thumbnail")
      if (scaledBitmap !== bitmap) scaledBitmap.recycle()
      bitmap.recycle()

      // Source video file size (NOT thumbnail file size)
      val srcFilePath = if (uri.startsWith("file://")) uri.removePrefix("file://") else uri
      val srcFileSize = java.io.File(srcFilePath).length()

      // Source video duration in milliseconds
      val srcDurationMs = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L

      return mapOf(
        "uri"      to "file://$out",
        "size"     to srcFileSize,      // source video file size
        "width"    to srcW,             // source video width
        "height"   to srcH,             // source video height
        "duration" to srcDurationMs     // source video duration in ms
      )
    } finally {
      retriever.release()
    }
  }

  // ─── Helpers ─────────────────────────────────────────────────────────────


  private fun toAndroidUri(uri: String): Uri =
    if (uri.startsWith("file://") || uri.startsWith("content://")) Uri.parse(uri)
    else Uri.fromFile(File(uri))

  fun tempPath(ext: String = "mp4"): String {
    val dir = System.getProperty("java.io.tmpdir") ?: "/data/local/tmp"
    File(dir).mkdirs()
    return "$dir/${UUID.randomUUID()}.$ext"
  }

  private fun buildResult(path: String, durationMs: Long): Map<String, Any> {
    val file = File(path)
    val size = file.length()
    // Extract video dimensions via MediaMetadataRetriever
    val retriever = android.media.MediaMetadataRetriever()
    var width = 0; var height = 0; var duration = durationMs
    try {
      retriever.setDataSource(path)
      width = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull() ?: 0
      height = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull() ?: 0
      
      val rotation = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull() ?: 0
      if (rotation == 90 || rotation == 270) {
          val tmp = width
          width = height
          height = tmp
      }
      
      // Always read ACTUAL duration from output file (not the passed parameter)
      duration = retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: durationMs
    } finally {
      retriever.release()
    }
    return mapOf(
      "uri"      to "file://$path",
      "size"     to size,
      "width"    to width,
      "height"   to height,
      "duration" to duration,
      "mime"     to "video/mp4"
    )
  }

  private fun scaledSize(width: Int, height: Int, maxWidth: Int): Pair<Int, Int> {
    if (width <= 0 || height <= 0) return 0 to 0
    if (maxWidth <= 0 || width <= maxWidth) return width to height
    val scale = maxWidth.toDouble() / width.toDouble()
    return maxWidth to (height * scale).toInt()
  }

  private fun applyCornerRadius(bitmap: android.graphics.Bitmap, cornerRadiusPx: Float): android.graphics.Bitmap {
    if (cornerRadiusPx == 0f) return bitmap
    
    var radius = cornerRadiusPx
    if (radius < 0) {
        val percent = minOf(kotlin.math.abs(radius), 100f) / 100f
        val minDimension = minOf(bitmap.width, bitmap.height)
        radius = (minDimension / 2f) * percent
    }

    val output = android.graphics.Bitmap.createBitmap(bitmap.width, bitmap.height, android.graphics.Bitmap.Config.ARGB_8888)
    val canvas = android.graphics.Canvas(output)
    val paint = android.graphics.Paint().apply {
        isAntiAlias = true
        color = android.graphics.Color.BLACK
    }
    val rect = android.graphics.RectF(0f, 0f, bitmap.width.toFloat(), bitmap.height.toFloat())
    
    canvas.drawARGB(0, 0, 0, 0)
    canvas.drawRoundRect(rect, radius, radius, paint)
    
    paint.xfermode = android.graphics.PorterDuffXfermode(android.graphics.PorterDuff.Mode.SRC_IN)
    canvas.drawBitmap(bitmap, 0f, 0f, paint)
    
    return output
  }
}
