package com.gameskhabar.games_khabar

import android.Manifest
import android.content.pm.PackageManager
import android.media.MediaRecorder
import android.os.Build
import android.view.LayoutInflater
import android.widget.Button
import android.widget.ImageView
import android.widget.TextView
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.google.android.gms.ads.nativead.NativeAd
import com.google.android.gms.ads.nativead.NativeAdView
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.googlemobileads.GoogleMobileAdsPlugin
import java.io.File

class MainActivity : FlutterActivity() {
    companion object {
        private const val VOICE_CHANNEL = "com.gameskhabar.games_khabar/voice_recorder"
        private const val REQ_RECORD_AUDIO = 4409
    }

    private var mediaRecorder: MediaRecorder? = null
    private var currentOutputPath: String? = null
    private var pendingPermissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val factory = ListTileNativeAdFactory(layoutInflater)
        GoogleMobileAdsPlugin.registerNativeAdFactory(flutterEngine, "listTile", factory)
        GoogleMobileAdsPlugin.registerNativeAdFactory(flutterEngine, "list_tile_native_ad", factory)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, VOICE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasMicPermission" -> {
                        val granted = ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.RECORD_AUDIO
                        ) == PackageManager.PERMISSION_GRANTED
                        result.success(granted)
                    }
                    "requestMicPermission" -> {
                        val granted = ContextCompat.checkSelfPermission(
                            this,
                            Manifest.permission.RECORD_AUDIO
                        ) == PackageManager.PERMISSION_GRANTED
                        if (granted) {
                            result.success(true)
                        } else {
                            pendingPermissionResult?.success(false)
                            pendingPermissionResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.RECORD_AUDIO),
                                REQ_RECORD_AUDIO
                            )
                        }
                    }
                    "startRecording" -> {
                        val path = call.argument<String>("path")
                            ?: call.argument<String>("filePath")
                        val sampleRate = call.argument<Int>("sampleRate") ?: 44100
                        val bitRate = call.argument<Int>("bitRate") ?: 128000
                        val numChannels = call.argument<Int>("numChannels") ?: 1
                        if (path.isNullOrBlank()) {
                            result.error("INVALID_PATH", "Recording file path is required", null)
                        } else {
                            val normalizedPath = if (path.endsWith(".m4a", ignoreCase = true)) {
                                path
                            } else {
                                "$path.m4a"
                            }
                            val started = startNativeRecording(
                                filePath = normalizedPath,
                                sampleRate = sampleRate,
                                bitRate = bitRate,
                                numChannels = numChannels
                            )
                            if (started) {
                                result.success(true)
                            } else {
                                result.error(
                                    "RECORDER_START_FAILED",
                                    "Failed to start AAC-LC (.m4a) audio recorder",
                                    null
                                )
                            }
                        }
                    }
                    "stopRecording" -> {
                        val savedPath = stopNativeRecording(deleteFile = false)
                        result.success(savedPath)
                    }
                    "cancelRecording" -> {
                        stopNativeRecording(deleteFile = true)
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun startNativeRecording(
        filePath: String,
        sampleRate: Int = 44100,
        bitRate: Int = 128000,
        numChannels: Int = 1
    ): Boolean {
        stopNativeRecording(deleteFile = false)
        return try {
            val outFile = File(filePath)
            outFile.parentFile?.mkdirs()
            if (outFile.exists()) {
                outFile.delete()
            }

            val recorder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                MediaRecorder(this)
            } else {
                @Suppress("DEPRECATION")
                MediaRecorder()
            }

            recorder.setAudioSource(MediaRecorder.AudioSource.MIC)
            recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            recorder.setAudioChannels(numChannels)
            recorder.setAudioSamplingRate(sampleRate)
            recorder.setAudioEncodingBitRate(bitRate)
            recorder.setOutputFile(outFile.absolutePath)
            recorder.prepare()
            recorder.start()

            mediaRecorder = recorder
            currentOutputPath = outFile.absolutePath
            true
        } catch (e: Exception) {
            try {
                mediaRecorder?.release()
            } catch (_: Exception) {}
            mediaRecorder = null
            currentOutputPath = null
            false
        }
    }

    private fun stopNativeRecording(deleteFile: Boolean): String? {
        val path = currentOutputPath
        val recorder = mediaRecorder
        mediaRecorder = null
        currentOutputPath = null

        var stopSucceeded = true
        if (recorder != null) {
            try {
                recorder.stop()
            } catch (_: Exception) {
                stopSucceeded = false
            } finally {
                try {
                    recorder.reset()
                } catch (_: Exception) {}
                try {
                    recorder.release()
                } catch (_: Exception) {}
            }
        }

        if (deleteFile || !stopSucceeded) {
            if (!path.isNullOrBlank()) {
                try {
                    val f = File(path)
                    if (f.exists()) {
                        f.delete()
                    }
                } catch (_: Exception) {}
            }
            return null
        }

        if (!path.isNullOrBlank()) {
            val outFile = File(path)
            if (outFile.exists() && outFile.length() > 0L) {
                return outFile.absolutePath
            }
        }
        return null
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_RECORD_AUDIO) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
        }
    }

    override fun onDestroy() {
        stopNativeRecording(deleteFile = false)
        super.onDestroy()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        stopNativeRecording(deleteFile = false)
        GoogleMobileAdsPlugin.unregisterNativeAdFactory(flutterEngine, "listTile")
        GoogleMobileAdsPlugin.unregisterNativeAdFactory(flutterEngine, "list_tile_native_ad")
        super.cleanUpFlutterEngine(flutterEngine)
    }
}

class ListTileNativeAdFactory(private val layoutInflater: LayoutInflater) : GoogleMobileAdsPlugin.NativeAdFactory {
    override fun createNativeAd(nativeAd: NativeAd, customOptions: MutableMap<String, Any>?): NativeAdView {
        val adView = layoutInflater.inflate(R.layout.list_tile_native_ad, null) as NativeAdView

        val headlineView = adView.findViewById<TextView>(R.id.ad_headline)
        val advertiserView = adView.findViewById<TextView>(R.id.ad_advertiser)
        val bodyView = adView.findViewById<TextView>(R.id.ad_body)
        val callToActionView = adView.findViewById<Button>(R.id.ad_call_to_action)
        val iconView = adView.findViewById<ImageView>(R.id.ad_app_icon)
        val mediaView = adView.findViewById<com.google.android.gms.ads.nativead.MediaView>(R.id.ad_media)

        adView.headlineView = headlineView
        adView.advertiserView = advertiserView
        adView.bodyView = bodyView
        adView.callToActionView = callToActionView
        adView.iconView = iconView
        adView.mediaView = mediaView

        headlineView?.text = nativeAd.headline
        advertiserView?.text = nativeAd.advertiser ?: ""
        bodyView?.text = nativeAd.body ?: ""
        callToActionView?.text = nativeAd.callToAction ?: "Install"

        val icon = nativeAd.icon
        if (icon != null) {
            iconView?.setImageDrawable(icon.drawable)
        }

        val media = nativeAd.mediaContent
        if (media != null) {
            mediaView?.mediaContent = media
        }

        adView.setNativeAd(nativeAd)
        return adView
    }
}
