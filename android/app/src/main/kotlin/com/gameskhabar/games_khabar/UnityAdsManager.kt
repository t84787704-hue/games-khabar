package com.gameskhabar.games_khabar

import android.app.Activity
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import com.unity3d.ads.IUnityAdsInitializationListener
import com.unity3d.ads.IUnityAdsLoadListener
import com.unity3d.ads.IUnityAdsShowListener
import com.unity3d.ads.UnityAds
import com.unity3d.ads.UnityAdsShowOptions
import com.unity3d.services.banners.BannerErrorInfo
import com.unity3d.services.banners.BannerView
import com.unity3d.services.banners.UnityBannerSize
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.util.ArrayDeque
import java.util.concurrent.ConcurrentHashMap

/**
 * Native Android Unity Ads bridge for Gamers ID (`games-khabar`).
 *
 * Exposes:
 * - MethodChannel `com.gameskhabar.games_khabar/unity_ads` for SDK init,
 *   Rewarded (`BP_Rewarded_Android`), Interstitial (`BP_Interstitial_Android`),
 *   preloaded Banner pool (`BP_Banner_Android`), deterministic banner attach,
 *   and banner lifecycle management.
 * - PlatformView `com.gameskhabar.games_khabar/unity_banner_view` for
 *   reliable non-zero-height Unity Ads Banner rendering (`BP_Banner_Android`).
 */
