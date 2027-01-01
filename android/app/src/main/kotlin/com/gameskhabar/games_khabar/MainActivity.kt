package com.gameskhabar.games_khabar

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.Build
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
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
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlin.math.PI
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.roundToInt
import kotlin.math.sin

class MainActivity : FlutterActivity() {
    companion object {
        private const val VOICE_CHANNEL = "com.gameskhabar.games_khabar/voice_recorder"
        private const val IMAGE_COMPRESSOR_CHANNEL = "com.gameskhabar.games_khabar/image_compressor"
        private const val SOUND_EFFECTS_CHANNEL = "com.gameskhabar.games_khabar/sound_effects"
        private const val SECURE_DEVICE_CHANNEL = "com.gameskhabar.games_khabar/secure_device"
        private const val SECURE_DEVICE_PREFS = "gamers_id_secure_device_prefs"
        private const val SECURE_DEVICE_KEY_ALIAS = "gamers_id_device_token_aes_v1"
        private const val SECURE_DEVICE_TOKEN_ENTRY = "encrypted_install_token_v1"
        private const val REQ_RECORD_AUDIO = 4409
    }

    private var mediaRecorder: MediaRecorder? = null
    private var currentOutputPath: String? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var unityAdsManager: UnityAdsManager? = null

    override fun onNewIntent(intent: Intent) {
        setIntent(intent)
        super.onNewIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val factory = ListTileNativeAdFactory(layoutInflater)
        GoogleMobileAdsPlugin.registerNativeAdFactory(flutterEngine, "listTile", factory)
        GoogleMobileAdsPlugin.registerNativeAdFactory(flutterEngine, "list_tile_native_ad", factory)

        unityAdsManager?.dispose()
        unityAdsManager = UnityAdsManager(this, flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.gameskhabar.games_khabar/auth_config")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getDefaultWebClientId" -> {
                        try {
                            val resId = resources.getIdentifier("default_web_client_id", "string", packageName)
                            val webClientId = if (resId != 0) getString(resId).trim() else ""
                            result.success(webClientId)
                        } catch (_: Exception) {
                            result.success("")
                        }
                    }
                    "getSigningSha1" -> {
                        try {
                            result.success(getSigningCertificateSha1())
                        } catch (_: Exception) {
                            result.success("")
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, IMAGE_COMPRESSOR_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "compressImage" -> {
                        try {
                            val inputBytes = call.argument<ByteArray>("bytes")
                            val inputPath = call.argument<String>("path")
                            val maxDimension = (call.argument<Int>("maxDimension") ?: 1080).coerceIn(120, 2048)
                            val initialQuality = (call.argument<Int>("quality") ?: 78).coerceIn(40, 92)
                            val maxBytes = (call.argument<Int>("maxBytes") ?: (250 * 1024)).coerceAtLeast(40 * 1024)

                            val rawBytes: ByteArray? = when {
                                inputBytes != null && inputBytes.isNotEmpty() -> inputBytes
                                !inputPath.isNullOrBlank() -> {
                                    val f = File(inputPath)
                                    if (f.exists()) f.readBytes() else null
                                }
                                else -> null
                            }

                            if (rawBytes == null || rawBytes.isEmpty()) {
                                result.error("EMPTY_INPUT", "No image bytes or file found", null)
                                return@setMethodCallHandler
                            }

                            val compressed = compressImageNative(
                                rawBytes = rawBytes,
                                maxDimension = maxDimension,
                                initialQuality = initialQuality,
                                maxBytes = maxBytes
                            )
                            result.success(compressed)
                        } catch (e: Exception) {
                            result.error("COMPRESS_FAILED", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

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

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SOUND_EFFECTS_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "playCoinCollect" -> {
                        playCoinCollectSoundNative()
                        result.success(true)
                    }
                    "playCoinTick" -> {
                        playCoinTickSoundNative()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SECURE_DEVICE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getOrCreateDeviceToken" -> {
                        try {
                            val token = getOrCreateSecureDeviceToken()
                            val androidId = getScopedAndroidId()
                            result.success(
                                mapOf(
                                    "installToken" to token,
                                    "androidId" to androidId
                                )
                            )
                        } catch (e: Exception) {
                            result.error("SECURE_TOKEN_ERROR", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun getSigningCertificateSha1(): String {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val pkgInfo = packageManager.getPackageInfo(
                packageName,
                PackageManager.GET_SIGNING_CERTIFICATES
            )
            val signingInfo = pkgInfo.signingInfo
            if (signingInfo == null) {
                emptyArray()
            } else if (signingInfo.hasMultipleSigners()) {
                signingInfo.apkContentsSigners
            } else {
                signingInfo.signingCertificateHistory
            }
        } else {
            @Suppress("DEPRECATION")
            val pkgInfo = packageManager.getPackageInfo(
                packageName,
                PackageManager.GET_SIGNATURES
            )
            @Suppress("DEPRECATION")
            pkgInfo.signatures ?: emptyArray()
        }

        if (signatures.isEmpty()) return ""
        val md = MessageDigest.getInstance("SHA-1")
        return signatures.mapNotNull { sig ->
            try {
                val digest = md.digest(sig.toByteArray())
                digest.joinToString(":") { "%02X".format(it) }
            } catch (_: Exception) {
                null
            }
        }.distinct().joinToString(", ")
    }

    private fun getScopedAndroidId(): String {
        return try {
            val raw = Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID)
                ?.trim()
                ?: ""
            if (raw.length >= 8 && raw != "9774d56d682e549c") raw else ""
        } catch (_: Exception) {
            ""
        }
    }

    private fun getOrCreateKeyStoreAesKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = keyStore.getKey(SECURE_DEVICE_KEY_ALIAS, null) as? SecretKey
        if (existing != null) return existing

        val keyGenerator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            "AndroidKeyStore"
        )
        val spec = KeyGenParameterSpec.Builder(
            SECURE_DEVICE_KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        keyGenerator.init(spec)
        return keyGenerator.generateKey()
    }

    private fun getOrCreateSecureDeviceToken(): String {
        val prefs = getSharedPreferences(SECURE_DEVICE_PREFS, Context.MODE_PRIVATE)
        val stored = prefs.getString(SECURE_DEVICE_TOKEN_ENTRY, null)
        if (!stored.isNullOrBlank()) {
            try {
                val parts = stored.split(":")
                if (parts.size == 2) {
                    val iv = Base64.decode(parts[0], Base64.NO_WRAP)
                    val cipherText = Base64.decode(parts[1], Base64.NO_WRAP)
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    cipher.init(
                        Cipher.DECRYPT_MODE,
                        getOrCreateKeyStoreAesKey(),
                        GCMParameterSpec(128, iv)
                    )
                    val plain = String(cipher.doFinal(cipherText), Charsets.UTF_8).trim()
                    if (plain.length >= 32) {
                        return plain
                    }
                }
            } catch (_: Exception) {
                // Regenerate securely if keystore entry was invalidated
            }
        }

        val randomBytes = ByteArray(32)
        SecureRandom().nextBytes(randomBytes)
        val newToken = randomBytes.joinToString("") { "%02x".format(it) }

        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKeyStoreAesKey())
        val ivB64 = Base64.encodeToString(cipher.iv, Base64.NO_WRAP)
        val encryptedB64 = Base64.encodeToString(
            cipher.doFinal(newToken.toByteArray(Charsets.UTF_8)),
            Base64.NO_WRAP
        )
        prefs.edit().putString(SECURE_DEVICE_TOKEN_ENTRY, "$ivB64:$encryptedB64").apply()
        return newToken
    }

    private fun isAudioMutedOrUnavailable(): Boolean {
        return try {
            val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return true
            if (am.ringerMode == AudioManager.RINGER_MODE_SILENT) return true
            val mediaVol = am.getStreamVolume(AudioManager.STREAM_MUSIC)
            mediaVol <= 0
        } catch (_: Exception) {
            true
        }
    }

    private fun playCoinCollectSoundNative() {
        if (isAudioMutedOrUnavailable()) return
        Thread {
            var track: AudioTrack? = null
            try {
                val sampleRate = 44100
                // Crisp 2-tone bright arcade metallic coin chime (B5 -> E6 with shimmering harmonics)
                val durationSec = 0.34
                val totalSamples = (sampleRate * durationSec).toInt()
                val pcm = ShortArray(totalSamples)
                val splitSample = (sampleRate * 0.085).toInt()

                for (i in 0 until totalSamples) {
                    val t = i.toDouble() / sampleRate.toDouble()
                    val sampleVal: Double = if (i < splitSample) {
                        val env = exp(-t * 18.0) * (1.0 - exp(-t * 450.0))
                        val f1 = 987.77 // B5
                        (0.62 * sin(2.0 * PI * f1 * t) +
                            0.26 * sin(2.0 * PI * f1 * 2.0 * t) +
                            0.12 * sin(2.0 * PI * f1 * 3.0 * t)) * env
                    } else {
                        val t2 = (i - splitSample).toDouble() / sampleRate.toDouble()
                        val env = exp(-t2 * 11.5) * (1.0 - exp(-t2 * 500.0))
                        val f2 = 1318.51 // E6
                        val shimmer = 0.14 * sin(2.0 * PI * 2637.02 * t2) * exp(-t2 * 16.0)
                        ((0.64 * sin(2.0 * PI * f2 * t2) +
                            0.24 * sin(2.0 * PI * f2 * 2.0 * t2) +
                            0.12 * sin(2.0 * PI * f2 * 3.0 * t2)) * env) + shimmer
                    }
                    val scaled = (sampleVal * 21000.0).roundToInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt())
                    pcm[i] = scaled.toShort()
                }

                val bufferBytes = pcm.size * 2
                track = AudioTrack.Builder()
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_GAME)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build()
                    )
                    .setAudioFormat(
                        AudioFormat.Builder()
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setSampleRate(sampleRate)
                            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                            .build()
                    )
                    .setBufferSizeInBytes(bufferBytes)
                    .setTransferMode(AudioTrack.MODE_STATIC)
                    .build()

                track.write(pcm, 0, pcm.size)
                track.play()
                Thread.sleep(380)
            } catch (_: Exception) {
                // Fail silently when audio is unavailable
            } finally {
                try {
                    track?.stop()
                } catch (_: Exception) {}
                try {
                    track?.release()
                } catch (_: Exception) {}
            }
        }.start()
    }

    private fun playCoinTickSoundNative() {
        if (isAudioMutedOrUnavailable()) return
        Thread {
            var track: AudioTrack? = null
            try {
                val sampleRate = 44100
                val totalSamples = (sampleRate * 0.075).toInt()
                val pcm = ShortArray(totalSamples)
                val freq = 1760.0 // A6 crisp mini coin clink
                for (i in 0 until totalSamples) {
                    val t = i.toDouble() / sampleRate.toDouble()
                    val env = exp(-t * 42.0) * (1.0 - exp(-t * 700.0))
                    val s = (0.72 * sin(2.0 * PI * freq * t) + 0.28 * sin(2.0 * PI * freq * 2.0 * t)) * env
                    pcm[i] = (s * 14500.0).roundToInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
                }
                track = AudioTrack.Builder()
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_GAME)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build()
                    )
                    .setAudioFormat(
                        AudioFormat.Builder()
                            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                            .setSampleRate(sampleRate)
                            .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                            .build()
                    )
                    .setBufferSizeInBytes(pcm.size * 2)
                    .setTransferMode(AudioTrack.MODE_STATIC)
                    .build()

                track.write(pcm, 0, pcm.size)
                track.play()
                Thread.sleep(100)
            } catch (_: Exception) {
            } finally {
                try {
                    track?.stop()
                } catch (_: Exception) {}
                try {
                    track?.release()
                } catch (_: Exception) {}
            }
        }.start()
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

    private fun compressImageNative(
        rawBytes: ByteArray,
        maxDimension: Int,
        initialQuality: Int,
        maxBytes: Int
    ): ByteArray {
        val boundsOpts = BitmapFactory.Options().apply {
            inJustDecodeBounds = true
        }
        BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, boundsOpts)
        val srcW = boundsOpts.outWidth
        val srcH = boundsOpts.outHeight
        if (srcW <= 0 || srcH <= 0) {
            return rawBytes
        }

        var sampleSize = 1
        while ((srcW / (sampleSize * 2)) >= maxDimension && (srcH / (sampleSize * 2)) >= maxDimension) {
            sampleSize *= 2
        }

        val decodeOpts = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, decodeOpts)
            ?: return rawBytes

        val longest = max(decoded.width, decoded.height)
        val targetBitmap = if (longest > maxDimension) {
            val scale = maxDimension.toFloat() / longest.toFloat()
            val targetW = (decoded.width * scale).roundToInt().coerceAtLeast(1)
            val targetH = (decoded.height * scale).roundToInt().coerceAtLeast(1)
            val scaled = Bitmap.createScaledBitmap(decoded, targetW, targetH, true)
            if (scaled != decoded) {
                decoded.recycle()
            }
            scaled
        } else {
            decoded
        }

        try {
            var currentQuality = initialQuality
            var outBytes: ByteArray
            do {
                val out = ByteArrayOutputStream()
                targetBitmap.compress(Bitmap.CompressFormat.JPEG, currentQuality, out)
                outBytes = out.toByteArray()
                currentQuality -= 10
            } while (outBytes.size > maxBytes && currentQuality >= 50)
            return outBytes
        } finally {
            if (!targetBitmap.isRecycled) {
                targetBitmap.recycle()
            }
        }
    }

