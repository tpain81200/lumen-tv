package com.lumentv.lumen_tv

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RadialGradient
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Shader
import android.net.Uri
import java.io.File

/**
 * Full-screen (1920x1080) backdrops for the Android TV home screen. The home
 * screen puts its text on the left half and its app tiles on the bottom third,
 * so those stay plain and dark; the channel logo sits in the right half, a
 * little above centre, over a soft glow in the logo's own colours.
 */
object TvArt {
    const val AUTHORITY = "com.lumentv.lumen_tv.tvart"

    /** Bump when the drawing changes, so the home screen (which caches by URI) reloads. */
    private const val STYLE = 1
    private const val W = 1920
    private const val H = 1080
    private const val FALLBACK = "lumen"

    /** Only names made here are ever served (see [TvArtProvider]). */
    val nameRule = Regex("^[a-z0-9]{1,40}-r[0-9]{1,4}\\.png$")

    fun dir(context: Context) = File(context.filesDir, "tvart").apply { mkdirs() }

    fun fileName(id: String) = "$id-r$STYLE.png"

    fun uriFor(id: String): String = Uri.Builder().scheme("content").authority(AUTHORITY)
        .appendPath("art").appendPath(fileName(id)).build().toString()

    fun has(context: Context, id: String) = File(dir(context), fileName(id)).isFile

    /** The Lumen TV backdrop, for channels without a (loadable) logo. */
    fun fallbackUri(context: Context): String {
        if (!has(context, FALLBACK)) {
            val logo = try {
                context.assets.open("flutter_assets/assets/images/logo.png").use { BitmapFactory.decodeStream(it) }
            } catch (e: Exception) {
                null
            }
            save(context, FALLBACK, draw(logo, brand = true))
        }
        return uriFor(FALLBACK)
    }

    /** Draws and saves the backdrop for [id]. False if [logoBytes] isn't an image. */
    fun make(context: Context, id: String, logoBytes: ByteArray): Boolean {
        val logo = decode(logoBytes) ?: return false
        save(context, id, draw(logo, brand = false))
        return true
    }

    /** Deletes backdrops no programme uses any more. */
    fun prune(context: Context, keep: Set<String>) {
        val names = keep.map { fileName(it) }.toSet() + fileName(FALLBACK)
        dir(context).listFiles()?.forEach { if (it.name !in names) it.delete() }
    }

    private fun decode(bytes: ByteArray): Bitmap? {
        if (bytes.isEmpty() || bytes.size > 4_000_000) return null
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        var sample = 1
        while (bounds.outWidth / (sample * 2) >= 1024 || bounds.outHeight / (sample * 2) >= 1024) sample *= 2
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
    }

    private fun save(context: Context, id: String, bmp: Bitmap) {
        val dir = dir(context)
        val tmp = File(dir, ".tmp-${fileName(id)}")
        tmp.outputStream().use { bmp.compress(Bitmap.CompressFormat.PNG, 100, it) }
        bmp.recycle()
        if (!tmp.renameTo(File(dir, fileName(id)))) tmp.delete()
    }

    private data class Look(val color: Int, val dark: Boolean)

    /** The logo's most colourful shade, and whether the logo is mostly dark. */
    private fun look(logo: Bitmap): Look {
        val small = Bitmap.createScaledBitmap(logo, 32, 32, true)
        var r = 0.0
        var g = 0.0
        var b = 0.0
        var weight = 0.0
        var lum = 0.0
        var count = 0
        val hsv = FloatArray(3)
        for (y in 0 until 32) for (x in 0 until 32) {
            val p = small.getPixel(x, y)
            if (Color.alpha(p) < 128) continue
            Color.colorToHSV(p, hsv)
            lum += (0.2126 * Color.red(p) + 0.7152 * Color.green(p) + 0.0722 * Color.blue(p)) / 255
            count++
            val w = (hsv[1] * hsv[2]).toDouble() + 0.02
            r += Color.red(p) * w
            g += Color.green(p) * w
            b += Color.blue(p) * w
            weight += w
        }
        if (small != logo) small.recycle()
        if (count == 0 || weight == 0.0) return Look(Color.rgb(70, 90, 140), false)
        val c = Color.rgb((r / weight).toInt(), (g / weight).toInt(), (b / weight).toInt())
        Color.colorToHSV(c, hsv)
        // Keep the glow rich but never garish or near-black.
        hsv[1] = hsv[1].coerceIn(0.25f, 0.85f)
        hsv[2] = hsv[2].coerceIn(0.55f, 0.9f)
        return Look(Color.HSVToColor(hsv), lum / count < 0.22)
    }

