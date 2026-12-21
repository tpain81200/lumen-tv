package com.lumentv.lumen_tv

import android.app.PictureInPictureParams
import android.app.UiModeManager
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Rational
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null

    /** Something is playing on a phone: leaving the app shrinks it to a floating window. */
    private var pipReady = false

    /** Home-screen favourites (see [TvHome]); work runs off the main thread. */
    private var tvHome: MethodChannel? = null
    private val tvWork = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    /** A channel the home screen asked to open, until the Flutter side takes it. */
    private var pendingChannel: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Before super: configureFlutterEngine runs inside it.
        // Not again when the activity is only being recreated.
        if (savedInstanceState == null) pendingChannel = TvHome.keyFrom(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val key = TvHome.keyFrom(intent) ?: return
        pendingChannel = key
        tvHome?.invokeMethod("open", key, object : MethodChannel.Result {
            override fun success(result: Any?) {
                if (pendingChannel == key) pendingChannel = null
            }
            override fun error(code: String, message: String?, details: Any?) {}
            override fun notImplemented() {}
        })
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        tvWork.execute {
            val value = try {
                work()
            } catch (e: Throwable) {
                null
            }
            main.post { result.success(value) }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lumen_tv/device").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    // TV (remote, landscape) or phone/tablet.
                    "isTv" -> result.success(isTv())
                    "setPipReady" -> {
                        pipReady = call.arguments as? Boolean ?: false
                        updatePipParams()
                        result.success(null)
                    }
                    "enterPip" -> result.success(enterPip())
                    else -> result.notImplemented()
                }
            }
        }
        tvHome = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lumen_tv/tvhome").also {
            it.setMethodCallHandler { call, result ->
                val ctx = applicationContext
                when (call.method) {
                    "supported" -> background(result) { TvHome.supported(ctx) }
                    // Cold start from the home screen: the channel to play, once.
                    "takeLaunch" -> result.success(pendingChannel.also { pendingChannel = null })
                    "missingArt" -> {
                        val ids = (call.arguments as? List<*>)?.filterIsInstance<String>() ?: emptyList()
                        background(result) { ids.filter { !TvArt.has(ctx, it) } }
                    }
                    "makeArt" -> {
                        val id = call.argument<String>("id")
                        val bytes = call.argument<ByteArray>("bytes")
                        background(result) {
                            id != null && bytes != null && TvArt.nameRule.matches(TvArt.fileName(id)) &&
                                TvArt.make(ctx, id, bytes)
                        }
                    }
                    "publish" -> {
                        val json = call.arguments as? String ?: "[]"
                        background(result) { TvHome.publish(ctx, TvHome.parse(json)); true }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun isTv(): Boolean {
        val ui = getSystemService(UI_MODE_SERVICE) as UiModeManager
        return ui.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
            packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
    }

    private fun pipSupported(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun pipParams(): PictureInPictureParams {
        val b = PictureInPictureParams.Builder().setAspectRatio(Rational(16, 9))
        // Android 12+: the home gesture slides straight into the floating window.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            b.setAutoEnterEnabled(pipReady).setSeamlessResizeEnabled(true)
        }
        return b.build()
    }

    private fun updatePipParams() {
        if (pipSupported()) setPictureInPictureParams(pipParams())
    }

    private fun enterPip(): Boolean {
        if (!pipSupported() || isTv()) return false
        return try {
            enterPictureInPictureMode(pipParams())
        } catch (e: IllegalStateException) {
            false
        }
    }

    // Older Android: Home while something plays opens the floating window.
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (pipReady && Build.VERSION.SDK_INT < Build.VERSION_CODES.S) enterPip()
    }

    override fun onPictureInPictureModeChanged(isInPictureInPictureMode: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        channel?.invokeMethod("pip", isInPictureInPictureMode)
    }
}
