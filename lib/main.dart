import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'services/supabase_service.dart';
import 'constants/gamer_theme.dart';
import 'services/theme_service.dart';
import 'services/language_service.dart';
import 'screens/gamer_app_root.dart';
import 'screens/create_gamer_id_screen.dart';
import 'screens/create_post_screen.dart';
import 'screens/gamer_search_screen.dart';
import 'screens/gamer_auth_screen.dart';
import 'screens/banned_screen.dart';
import 'screens/gamer_privacy_policy_screen.dart';
import 'screens/gamer_terms_of_service_screen.dart';
import 'services/notification_service.dart';
import 'services/direct_message_service.dart';
import 'services/dm_group_chat_service.dart';
import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'config/admob_config.dart';
import 'config/unity_ads_config.dart';
import 'services/ad_free_service.dart';
import 'services/unity_ads_service.dart';
import 'services/device_referral_token_service.dart';
import 'widgets/native_ad_widget.dart';

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp();
    await NotificationService.handleBackgroundFcmMessage(message);
  } catch (e) {
    debugPrint('[FCM BackgroundHandler] error: $e');
  }
}

bool _isTransientNetworkOrAuthError(Object error) {
  if (error is SocketException ||
      error is HandshakeException ||
      error is TlsException ||
      error is HttpException ||
      error is TimeoutException ||
      error is WebSocketException ||
      error is AuthRetryableFetchException ||
      error is AuthException) {
    return true;
  }
  final msg = error.toString();
  return msg.contains('SocketException') ||
      msg.contains('Failed host lookup') ||
      msg.contains('Connection closed') ||
      msg.contains('Connection reset') ||
      msg.contains('Connection refused') ||
      msg.contains('Network is unreachable') ||
      msg.contains('Software caused connection abort') ||
      msg.contains('HandshakeException') ||
      msg.contains('ClientException') ||
      msg.contains('HttpException') ||
      msg.contains('AuthRetryableFetchException') ||
      msg.contains('Stream has already been listened to');
}

// ✅ Global Notification Plugin Instance
final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
    FlutterLocalNotificationsPlugin();

// ✅ Notification Permission, Sound aur Vibration Setup
Future<void> initNotificationService() async {
  try {
    await NotificationService().initialize();
  } catch (e) {
    debugPrint('Notification service init error: $e');
  }
}