    private fun draw(logo: Bitmap?, brand: Boolean): Bitmap {
        val out = Bitmap.createBitmap(W, H, Bitmap.Config.ARGB_8888)
        val c = Canvas(out)
        c.drawColor(Color.rgb(8, 10, 16))
        val look = if (logo != null && !brand) look(logo) else Look(Color.rgb(86, 120, 255), false)
        val cx = W * 0.72f
        val cy = H * 0.40f
        val glow = Paint(Paint.ANTI_ALIAS_FLAG)
        glow.shader = RadialGradient(cx, cy, W * 0.42f,
            intArrayOf(withAlpha(look.color, 150), withAlpha(look.color, 55), Color.TRANSPARENT),
            floatArrayOf(0f, 0.45f, 1f), Shader.TileMode.CLAMP)
        c.drawRect(0f, 0f, W.toFloat(), H.toFloat(), glow)
        // A second, cooler wash so the colour doesn't look flat.
        val hsv = FloatArray(3)
        Color.colorToHSV(look.color, hsv)
        hsv[0] = (hsv[0] + 35f) % 360f
        glow.shader = RadialGradient(W * 0.95f, H * 0.05f, W * 0.35f,
            intArrayOf(withAlpha(Color.HSVToColor(hsv), 70), Color.TRANSPARENT), null, Shader.TileMode.CLAMP)
        c.drawRect(0f, 0f, W.toFloat(), H.toFloat(), glow)
        // Keep the left half and the bottom third plain and dark for the home screen's text and tiles.
        val shade = Paint()
        val base = Color.rgb(8, 10, 16)
        shade.shader = LinearGradient(0f, 0f, W * 0.62f, 0f,
            intArrayOf(base, base, Color.TRANSPARENT), floatArrayOf(0f, 0.72f, 1f), Shader.TileMode.CLAMP)
        c.drawRect(0f, 0f, W.toFloat(), H.toFloat(), shade)
        shade.shader = LinearGradient(0f, H * 0.56f, 0f, H.toFloat(),
            intArrayOf(Color.TRANSPARENT, base, base), floatArrayOf(0f, 0.3f, 1f), Shader.TileMode.CLAMP)
        c.drawRect(0f, H * 0.56f, W.toFloat(), H.toFloat(), shade)

        if (logo != null) {
            val box = if (brand) RectF(cx - 210f, cy - 210f, cx + 210f, cy + 210f)
            else RectF(cx - 290f, cy - 170f, cx + 290f, cy + 170f)
            val scale = minOf(box.width() / logo.width, box.height() / logo.height)
            val w = logo.width * scale
            val h = logo.height * scale
            val dst = RectF(cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2)
            if (look.dark) {
                // Dark logos vanish on a dark background: give them a soft light card.
                val card = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.argb(225, 240, 242, 248) }
                val pad = 48f
                c.drawRoundRect(RectF(dst.left - pad, dst.top - pad, dst.right + pad, dst.bottom + pad), 36f, 36f, card)
            }
            val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
            if (brand) paint.alpha = 235
            c.drawBitmap(logo, Rect(0, 0, logo.width, logo.height), dst, paint)
            logo.recycle()
        }
        return out
    }

    private fun withAlpha(color: Int, alpha: Int) = Color.argb(alpha, Color.red(color), Color.green(color), Color.blue(color))
}