    override fun onDestroy() {
        stopNativeRecording(deleteFile = false)
        unityAdsManager?.dispose()
        unityAdsManager = null
        super.onDestroy()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        stopNativeRecording(deleteFile = false)
        unityAdsManager?.dispose()
        unityAdsManager = null
        GoogleMobileAdsPlugin.unregisterNativeAdFactory(flutterEngine, "listTile")
        GoogleMobileAdsPlugin.unregisterNativeAdFactory(flutterEngine, "list_tile_native_ad")
        super.cleanUpFlutterEngine(flutterEngine)
    }
}

class ListTileNativeAdFactory(private val layoutInflater: LayoutInflater) : GoogleMobileAdsPlugin.NativeAdFactory {
    override fun createNativeAd(nativeAd: NativeAd, customOptions: MutableMap<String, Any>?): NativeAdView {
        val adView = layoutInflater.inflate(R.layout.list_tile_native_ad, null) as NativeAdView
        adView.layoutParams = ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT
        )
        val isDark = (customOptions?.get("isDark") as? Boolean) ?: true

        val bgColor = if (isDark) Color.parseColor("#18191A") else Color.parseColor("#FFFFFF")
        val primaryText = if (isDark) Color.parseColor("#F1F5F9") else Color.parseColor("#111827")
        val secondaryText = if (isDark) Color.parseColor("#94A3B8") else Color.parseColor("#65676B")
        val bodyText = if (isDark) Color.parseColor("#CBD5E1") else Color.parseColor("#374151")
        val accentBlue = Color.parseColor("#1877F2")

