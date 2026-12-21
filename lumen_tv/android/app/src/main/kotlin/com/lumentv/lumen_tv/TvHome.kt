package com.lumentv.lumen_tv

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.text.format.DateFormat
import android.util.Log
import androidx.tvprovider.media.tv.ChannelLogoUtils
import androidx.tvprovider.media.tv.TvContractCompat
import androidx.tvprovider.media.tv.TvContractCompat.Channels
import androidx.tvprovider.media.tv.TvContractCompat.PreviewPrograms
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.Date
import java.util.concurrent.TimeUnit

/** One favourite as the app hands it over: no stream URL or login, only what the home screen shows. */
data class TvFavourite(val key: String, val name: String, val art: String?, val progs: List<TvProg>)

data class TvProg(val title: String, val desc: String, val start: Long, val end: Long)

/** A home-screen row: [values] are the published columns compared for changes. */
data class TvRow(val id: Long, val key: String, val values: Map<String, Any?>)

/** What to write to bring the home screen's rows in line with the favourites. */
data class TvPlan(val deleteIds: List<Long>, val updates: List<Pair<Long, Map<String, Any?>>>,
                  val inserts: List<Map<String, Any?>>) {
    val isEmpty get() = deleteIds.isEmpty() && updates.isEmpty() && inserts.isEmpty()
}

/**
 * Publishes the user's favourite channels to Android TV's TvProvider as one
 * preview channel, "Favorite channels", which the home screen shows above the
 * Live TV tile. Everything here is best effort: any failure is logged
 * (without channel data) and ignored.
 */
object TvHome {
    private const val TAG = "LumenTvHome"
    const val ACTION_PLAY = "com.lumentv.lumen_tv.PLAY_CHANNEL"
    const val SCHEME = "lumentv"
    const val MAX = 12
    private const val CHANNEL_INTERNAL_ID = "lumen-favorites"
    private const val WORK = "lumen-tvhome-refresh"
    val keyRule = Regex("^[0-9a-f]{16}$")

    private val lock = Any()

    fun supported(context: Context): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
        context.packageManager.resolveContentProvider(TvContractCompat.AUTHORITY, 0) != null

    // ------------------------------------------------------------------ state

    private fun stateFile(context: Context) = File(context.filesDir, "tvhome.json")

    fun parse(json: String): List<TvFavourite> {
        val arr = JSONArray(json)
        val out = ArrayList<TvFavourite>()
        val seen = HashSet<String>()
        for (i in 0 until arr.length()) {
            val o = arr.getJSONObject(i)
            val key = o.optString("key")
            if (!keyRule.matches(key) || !seen.add(key)) continue
            val progs = ArrayList<TvProg>()
            val pa = o.optJSONArray("progs") ?: JSONArray()
            for (j in 0 until pa.length()) {
                val p = pa.getJSONObject(j)
                progs.add(TvProg(p.optString("t").take(200), p.optString("d").take(600), p.optLong("s"), p.optLong("e")))
            }
            val art = o.optString("art").takeIf { it.isNotEmpty() && TvArt.nameRule.matches(TvArt.fileName(it)) }
            out.add(TvFavourite(key, o.optString("name").take(120), art, progs))
            if (out.size == MAX) break
        }
        return out
    }

    private fun toJson(favs: List<TvFavourite>): String = JSONArray().apply {
        for (f in favs) put(JSONObject().apply {
            put("key", f.key)
            put("name", f.name)
            if (f.art != null) put("art", f.art)
            put("progs", JSONArray().apply {
                for (p in f.progs) put(JSONObject().put("t", p.title).put("d", p.desc).put("s", p.start).put("e", p.end))
            })
        })
    }.toString()

    /** Saves the favourites (so the background refresh can keep "on now" current) and publishes them. */
    fun publish(context: Context, favs: List<TvFavourite>) {
        synchronized(lock) {
            try {
                val file = stateFile(context)
                val json = toJson(favs)
                if (!file.isFile || file.readText() != json) {
                    val tmp = File(file.path + ".tmp")
                    tmp.writeText(json)
                    tmp.renameTo(file)
                }
                apply(context, favs)
                TvArt.prune(context, favs.mapNotNull { it.art }.toSet())
                schedule(context, favs.isNotEmpty())
            } catch (e: Throwable) {
                Log.w(TAG, "publish failed: ${e.javaClass.simpleName}")
            }
        }
    }

    /** Background refresh: recompute "on now" from the saved guide. No network. */
    fun refresh(context: Context) {
        synchronized(lock) {
            try {
                val file = stateFile(context)
                val favs = if (file.isFile) parse(file.readText()) else emptyList()
                apply(context, favs)
            } catch (e: Throwable) {
                Log.w(TAG, "refresh failed: ${e.javaClass.simpleName}")
            }
        }
    }