class UnityAdsManager(
    private val activity: Activity,
    flutterEngine: FlutterEngine
) : MethodChannel.MethodCallHandler {

    companion object {
        private const val TAG = "GamersIdAds"
        const val CHANNEL_NAME = "com.gameskhabar.games_khabar/unity_ads"
        const val BANNER_VIEW_TYPE = "com.gameskhabar.games_khabar/unity_banner_view"
        const val DEFAULT_ANDROID_GAME_ID = "800535993"
        const val DEFAULT_BANNER_PLACEMENT = "BP_Banner_Android"
        private const val MAX_PRELOADED_BANNERS_PER_PLACEMENT = 3
        private const val BANNER_NO_FILL_COOLDOWN_MS = 20_000L
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
    private val activeBanners = ConcurrentHashMap<Int, UnityBannerPlatformView>()

    // Main-thread guarded preload pools & pending-init queue for zero-delay banners
    private val readyPreloadedBanners = HashMap<String, ArrayDeque<BannerView>>()
    private val loadingPreloadedBanners = HashMap<String, MutableSet<BannerView>>()
    private val bannerNoFillCooldownUntilMs = HashMap<String, Long>()
    private val pendingInitBanners = LinkedHashSet<UnityBannerPlatformView>()
    @Volatile
    private var isManagerDisposed = false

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
            "preloadBanner" -> {
                val placementId = (call.argument<String>("placementId") ?: DEFAULT_BANNER_PLACEMENT).trim()
                    .ifEmpty { DEFAULT_BANNER_PLACEMENT }
                val width = (call.argument<Number>("width")?.toInt() ?: 320).coerceAtLeast(320)
                val height = (call.argument<Number>("height")?.toInt() ?: 50).coerceAtLeast(50)
                preloadBannerInternal(placementId, width, height)
                result.success(true)
            }
            "attachBannerView" -> {
                val viewId = call.argument<Int>("viewId")
                if (viewId != null) {
                    activeBanners[viewId]?.attachAndLoad()
                }
                result.success(true)
            }
            "getPreloadedBannerCount" -> {
                val placementId = (call.argument<String>("placementId") ?: DEFAULT_BANNER_PLACEMENT).trim()
                    .ifEmpty { DEFAULT_BANNER_PLACEMENT }
                mainHandler.post {
                    val count = readyPreloadedBanners[placementId]?.size ?: 0
                    result.success(count)
                }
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
            Log.d(TAG, "[Unity] initialize already complete gameId=$gameId")
            flushPendingInitBanners(success = true)
            result.success(mapOf("success" to true))
            return
        }

        mainHandler.post {
            var responded = false
            try {
                Log.d(TAG, "[Unity] initialize start gameId=$gameId testMode=$testMode")
                UnityAds.initialize(
                    activity.applicationContext,
                    gameId,
                    testMode,
                    object : IUnityAdsInitializationListener {
                        override fun onInitializationComplete() {
                            if (responded) return
                            responded = true
                            Log.i(TAG, "[Unity] initialize complete gameId=$gameId testMode=$testMode")
                            mainHandler.post {
                                flushPendingInitBanners(success = true)
                                result.success(mapOf("success" to true))
                            }
                        }

                        override fun onInitializationFailed(
                            error: UnityAds.UnityAdsInitializationError?,
                            message: String?
                        ) {
                            if (responded) return
                            responded = true
                            val code = error?.name ?: "INIT_FAILED"
                            val msg = message ?: "Unity Ads initialization failed"
                            Log.e(TAG, "[Unity] initialize failed gameId=$gameId errorCode=$code message=$msg")
                            mainHandler.post {
                                flushPendingInitBanners(success = false, errorCode = code, message = msg)
                                result.success(
                                    mapOf(
                                        "success" to false,
                                        "errorCode" to code,
                                        "message" to msg
                                    )
                                )
                            }
                        }
                    }
                )
            } catch (e: Exception) {
                if (!responded) {
                    responded = true
                    Log.e(TAG, "[Unity] initialize exception gameId=$gameId error=${e.message}")
                    flushPendingInitBanners(
                        success = false,
                        errorCode = "EXCEPTION",
                        message = e.message ?: "Unity Ads initialization exception"
                    )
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

    private fun flushPendingInitBanners(
        success: Boolean,
        errorCode: String = "INIT_FAILED",
        message: String = "Unity Ads initialization failed"
    ) {
        val waiting = pendingInitBanners.toList()
        pendingInitBanners.clear()
        waiting.forEach { banner ->
            if (success) {
                banner.onSdkInitialized()
            } else {
                banner.onSdkInitFailed(errorCode, message)
            }
        }
    }

    private fun loadPlacement(placementId: String) {
        mainHandler.post {
            if (isManagerDisposed) return@post
            if (!UnityAds.isInitialized) {
                Log.w(TAG, "[Unity] load blocked (SDK not initialized) placementId=$placementId")
                sendCallback(
                    "onAdLoadFailed",
                    mapOf(
                        "placementId" to placementId,
                        "errorCode" to "NOT_INITIALIZED",
                        "message" to "Unity Ads SDK is not initialized"
                    )
                )
                return@post
            }
            try {
                Log.d(TAG, "[Unity] load start placementId=$placementId")
                UnityAds.load(
                    placementId,
                    object : IUnityAdsLoadListener {
                        override fun onUnityAdsAdLoaded(loadedPlacementId: String?) {
                            val resolvedId = loadedPlacementId ?: placementId
                            Log.i(TAG, "[Unity] load success placementId=$resolvedId")
                            sendCallback(
                                "onAdLoaded",
                                mapOf("placementId" to resolvedId)
                            )
                        }

                        override fun onUnityAdsFailedToLoad(
                            failedPlacementId: String?,
                            error: UnityAds.UnityAdsLoadError?,
                            message: String?
                        ) {
                            val resolvedId = failedPlacementId ?: placementId
                            val code = error?.name ?: "LOAD_FAILED"
                            val msg = message ?: "Failed to load Unity ad"
                            Log.w(TAG, "[Unity] load failed placementId=$resolvedId errorCode=$code message=$msg")
                            sendCallback(
                                "onAdLoadFailed",
                                mapOf(
                                    "placementId" to resolvedId,
                                    "errorCode" to code,
                                    "message" to msg
                                )
                            )
                        }
                    }
                )
            } catch (e: Exception) {
                Log.e(TAG, "[Unity] load exception placementId=$placementId error=${e.message}")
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
            if (isManagerDisposed || activity.isFinishing || activity.isDestroyed) {
                Log.w(TAG, "[Unity] show failed (activity unavailable) placementId=$placementId")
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

            if (!UnityAds.isInitialized) {
                Log.w(TAG, "[Unity] show failed (SDK not initialized) placementId=$placementId")
                sendCallback(
                    "onAdShowFailure",
                    mapOf(
                        "placementId" to placementId,
                        "errorCode" to "NOT_INITIALIZED",
                        "message" to "Unity Ads SDK is not initialized"
                    )
                )
                return@post
            }

            try {
                Log.d(TAG, "[Unity] show start placementId=$placementId")
                UnityAds.show(
                    activity,
                    placementId,
                    UnityAdsShowOptions(),
                    object : IUnityAdsShowListener {
                        override fun onUnityAdsShowFailure(
                            failedPlacementId: String?,
                            error: UnityAds.UnityAdsShowError?,
                            message: String?
                        ) {
                            val resolvedId = failedPlacementId ?: placementId
                            val code = error?.name ?: "SHOW_FAILED"
                            val msg = message ?: "Failed to display Unity ad"
                            Log.w(TAG, "[Unity] show failed placementId=$resolvedId errorCode=$code message=$msg")
                            sendCallback(
                                "onAdShowFailure",
                                mapOf(
                                    "placementId" to resolvedId,
                                    "errorCode" to code,
                                    "message" to msg
                                )
                            )
                        }

                        override fun onUnityAdsShowStart(startedPlacementId: String?) {
                            val resolvedId = startedPlacementId ?: placementId
                            Log.i(TAG, "[Unity] show started placementId=$resolvedId")
                            sendCallback(
                                "onAdShowStart",
                                mapOf("placementId" to resolvedId)
                            )
                        }

                        override fun onUnityAdsShowClick(clickedPlacementId: String?) {
                            val resolvedId = clickedPlacementId ?: placementId
                            Log.d(TAG, "[Unity] show clicked placementId=$resolvedId")
                            sendCallback(
                                "onAdShowClick",
                                mapOf("placementId" to resolvedId)
                            )
                        }

                        override fun onUnityAdsShowComplete(
                            completedPlacementId: String?,
                            state: UnityAds.UnityAdsShowCompletionState?
                        ) {
                            val resolvedId = completedPlacementId ?: placementId
                            val resolvedState = state?.name ?: "SKIPPED"
                            Log.i(TAG, "[Unity] show complete placementId=$resolvedId state=$resolvedState")
                            sendCallback(
                                "onAdShowComplete",
                                mapOf(
                                    "placementId" to resolvedId,
                                    "state" to resolvedState
                                )
                            )
                        }
                    }
                )
            } catch (e: Exception) {
                Log.e(TAG, "[Unity] show exception placementId=$placementId error=${e.message}")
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

    /**
     * Preloads a standard 320x50 Unity [BannerView] in the background so Feed
     * and bottom banner slots render immediately on screen entry.
     */
    private fun preloadBannerInternal(placementId: String, width: Int, height: Int) {
        mainHandler.post {
            if (isManagerDisposed || activity.isFinishing || activity.isDestroyed) return@post
            if (!UnityAds.isInitialized) {
                Log.d(TAG, "[Unity] banner preload skipped (not initialized) placementId=$placementId")
                return@post
            }

            val cooldownUntil = bannerNoFillCooldownUntilMs[placementId] ?: 0L
            if (System.currentTimeMillis() < cooldownUntil) {
                Log.d(TAG, "[Unity] banner preload skipped (NO_FILL cooldown) placementId=$placementId")
                return@post
            }

            val readyQueue = readyPreloadedBanners.getOrPut(placementId) { ArrayDeque() }
            val loadingSet = loadingPreloadedBanners.getOrPut(placementId) { mutableSetOf() }

            if (readyQueue.size + loadingSet.size >= MAX_PRELOADED_BANNERS_PER_PLACEMENT) {
                return@post
            }

            val reqWidth = if (width >= 728) 728 else 320
            val reqHeight = if (width >= 728) 90 else 50

            try {
                Log.d(TAG, "[Unity] banner preload start placementId=$placementId size=${reqWidth}x${reqHeight}")
                val banner = BannerView(activity, placementId, UnityBannerSize(reqWidth, reqHeight))
                loadingSet.add(banner)
                banner.listener = object : BannerView.Listener() {
                    override fun onBannerLoaded(bannerAdView: BannerView?) {
                        mainHandler.post {
                            loadingSet.remove(banner)
                            bannerNoFillCooldownUntilMs.remove(placementId)
                            if (isManagerDisposed || activity.isFinishing || activity.isDestroyed) {
                                safeDestroyBanner(banner)
                                return@post
                            }
                            if (readyQueue.size >= MAX_PRELOADED_BANNERS_PER_PLACEMENT) {
                                safeDestroyBanner(banner)
                                return@post
                            }
                            readyQueue.addLast(banner)
                            Log.i(
                                TAG,
                                "[Unity] banner preload ready placementId=$placementId cachedCount=${readyQueue.size}"
                            )
                            sendCallback(
                                "onBannerPreloaded",
                                mapOf(
                                    "placementId" to placementId,
                                    "cachedCount" to readyQueue.size
                                )
                            )
                            // Stagger top-up up to pool capacity so bottom bar + inline feed cards
                            // all attach instantly on scroll without competing on the same frame.
                            if (readyQueue.size + loadingSet.size < MAX_PRELOADED_BANNERS_PER_PLACEMENT) {
                                mainHandler.postDelayed({
                                    preloadBannerInternal(placementId, reqWidth, reqHeight)
                                }, 450)
                            }
                        }
                    }

                    override fun onBannerFailedToLoad(
                        bannerAdView: BannerView?,
                        errorInfo: BannerErrorInfo?
                    ) {
                        mainHandler.post {
                            loadingSet.remove(banner)
                            safeDestroyBanner(banner)
                            val code = errorInfo?.errorCode?.name ?: "BANNER_PRELOAD_FAILED"
                            val msg = errorInfo?.errorMessage ?: "Failed to preload Unity banner"
                            if (code.contains("NO_FILL", ignoreCase = true) ||
                                msg.contains("NO_FILL", ignoreCase = true) ||
                                msg.contains("no fill", ignoreCase = true)
                            ) {
                                bannerNoFillCooldownUntilMs[placementId] =
                                    System.currentTimeMillis() + BANNER_NO_FILL_COOLDOWN_MS
                            }
                            Log.w(
                                TAG,
                                "[Unity] banner preload failed placementId=$placementId errorCode=$code message=$msg"
                            )
                            sendCallback(
                                "onBannerPreloadFailed",
                                mapOf(
                                    "placementId" to placementId,
                                    "errorCode" to code,
                                    "message" to msg,
                                    "cachedCount" to readyQueue.size
                                )
                            )
                        }
                    }
                }
                banner.load()
            } catch (e: Exception) {
                Log.e(TAG, "[Unity] banner preload exception placementId=$placementId error=${e.message}")
                sendCallback(
                    "onBannerPreloadFailed",
                    mapOf(
                        "placementId" to placementId,
                        "errorCode" to "EXCEPTION",
                        "message" to (e.message ?: "Unity banner preload exception"),
                        "cachedCount" to (readyPreloadedBanners[placementId]?.size ?: 0)
                    )
                )
            }
        }
    }

    private fun takePreloadedBanner(placementId: String): BannerView? {
        val queue = readyPreloadedBanners[placementId] ?: return null
        val banner = if (queue.isNotEmpty()) queue.removeFirst() else null
        if (banner != null) {
            sendCallback(
                "onBannerCacheCountChanged",
                mapOf(
                    "placementId" to placementId,
                    "cachedCount" to queue.size
                )
            )
        }
        return banner
    }

    private fun safeDestroyBanner(banner: BannerView?) {
        if (banner == null) return
        try {
            banner.listener = null
            (banner.parent as? ViewGroup)?.removeView(banner)
            banner.destroy()
        } catch (_: Exception) {
        }
    }

    private fun sendCallback(method: String, arguments: Map<String, Any?>) {
        if (isManagerDisposed) return
        mainHandler.post {
            if (isManagerDisposed) return@post
            try {
                methodChannel.invokeMethod(method, arguments)
            } catch (_: Exception) {
            }
        }
    }

    fun dispose() {
        isManagerDisposed = true
        val banners = activeBanners.values.toList()
        activeBanners.clear()
        banners.forEach { it.dispose() }
        mainHandler.post {
            pendingInitBanners.clear()
            readyPreloadedBanners.values.forEach { queue ->
                while (queue.isNotEmpty()) {
                    safeDestroyBanner(queue.removeFirst())
                }
            }
            readyPreloadedBanners.clear()
            loadingPreloadedBanners.values.forEach { set ->
                set.forEach { safeDestroyBanner(it) }
                set.clear()
            }
            loadingPreloadedBanners.clear()
        }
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
                width = if (width >= 728) 728 else 320,
                height = if (width >= 728) 90 else 50
            )
            activeBanners[viewId] = bannerPlatformView
            return bannerPlatformView
        }
    }

    private inner class UnityBannerPlatformView(
        private val viewId: Int,
        private val placementId: String,
        private val width: Int,
        private val height: Int
    ) : PlatformView {

        private val container = FrameLayout(activity).apply {
            clipChildren = true
            clipToPadding = true
            visibility = View.VISIBLE
        }
        private var bannerView: BannerView? = null
        private var isDisposed = false
        private var hasStartedLoad = false

        init {
            // Safety fallback in case a legacy caller doesn't invoke attachBannerView:
            // wait 180ms so Dart's onPlatformViewCreated normally fires attachBannerView first.
            mainHandler.postDelayed({
                if (!isDisposed && !hasStartedLoad) {
                    attachAndLoad()
                }
            }, 180)
        }

        fun attachAndLoad() {
            mainHandler.post {
                if (isDisposed || isManagerDisposed || hasStartedLoad) return@post
                if (activity.isFinishing || activity.isDestroyed) return@post
                hasStartedLoad = true

                if (!UnityAds.isInitialized) {
                    Log.d(TAG, "[Unity] banner waiting for SDK init viewId=$viewId placementId=$placementId")
                    pendingInitBanners.add(this)
                    return@post
                }

                startBannerAttachOrLoad()
            }
        }

        fun onSdkInitialized() {
            if (isDisposed || isManagerDisposed) return
            startBannerAttachOrLoad()
        }

        fun onSdkInitFailed(errorCode: String, message: String) {
            if (isDisposed || isManagerDisposed) return
            sendCallback(
                "onBannerFailed",
                mapOf(
                    "viewId" to viewId,
                    "placementId" to placementId,
                    "errorCode" to errorCode,
                    "message" to message
                )
            )
        }

        private fun startBannerAttachOrLoad() {
            if (isDisposed || isManagerDisposed || activity.isFinishing || activity.isDestroyed) {
                return
            }

            try {
                val density = activity.resources.displayMetrics.density
                val widthPx = (width * density).toInt().coerceAtLeast(1)
                val heightPx = (height * density).toInt().coerceAtLeast(1)

                // 1. Instant path: attach a preloaded BannerView from the pool with zero delay.
                val cachedBanner = takePreloadedBanner(placementId)
                if (cachedBanner != null) {
                    (cachedBanner.parent as? ViewGroup)?.removeView(cachedBanner)
                    cachedBanner.listener = createBannerListener()
                    cachedBanner.visibility = View.VISIBLE
                    container.removeAllViews()
                    container.addView(
                        cachedBanner,
                        FrameLayout.LayoutParams(
                            widthPx,
                            heightPx,
                            Gravity.CENTER
                        )
                    )
                    container.requestLayout()
                    container.invalidate()
                    cachedBanner.requestLayout()
                    bannerView = cachedBanner
                    Log.i(TAG, "[Unity] banner attached from preload cache viewId=$viewId placementId=$placementId")
                    sendCallback(
                        "onBannerLoaded",
                        mapOf(
                            "viewId" to viewId,
                            "placementId" to placementId,
                            "fromCache" to true
                        )
                    )
                    // Immediately replenish cache for the next feed / screen banner slot.
                    preloadBannerInternal(placementId, width, height)
                    return
                }

                // 2. Live load path when pool was empty (standard 320x50 UnityBannerSize).
                Log.d(TAG, "[Unity] banner live load start viewId=$viewId placementId=$placementId size=${width}x${height}")
                val banner = BannerView(activity, placementId, UnityBannerSize(width, height))
                banner.listener = createBannerListener()
                banner.visibility = View.VISIBLE

                container.removeAllViews()
                container.addView(
                    banner,
                    FrameLayout.LayoutParams(
                        widthPx,
                        heightPx,
                        Gravity.CENTER
                    )
                )
                container.requestLayout()
                bannerView = banner
                banner.load()
            } catch (e: Exception) {
                Log.e(TAG, "[Unity] banner creation exception viewId=$viewId placementId=$placementId error=${e.message}")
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

        private fun createBannerListener(): BannerView.Listener {
            return object : BannerView.Listener() {
                override fun onBannerLoaded(bannerAdView: BannerView?) {
                    if (isDisposed) return
                    mainHandler.post {
                        bannerNoFillCooldownUntilMs.remove(placementId)
                        if (isDisposed) return@post
                        bannerView?.visibility = View.VISIBLE
                        container.requestLayout()
                        container.invalidate()
                    }
                    Log.i(TAG, "[Unity] banner loaded viewId=$viewId placementId=$placementId")
                    sendCallback(
                        "onBannerLoaded",
                        mapOf(
                            "viewId" to viewId,
                            "placementId" to placementId,
                            "fromCache" to false
                        )
                    )
                    // Warm up one more banner for subsequent feed cards.
                    preloadBannerInternal(placementId, width, height)
                }

                override fun onBannerClick(bannerAdView: BannerView?) {
                    if (isDisposed) return
                    Log.d(TAG, "[Unity] banner clicked viewId=$viewId placementId=$placementId")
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
                    val code = errorInfo?.errorCode?.name ?: "BANNER_LOAD_FAILED"
                    val msg = errorInfo?.errorMessage ?: "Failed to load Unity banner"
                    if (code.contains("NO_FILL", ignoreCase = true) ||
                        msg.contains("NO_FILL", ignoreCase = true) ||
                        msg.contains("no fill", ignoreCase = true)
                    ) {
                        mainHandler.post {
                            bannerNoFillCooldownUntilMs[placementId] =
                                System.currentTimeMillis() + BANNER_NO_FILL_COOLDOWN_MS
                        }
                    }
                    Log.w(TAG, "[Unity] banner failed viewId=$viewId placementId=$placementId errorCode=$code message=$msg")
                    sendCallback(
                        "onBannerFailed",
                        mapOf(
                            "viewId" to viewId,
                            "placementId" to placementId,
                            "errorCode" to code,
                            "message" to msg
                        )
                    )
                }

                override fun onBannerLeftApplication(bannerAdView: BannerView?) {
                    if (isDisposed) return
                    Log.d(TAG, "[Unity] banner left app viewId=$viewId placementId=$placementId")
                    sendCallback(
                        "onBannerLeftApplication",
                        mapOf("viewId" to viewId, "placementId" to placementId)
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
                pendingInitBanners.remove(this)
                Log.d(TAG, "[Unity] banner disposed viewId=$viewId placementId=$placementId")
                safeDestroyBanner(bannerView)
                bannerView = null
                container.removeAllViews()
            }
        }
    }
}