// ✅ Jab bhi mobile bajana ho, yeh function call karein
Future<void> showLocalNotification({
  required String title,
  required String body,
}) async {
  try {
    await NotificationService().showBannerNotification(
      title: title,
      body: body,
    );
  } catch (e) {
    debugPrint('Show notification error: $e');
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Start Google Mobile Ads SDK initialization early in parallel with app startup
  // so Banner and Native ads are ready as soon as the main shell renders.
  Future<bool>? earlyAdsInit;
  if (AdMobConfig.isSupportedPlatform) {
    earlyAdsInit = AdMobConfig.ensureInitialized();
  }
  if (UnityAdsConfig.isSupportedPlatform) {
    unawaited(UnityAdsService.instance.initialize(autoPreload: true));
  }

  // ✅ Configure aggressive in-memory decoded image cache (600 images / 128 MB)
  // alongside CachedNetworkImage disk cache so avatars, team icons, and feed
  // images are retained across scrolls and tab switches without re-downloading.
  try {
    PaintingBinding.instance.imageCache.maximumSize = 600;
    PaintingBinding.instance.imageCache.maximumSizeBytes = 128 << 20;
  } catch (_) {}

  // ✅ Initialize Firebase, Background FCM Handler & Crashlytics
  try {
    await Firebase.initializeApp();
    FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);
    FlutterError.onError = (FlutterErrorDetails details) {
      final exception = details.exception;
      if (_isTransientNetworkOrAuthError(exception)) {
        debugPrint('[FlutterError non-fatal network/auth]: $exception');
        return;
      }
      FirebaseCrashlytics.instance.recordFlutterError(details, fatal: false);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      if (_isTransientNetworkOrAuthError(error)) {
        debugPrint('[PlatformDispatcher non-fatal network/auth]: $error');
        return true;
      }
      FirebaseCrashlytics.instance.recordError(error, stack, fatal: false);
      return true;
    };
  } catch (e) {
    debugPrint('Firebase initialize/Crashlytics error: $e');
  }

  // ✅ Initialize Supabase
  try {
    await SupabaseService.init();
  } catch (e) {
    debugPrint('Supabase initialize error: $e');
  }

  // ✅ Initialize Notifications & Request Permission on startup
  try {
    await NotificationService().initialize();
  } catch (e) {
    debugPrint('NotificationService init error: $e');
  }

  // ✅ Language init
  try {
    await LanguageService.init();
  } catch (e) {
    debugPrint('LanguageService init error: $e');
  }

  // ✅ Theme init
  try {
    await ThemeService.init();
  } catch (e) {
    debugPrint('ThemeService init error: $e');
  }

  // ✅ Initialize secure install/device token on first launch for referral integrity
  unawaited(DeviceReferralTokenService.instance.ensureInitialized());

  // ✅ Google Mobile Ads SDK init & AdFreeService init
  try {
    await AdFreeService().init();
  } catch (e) {
    debugPrint('AdFreeService init error: $e');
  }
  if (AdMobConfig.isSupportedPlatform) {
    final initFuture = earlyAdsInit ?? AdMobConfig.ensureInitialized();
    try {
      await initFuture.timeout(const Duration(seconds: 2));
    } catch (_) {}
    unawaited(
      initFuture.then((ok) {
        if (ok) {
          NativeAdPreloadPool.instance.warmUp();
          AdFreeService().preloadPostActionVideoAd();
        }
      }),
    );
  }
  if (UnityAdsConfig.isSupportedPlatform) {
    // Initialize Unity Ads and immediately preload BP_Banner_Android,
    // BP_Rewarded_Android, and BP_Interstitial_Android in the background.
    unawaited(UnityAdsService.instance.initialize(autoPreload: true));
  }

  // Warm recent DM & Group chat disk caches in background so tapping any chat
  // or notification renders messages immediately on frame 0.
  unawaited(DirectMessageService().warmUpRecentCachesFromDisk());
  unawaited(DmGroupChatService().warmUpRecentGroupCachesFromDisk());

  runApp(
    EasyLocalization(
      supportedLocales: const [Locale('en')],
      path: 'assets/translations',
      fallbackLocale: const Locale('en'),
      startLocale: const Locale('en'),
      child: const GamersIdApp(),
    ),
  );
}

class GamersIdApp extends StatelessWidget {
  const GamersIdApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, themeMode, _) {
        return SafeArea(
          top: true,
          bottom: true,
          child: MaterialApp(
            navigatorKey: NotificationService.navigatorKey,
            key: ValueKey(themeMode),
            title: 'Gamers ID',
            debugShowCheckedModeBanner: false,
            localizationsDelegates: context.localizationDelegates,
            supportedLocales: context.supportedLocales,
            locale: context.locale,
            themeMode: themeMode,
            theme: ThemeService.lightTheme,
            darkTheme: ThemeService.darkTheme,
            builder: (context, child) {
              return SafeArea(
                top: true,
                bottom: true,
                child: child ?? const SizedBox.shrink(),
              );
            },
            home: const GamerAppRoot(),
            routes: {
              '/auth': (context) => const GamerAuthScreen(),
              '/create-id': (context) => const CreateGamerIdScreen(),
              '/create-post': (context) => const CreatePostScreen(),
              '/search': (context) => const GamerSearchScreen(),
              '/banned': (context) => const BannedScreen(),
              '/privacy-policy': (context) => const GamerPrivacyPolicyScreen(),
              '/terms': (context) => const GamerTermsOfServiceScreen(),
            },
          ),
        );
      },
    );
  }
}