    private fun schedule(context: Context, on: Boolean) {
        try {
            val wm = WorkManager.getInstance(context)
            if (on) {
                wm.enqueueUniquePeriodicWork(WORK, ExistingPeriodicWorkPolicy.KEEP,
                    PeriodicWorkRequestBuilder<TvHomeWorker>(30, TimeUnit.MINUTES).build())
            } else {
                wm.cancelUniqueWork(WORK)
            }
        } catch (e: Throwable) {
            Log.w(TAG, "schedule failed: ${e.javaClass.simpleName}")
        }
    }

    // ------------------------------------------------------------------ rows

    fun intentUri(context: Context, key: String): String =
        Intent(context, MainActivity::class.java)
            .setAction(ACTION_PLAY)
            .setData(Uri.parse("$SCHEME://channel/$key"))
            .toUri(Intent.URI_INTENT_SCHEME)

    /** The channel id in a home-screen intent, if it is one of ours and well formed. */
    fun keyFrom(intent: Intent?): String? {
        if (intent?.action != ACTION_PLAY) return null
        val data = intent.data ?: return null
        if (data.scheme != SCHEME || data.host != "channel") return null
        val key = data.pathSegments.singleOrNull() ?: return null
        return key.takeIf { keyRule.matches(it) }
    }

    /** "Grease · until 7:00 PM", following the device's 12/24-hour setting. */
    fun nowLine(title: String, end: Long, format: java.text.DateFormat): String =
        "$title · until ${format.format(Date(end))}"

    fun rowValues(context: Context, favs: List<TvFavourite>, now: Long, timeFormat: java.text.DateFormat,
                  fallbackArt: () -> String): List<Pair<String, Map<String, Any?>>> =
        favs.mapIndexed { i, f ->
            val on = f.progs.firstOrNull { now >= it.start && now < it.end && it.title.isNotBlank() }
            f.key to linkedMapOf<String, Any?>(
                PreviewPrograms.COLUMN_TYPE to PreviewPrograms.TYPE_CHANNEL,
                PreviewPrograms.COLUMN_TITLE to f.name,
                PreviewPrograms.COLUMN_EPISODE_TITLE to on?.let { nowLine(it.title.trim(), it.end, timeFormat) },
                PreviewPrograms.COLUMN_SHORT_DESCRIPTION to on?.desc?.trim()?.takeIf { it.isNotEmpty() },
                PreviewPrograms.COLUMN_POSTER_ART_URI to (f.art?.let { TvArt.uriFor(it) } ?: fallbackArt()),
                PreviewPrograms.COLUMN_POSTER_ART_ASPECT_RATIO to PreviewPrograms.ASPECT_RATIO_16_9,
                PreviewPrograms.COLUMN_INTENT_URI to intentUri(context, f.key),
                PreviewPrograms.COLUMN_INTERNAL_PROVIDER_ID to f.key,
                // Highest first: the home screen keeps the order rows were added in, but weight says the same.
                PreviewPrograms.COLUMN_WEIGHT to favs.size - i,
            )
        }

    /**
     * Same channels in the same order: update only rows whose fields changed.
     * Anything else (added, removed, reordered, duplicates): delete and
     * re-add every row, in order, because the home screen doesn't sort.
     */
    fun plan(existing: List<TvRow>, desired: List<Pair<String, Map<String, Any?>>>): TvPlan {
        if (existing.map { it.key } == desired.map { it.first }) {
            val updates = existing.zip(desired).mapNotNull { (row, want) ->
                if (same(row.values, want.second)) null else row.id to want.second
            }
            return TvPlan(emptyList(), updates, emptyList())
        }
        return TvPlan(existing.map { it.id }, emptyList(), desired.map { it.second })
    }

    private fun same(have: Map<String, Any?>, want: Map<String, Any?>) =
        want.all { (k, v) -> have[k]?.toString() == v?.toString() }