        adView.setBackgroundColor(bgColor)

        val headlineView = adView.findViewById<TextView>(R.id.ad_headline)
        val advertiserView = adView.findViewById<TextView>(R.id.ad_advertiser)
        val badgeView = adView.findViewById<TextView>(R.id.ad_attribution_badge)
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

        headlineView?.setTextColor(primaryText)
        headlineView?.text = nativeAd.headline ?: ""

        advertiserView?.setTextColor(secondaryText)
        val advertiserText = nativeAd.advertiser?.takeIf { it.isNotBlank() } ?: "Sponsored"
        advertiserView?.text = advertiserText

        badgeView?.let { badge ->
            val badgeBg = GradientDrawable().apply {
                cornerRadius = 8f
                setColor(if (isDark) Color.parseColor("#2A1877F2") else Color.parseColor("#1A1877F2"))
            }
            badge.background = badgeBg
            badge.setTextColor(accentBlue)
        }

        val body = nativeAd.body
        if (body.isNullOrBlank()) {
            bodyView?.visibility = View.GONE
        } else {
            bodyView?.visibility = View.VISIBLE
            bodyView?.setTextColor(bodyText)
            bodyView?.text = body
        }

        val cta = nativeAd.callToAction
        if (cta.isNullOrBlank()) {
            callToActionView?.visibility = View.GONE
        } else {
            callToActionView?.visibility = View.VISIBLE
            callToActionView?.text = cta
            callToActionView?.setTextColor(Color.WHITE)
            val ctaBg = GradientDrawable().apply {
                cornerRadius = 18f
                setColor(accentBlue)
            }
            callToActionView?.background = ctaBg
        }

        val icon = nativeAd.icon
        if (icon != null && icon.drawable != null) {
            iconView?.visibility = View.VISIBLE
            iconView?.setImageDrawable(icon.drawable)
        } else {
            iconView?.visibility = View.GONE
        }

        val media = nativeAd.mediaContent
        if (media != null) {
            mediaView?.visibility = View.VISIBLE
            mediaView?.setImageScaleType(ImageView.ScaleType.CENTER_CROP)
            mediaView?.mediaContent = media
        } else {
            mediaView?.visibility = View.GONE
        }

        adView.setNativeAd(nativeAd)
        return adView
    }
}
