package com.ownscan.scanner_app

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.Settings
import android.view.Surface
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Hosts the one platform call ToraScan needs: where shared storage is, and
 * whether this app may write a real folder there.
 */
class MainActivity : FlutterActivity() {
    private val channelName = "torascan/storage"

    /** Refresh rate this window asked for, or 0 when the system default stands. */
    private var targetRate = 0f

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestFastestDisplayMode()
    }

    override fun onResume() {
        super.onResume()
        // The system drops a window's mode preference when the app goes to the
        // background, so it has to be asked for again on every return.
        requestFastestDisplayMode()
    }

    /**
     * Flutter draws at whatever rate the window's surface is given, and Android
     * hands a new window 60 Hz even on a 120/144 Hz panel. Asking for the
     * fastest mode at the current resolution lifts the cap for as long as the
     * app is on screen; the system still overrides this in power saver.
     */
    private fun requestFastestDisplayMode() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return
        }
        try {
            val current = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                display
            } else {
                @Suppress("DEPRECATION")
                windowManager.defaultDisplay
            } ?: return

            val mode = current.mode ?: return
            val sameSize = current.supportedModes.filter {
                it.physicalWidth == mode.physicalWidth &&
                    it.physicalHeight == mode.physicalHeight
            }
            if (sameSize.isEmpty()) {
                return
            }

            // The phone's own "peak refresh rate" setting wins: asking for a mode
            // above it gets the request thrown away and the window left at 60 Hz.
            val peak = try {
                Settings.System.getFloat(
                    contentResolver,
                    "peak_refresh_rate",
                    0f
                )
            } catch (e: Exception) {
                0f
            }
            val allowed = if (peak > 0f) {
                sameSize.filter { it.refreshRate <= peak + 0.5f }
            } else {
                emptyList()
            }
            val fastest = (if (allowed.isEmpty()) sameSize else allowed)
                .maxByOrNull { it.refreshRate } ?: return

            targetRate = fastest.refreshRate
            val attributes = window.attributes
            if (attributes.preferredDisplayModeId != fastest.modeId) {
                attributes.preferredDisplayModeId = fastest.modeId
                window.attributes = attributes
            }

            // Android 14+ hands the choice to adaptive refresh: the window's
            // preferred mode is only a hint, and the rate actually follows a
            // frame-rate vote from the app's own surface. Flutter does not cast
            // one, so the app votes for itself.
            voteSurfaceFrameRate(attemptsLeft = 20)
        } catch (e: Exception) {
            // Leave the system default alone rather than crash over a frame rate.
        }
    }

    /**
     * Asks the Flutter surface for [targetRate]. The surface does not exist
     * until the engine has attached its view, so this retries for a few seconds
     * and then gives up rather than looping for the life of the process.
     */
    private fun voteSurfaceFrameRate(attemptsLeft: Int) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || targetRate <= 0f) {
            return
        }
        val surfaceView = findSurfaceView(window.decorView)
        val surface = surfaceView?.holder?.surface
        if (surface == null || !surface.isValid) {
            if (attemptsLeft > 0) {
                window.decorView.postDelayed(
                    { voteSurfaceFrameRate(attemptsLeft - 1) },
                    250
                )
            }
            return
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                surface.setFrameRate(
                    targetRate,
                    Surface.FRAME_RATE_COMPATIBILITY_FIXED_SOURCE,
                    Surface.CHANGE_FRAME_RATE_ALWAYS
                )
            } else {
                @Suppress("DEPRECATION")
                surface.setFrameRate(
                    targetRate,
                    Surface.FRAME_RATE_COMPATIBILITY_FIXED_SOURCE
                )
            }
        } catch (e: Exception) {
            // A wrong frame rate is not worth crashing the scanner over.
        }
    }

    private fun findSurfaceView(view: View): SurfaceView? {
        if (view is SurfaceView) {
            return view
        }
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                val found = findSurfaceView(view.getChildAt(index))
                if (found != null) {
                    return found
                }
            }
        }
        return null
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasAllFilesAccess" -> result.success(hasAllFilesAccess())
                    "externalRoot" -> result.success(
                        Environment.getExternalStorageDirectory().absolutePath
                    )
                    "openAllFilesSettings" -> {
                        openAllFilesSettings()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /**
     * API 30+ gates writes outside the app sandbox behind "All files access".
     * Older releases use the install-time WRITE_EXTERNAL_STORAGE permission.
     */
    private fun hasAllFilesAccess(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            true
        }

    private fun openAllFilesSettings() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            return
        }
        val appSpecific = Intent(
            Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
            Uri.parse("package:$packageName")
        )
        try {
            startActivity(appSpecific)
        } catch (e: Exception) {
            // Some OEM builds only expose the list screen.
            startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
        }
    }
}