    private fun apply(context: Context, favs: List<TvFavourite>) {
        if (!supported(context)) return
        val cr = context.contentResolver
        val channelId = channel(context, create = favs.isNotEmpty()) ?: return
        val programsUri = TvContractCompat.buildPreviewProgramsUriForChannel(channelId)
        val cols = arrayOf(PreviewPrograms._ID, PreviewPrograms.COLUMN_INTERNAL_PROVIDER_ID,
            PreviewPrograms.COLUMN_TYPE, PreviewPrograms.COLUMN_TITLE, PreviewPrograms.COLUMN_EPISODE_TITLE,
            PreviewPrograms.COLUMN_SHORT_DESCRIPTION, PreviewPrograms.COLUMN_POSTER_ART_URI,
            PreviewPrograms.COLUMN_POSTER_ART_ASPECT_RATIO, PreviewPrograms.COLUMN_INTENT_URI,
            PreviewPrograms.COLUMN_WEIGHT)
        val existing = ArrayList<TvRow>()
        cr.query(programsUri, cols, null, null, "${PreviewPrograms._ID} ASC")?.use { c ->
            while (c.moveToNext()) {
                val values = HashMap<String, Any?>()
                for (i in 1 until cols.size) values[cols[i]] = if (c.isNull(i)) null else c.getString(i)
                existing.add(TvRow(c.getLong(0), c.getString(1) ?: "", values))
            }
        }
        var fallback: String? = null
        val desired = rowValues(context, favs, System.currentTimeMillis(), DateFormat.getTimeFormat(context)) {
            fallback ?: TvArt.fallbackUri(context).also { fallback = it }
        }
        val p = plan(existing, desired)
        if (p.isEmpty) return
        for (id in p.deleteIds) cr.delete(TvContractCompat.buildPreviewProgramUri(id), null, null)
        for ((id, v) in p.updates) cr.update(TvContractCompat.buildPreviewProgramUri(id), contentValues(v, channelId), null, null)
        for (v in p.inserts) cr.insert(PreviewPrograms.CONTENT_URI, contentValues(v, channelId))
        Log.i(TAG, "home screen: ${favs.size} favourites (${p.inserts.size} added, ${p.updates.size} updated, ${p.deleteIds.size} removed)")
    }

    private fun contentValues(v: Map<String, Any?>, channelId: Long) = ContentValues().apply {
        put(PreviewPrograms.COLUMN_CHANNEL_ID, channelId)
        for ((k, value) in v) when (value) {
            null -> putNull(k)
            is Int -> put(k, value)
            is Long -> put(k, value)
            else -> put(k, value.toString())
        }
    }

    /** Our one preview channel: the saved id if it still exists, else one found by its internal id, else a new one. */
    private fun channel(context: Context, create: Boolean): Long? {
        val prefs = context.getSharedPreferences("tvhome", Context.MODE_PRIVATE)
        val cr = context.contentResolver
        val ours = ArrayList<Long>()
        cr.query(Channels.CONTENT_URI, arrayOf(Channels._ID, Channels.COLUMN_INTERNAL_PROVIDER_ID, Channels.COLUMN_TYPE),
            null, null, "${Channels._ID} ASC")?.use { c ->
            while (c.moveToNext()) {
                if (c.getString(1) == CHANNEL_INTERNAL_ID && c.getString(2) == Channels.TYPE_PREVIEW) ours.add(c.getLong(0))
            }
        }
        val saved = prefs.getLong("channelId", -1)
        val keep = if (saved in ours) saved else ours.firstOrNull()
        // Never more than one: remove any extra copies.
        for (id in ours) if (id != keep) cr.delete(TvContractCompat.buildChannelUri(id), null, null)
        if (keep != null) {
            if (keep != saved) prefs.edit().putLong("channelId", keep).apply()
            return keep
        }
        if (!create) return null
        val launch = context.packageManager.getLeanbackLaunchIntentForPackage(context.packageName)
            ?: context.packageManager.getLaunchIntentForPackage(context.packageName)
        val values = ContentValues().apply {
            put(Channels.COLUMN_TYPE, Channels.TYPE_PREVIEW)
            put(Channels.COLUMN_DISPLAY_NAME, "Favorite channels")
            put(Channels.COLUMN_INTERNAL_PROVIDER_ID, CHANNEL_INTERNAL_ID)
            if (launch != null) put(Channels.COLUMN_APP_LINK_INTENT_URI, launch.toUri(Intent.URI_INTENT_SCHEME))
        }
        val uri = cr.insert(Channels.CONTENT_URI, values) ?: return null
        val id = ContentUris.parseId(uri)
        prefs.edit().putLong("channelId", id).apply()
        try {
            BitmapFactory.decodeResource(context.resources, R.mipmap.ic_launcher)?.let {
                ChannelLogoUtils.storeChannelLogo(context, id, it)
            }
        } catch (e: Throwable) {
        }
        try {
            TvContractCompat.requestChannelBrowsable(context, id)
        } catch (e: Throwable) {
        }
        return id
    }
}

/** About every 30 minutes: keeps "on now" current while the app is closed. */
class TvHomeWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    override fun doWork(): Result {
        TvHome.refresh(applicationContext)
        return Result.success()
    }
}
