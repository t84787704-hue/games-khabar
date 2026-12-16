package com.gameskhabar.games_khabar

import android.app.Activity
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import com.unity3d.ads.IUnityAdsInitializationListener
import com.unity3d.ads.IUnityAdsLoadListener
import com.unity3d.ads.IUnityAdsShowListener
import com.unity3d.ads.UnityAds
import com.unity3d.services.banners.BannerErrorInfo
import com.unity3d.services.banners.BannerView
import com.unity3d.services.banners.UnityBannerSize
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.util.concurrent.ConcurrentHashMap

/**
 * Native Android Unity Ads bridge for Gamers ID (`games-khabar`).
 *
 * Exposes:
 * - MethodChannel `com.gameskhabar.games_khabar/unity_ads` for SDK init,
 *   Rewarded (`BP_Rewarded_Android`), Interstitial (`BP_Interstitial_Android`),
 *   and banner lifecycle management.
 * - PlatformView `com.gameskhabar.games_khabar/unity_banner_view` for
 *   Unity Ads Banner (`BP_Banner_Android`).
 */
class UnityAdsManager(
    private val activity: Activity,
    flutterEngine: FlutterEngine
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL_NAME = "com.gameskhabar.games_khabar/unity_ads"
        const val BANNER_VIEW_TYPE = "com.gameskhabar.games_khabar/unity_banner_view"
        const val DEFAULT_ANDROID_GAME_ID = "800535993"
        const val DEFAULT_BANNER_PLACEMENT = "BP_Banner_Android"
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
    private val activeBanners = ConcurrentHashMap<Int, UnityBannerPlatformView>()

    init {
        methodChannel.setMethodCallHandler(this)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            BANNER_VIEW_TYPE,
            UnityBannerPlatformViewFactory()
        )
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "initialize" -> {
                val gameId = (call.argument<String>("gameId") ?: DEFAULT_ANDROID_GAME_ID).trim()
                val testMode = call.argument<Boolean>("testMode") ?: false
                initializeSdk(gameId, testMode, result)
            }
            "loadAd" -> {
                val placementId = (call.argument<String>("placementId") ?: "").trim()
                if (placementId.isEmpty()) {
                    result.error("INVALID_PLACEMENT", "placementId is required", null)
                    return
                }
                loadPlacement(placementId)
                result.success(true)
            }
            "showAd" -> {
                val placementId = (call.argument<String>("placementId") ?: "").trim()
                if (placementId.isEmpty()) {
                    result.error("INVALID_PLACEMENT", "placementId is required", null)
                    return
                }
                showPlacement(placementId)
                result.success(true)
            }
            "disposeBanner" -> {
                val viewId = call.argument<Int>("viewId")
                if (viewId != null) {
                    activeBanners.remove(viewId)?.dispose()
                }
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun initializeSdk(gameId: String, testMode: Boolean, result: MethodChannel.Result) {
        if (UnityAds.isInitialized) {
            result.success(mapOf("success" to true))
            return
        }

        mainHandler.post {
            var responded = false
            try {
                UnityAds.initialize(
                    activity.applicationContext,
                    gameId,
                    testMode,
                    object : IUnityAdsInitializationListener {
                        override fun onInitializationComplete() {
                            if (responded) return
                            responded = true
                            mainHandler.post {
                                result.success(mapOf("success" to true))
                            }
                        }

                        override fun onInitializationFailed(
                            error: UnityAds.UnityAdsInitializationError?,
                            message: String?
                        ) {
                            if (responded) return
                            responded = true
                            mainHandler.post {
                                result.success(
                                    mapOf(
                                        "success" to false,
                                        "errorCode" to (error?.name ?: "INIT_FAILED"),
                                        "message" to (message ?: "Unity Ads initialization failed")
                                    )
                                )
                            }
                        }
                    }
                )
            } catch (e: Exception) {
                if (!responded) {
                    responded = true
                    result.success(
                        mapOf(
                            "success" to false,
                            "errorCode" to "EXCEPTION",
                            "message" to (e.message ?: "Unity Ads initialization exception")
                        )
                    )
                }
            }
        }
    }

    private fun loadPlacement(placementId: String) {
        mainHandler.post {
            try {
                UnityAds.load(
                    placementId,
                    object : IUnityAdsLoadListener {
                        override fun onUnityAdsAdLoaded(loadedPlacementId: String?) {
                            sendCallback(
                                "onAdLoaded",
                                mapOf("placementId" to (loadedPlacementId ?: placementId))
                            )
                        }

                        override fun onUnityAdsFailedToLoad(
                            failedPlacementId: String?,
                            error: UnityAds.UnityAdsLoadError?,
                            message: String?
                        ) {
                            sendCallback(
                                "onAdLoadFailed",
                                mapOf(
                                    "placementId" to (failedPlacementId ?: placementId),
                                    "errorCode" to (error?.name ?: "LOAD_FAILED"),
                                    "message" to (message ?: "Failed to load Unity ad")
                                )
                            )
                        }
                    }
                )
            } catch (e: Exception) {
                sendCallback(
                    "onAdLoadFailed",
                    mapOf(
                        "placementId" to placementId,
                        "errorCode" to "EXCEPTION",
                        "message" to (e.message ?: "Unity Ads load exception")
                    )
                )
            }
        }
    }

    private fun showPlacement(placementId: String) {
        mainHandler.post {
            if (activity.isFinishing || activity.isDestroyed) {
                sendCallback(
                    "onAdShowFailure",
                    mapOf(
                        "placementId" to placementId,
                        "errorCode" to "ACTIVITY_UNAVAILABLE",
                        "message" to "Activity is not available to display Unity ad"
                    )
                )
                return@post
            }

            try {
                UnityAds.show(
                    activity,
                    placementId,
                    object : IUnityAdsShowListener {
                        override fun onUnityAdsShowFailure(
                            failedPlacementId: String?,
                            error: UnityAds.UnityAdsShowError?,
                            message: String?
                        ) {
                            sendCallback(
                                "onAdShowFailure",
                                mapOf(
                                    "placementId" to (failedPlacementId ?: placementId),
                                    "errorCode" to (error?.name ?: "SHOW_FAILED"),
                                    "message" to (message ?: "Failed to display Unity ad")
                                )
                            )
                        }

                        override fun onUnityAdsShowStart(startedPlacementId: String?) {
                            sendCallback(
                                "onAdShowStart",
                                mapOf("placementId" to (startedPlacementId ?: placementId))
                            )
                        }

                        override fun onUnityAdsShowClick(clickedPlacementId: String?) {
                            sendCallback(
                                "onAdShowClick",
                                mapOf("placementId" to (clickedPlacementId ?: placementId))
                            )
                        }

                        override fun onUnityAdsShowComplete(
                            completedPlacementId: String?,
                            state: UnityAds.UnityAdsShowCompletionState?
                        ) {
                            sendCallback(
                                "onAdShowComplete",
                                mapOf(
                                    "placementId" to (completedPlacementId ?: placementId),
                                    "state" to (state?.name ?: "SKIPPED")
                                )
                            )
                        }
                    }
                )
            } catch (e: Exception) {
                sendCallback(
                    "onAdShowFailure",
                    mapOf(
                        "placementId" to placementId,
                        "errorCode" to "EXCEPTION",
                        "message" to (e.message ?: "Unity Ads show exception")
                    )
                )
            }
        }
    }

    private fun sendCallback(method: String, arguments: Map<String, Any?>) {
        mainHandler.post {
            try {
                methodChannel.invokeMethod(method, arguments)
            } catch (_: Exception) {
            }
        }
    }

    fun dispose() {
        val banners = activeBanners.values.toList()
        activeBanners.clear()
        banners.forEach { it.dispose() }
        methodChannel.setMethodCallHandler(null)
    }

    private inner class UnityBannerPlatformViewFactory :
        PlatformViewFactory(StandardMessageCodec.INSTANCE) {
        override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
            val creationParams = args as? Map<*, *>
            val placementId =
                (creationParams?.get("placementId") as? String)?.takeIf { it.isNotBlank() }
                    ?: DEFAULT_BANNER_PLACEMENT
            val width = (creationParams?.get("width") as? Number)?.toInt() ?: 320
            val height = (creationParams?.get("height") as? Number)?.toInt() ?: 50
            val bannerPlatformView = UnityBannerPlatformView(
                viewId = viewId,
                placementId = placementId,
                width = width,
                height = height
            )
            activeBanners[viewId] = bannerPlatformView
            return bannerPlatformView
        }
    }

    private inner class UnityBannerPlatformView(
        private val viewId: Int,
        private val placementId: String,
        width: Int,
        height: Int
    ) : PlatformView {

        private val container = FrameLayout(activity).apply {
            clipChildren = true
            clipToPadding = true
        }
        private var bannerView: BannerView? = null
        private var isDisposed = false

        init {
            mainHandler.post {
                if (isDisposed || activity.isFinishing || activity.isDestroyed) return@post
                try {
                    val density = activity.resources.displayMetrics.density
                    val widthPx = (width * density).toInt().coerceAtLeast(1)
                    val heightPx = (height * density).toInt().coerceAtLeast(1)
                    val banner = BannerView(activity, placementId, UnityBannerSize(width, height))
                    banner.listener = object : BannerView.Listener() {
                        override fun onBannerLoaded(bannerAdView: BannerView?) {
                            if (isDisposed) return
                            sendCallback(
                                "onBannerLoaded",
                                mapOf("viewId" to viewId, "placementId" to placementId)
                            )
                        }

                        override fun onBannerClick(bannerAdView: BannerView?) {
                            if (isDisposed) return
                            sendCallback(
                                "onBannerClicked",
                                mapOf("viewId" to viewId, "placementId" to placementId)
                            )
                        }

                        override fun onBannerFailedToLoad(
                            bannerAdView: BannerView?,
                            errorInfo: BannerErrorInfo?
                        ) {
                            if (isDisposed) return
                            sendCallback(
                                "onBannerFailed",
                                mapOf(
                                    "viewId" to viewId,
                                    "placementId" to placementId,
                                    "errorCode" to (errorInfo?.errorCode?.name ?: "BANNER_LOAD_FAILED"),
                                    "message" to (errorInfo?.errorMessage ?: "Failed to load Unity banner")
                                )
                            )
                        }

                        override fun onBannerLeftApplication(bannerAdView: BannerView?) {
                            if (isDisposed) return
                            sendCallback(
                                "onBannerLeftApplication",
                                mapOf("viewId" to viewId, "placementId" to placementId)
                            )
                        }
                    }

                    container.removeAllViews()
                    container.addView(
                        banner,
                        FrameLayout.LayoutParams(
                            widthPx,
                            heightPx,
                            Gravity.CENTER
                        )
                    )
                    bannerView = banner
                    banner.load()
                } catch (e: Exception) {
                    sendCallback(
                        "onBannerFailed",
                        mapOf(
                            "viewId" to viewId,
                            "placementId" to placementId,
                            "errorCode" to "EXCEPTION",
                            "message" to (e.message ?: "Unity banner creation failed")
                        )
                    )
                }
            }
        }

        override fun getView(): View = container

        override fun dispose() {
            if (isDisposed) return
            isDisposed = true
            activeBanners.remove(viewId)
            mainHandler.post {
                try {
                    bannerView?.listener = null
                    bannerView?.destroy()
                } catch (_: Exception) {
                }
                bannerView = null
                container.removeAllViews()
            }
        }
    }
}
