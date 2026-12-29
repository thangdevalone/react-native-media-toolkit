package com.margelo.nitro.com.mediatoolkit

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import java.io.File
import java.io.FileInputStream
import java.io.FileNotFoundException
import java.io.InputStream
import java.net.URL

internal object UriHelper {

    private const val HTTP_TIMEOUT_MS = 60_000

    fun openInputStream(context: Context, uriString: String): InputStream? {
        return try {
            open(context, uriString)
        } catch (e: Exception) {
            e.printStackTrace()
            null
        }
    }

    /** Opens [uriString], or throws with the reason it could not be opened. */
    fun open(context: Context, uriString: String): InputStream {
        if (uriString.startsWith("http://") || uriString.startsWith("https://")) {
            return URL(uriString).openConnection().apply {
                connectTimeout = HTTP_TIMEOUT_MS
                readTimeout = HTTP_TIMEOUT_MS
            }.getInputStream()
        }
        val uri = Uri.parse(uriString)
        return when (uri.scheme) {
            "content", "android.resource" ->
                context.contentResolver.openInputStream(uri) ?: throw FileNotFoundException(uriString)
            "asset" -> context.assets.open(uri.path?.removePrefix("/") ?: throw FileNotFoundException(uriString))
            else -> openFileOrResource(context, uriString)
        }
    }

    private fun openFileOrResource(context: Context, uriString: String): InputStream {
        val raw = File(uriString.removePrefix("file://"))
        if (raw.exists()) return FileInputStream(raw)
        if (uriString.startsWith("file://")) {
            // File URIs are percent-encoded, e.g. when the path has a space.
            return FileInputStream(Uri.parse(uriString).path ?: throw FileNotFoundException(uriString))
        }
        // In release builds, require('./lut.png') resolves to a bare resource name.
        for (type in listOf("drawable", "raw")) {
            val id = context.resources.getIdentifier(uriString, type, context.packageName)
            if (id != 0) return context.resources.openRawResource(id)
        }
        return FileInputStream(raw)
    }

    fun loadBitmap(context: Context, uriString: String, options: BitmapFactory.Options? = null): Bitmap? {
        return openInputStream(context, uriString)?.use { stream ->
            BitmapFactory.decodeStream(stream, null, options)
        }
    }
}
