package com.lumentv.lumen_tv

import android.content.ContentProvider
import android.content.ContentValues
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import java.io.File
import java.io.FileNotFoundException

/**
 * Serves the home-screen backdrops made by [TvArt] as content://…/art/<name>.png,
 * read-only. The home screen has no internet access, so it can't load http
 * URLs. Only files in the backdrop folder whose names match [TvArt.nameRule]
 * are served; anything else (other paths, "..", write modes) is refused.
 */
class TvArtProvider : ContentProvider() {
    override fun onCreate() = true

    private fun fileFor(uri: Uri): File {
        val ctx = context ?: throw FileNotFoundException()
        val segs = uri.pathSegments
        if (uri.authority != TvArt.AUTHORITY || segs.size != 2 || segs[0] != "art") throw FileNotFoundException()
        val name = segs[1]
        if (!TvArt.nameRule.matches(name)) throw FileNotFoundException()
        val dir = TvArt.dir(ctx).canonicalFile
        val file = File(dir, name).canonicalFile
        if (file.parentFile != dir || !file.isFile) throw FileNotFoundException()
        return file
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw SecurityException("read-only")
        return ParcelFileDescriptor.open(fileFor(uri), ParcelFileDescriptor.MODE_READ_ONLY)
    }

    override fun getType(uri: Uri): String? = try {
        fileFor(uri)
        "image/png"
    } catch (e: Exception) {
        null
    }

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?,
                       selectionArgs: Array<out String>?, sortOrder: String?): Cursor? {
        val file = try {
            fileFor(uri)
        } catch (e: Exception) {
            return null
        }
        val cols = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        return MatrixCursor(cols, 1).apply { addRow(arrayOf<Any>(file.name, file.length())) }
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException()
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?) = 0
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?) = 0
}
