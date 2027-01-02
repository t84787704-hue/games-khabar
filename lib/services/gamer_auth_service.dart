// ═══════════════════════════════════════════════════════════════════════════════
// EXACT DIFF:
// - Replaced .eq('id', user.uid) with .or('id.eq.${user.uid},uid.eq.${user.uid}')
// - Replaced .eq('id', uid) with .or('id.eq.$uid,uid.eq.$uid') in updateUserProfile
// ═══════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../constants/game_ranks_data.dart';
import '../models/gamer_user_model.dart';
import 'supabase_service.dart';
import 'notification_service.dart';
import 'coin_wallet_service.dart';
import 'network_resilience_service.dart';
import 'tournament_host_service.dart';

class GamerAuthService {
  static final GamerAuthService _instance = GamerAuthService._internal();
  factory GamerAuthService() => _instance;
  GamerAuthService._internal();

  SupabaseClient get _supabase => SupabaseService.client;

  final ValueNotifier<GamerUser?> currentGamerNotifier = ValueNotifier<GamerUser?>(null);
  final ValueNotifier<bool> isLoadingNotifier = ValueNotifier<bool>(true);
  final ValueNotifier<User?> authUserNotifier = ValueNotifier<User?>(null);
  final ValueNotifier<bool> profileLoadErrorNotifier = ValueNotifier<bool>(false);

  StreamSubscription<AuthState>? _authSubscription;
  Future<GamerUser?>? _inFlightRefresh;
  final Set<String> _welcomeBonusInFlightUids = <String>{};
  final Set<String> _welcomeBonusCheckedUids = <String>{};

  User? get currentUser {
    try {
      return _supabase.auth.currentUser;
    } catch (_) {
      return null;
    }
  }
  String? get currentUid => currentUser?.id;
  bool get isAuthenticated => currentUser != null;
  GamerUser? get currentGamer => currentGamerNotifier.value;

  Stream<User?> get authStateChanges => _supabase.auth.onAuthStateChange
      .handleError((e) {
        debugPrint('[GamerAuthService] authStateChanges error: $e');
      })
      .map((event) => event.session?.user)
      .asBroadcastStream();

  static String _cacheKey(String uid) => 'cached_gamer_profile_$uid';

  Future<void> _cacheGamerProfile(GamerUser user) async {
    if (user.uid.isEmpty || user.username.trim().isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cacheKey(user.uid), jsonEncode(user.toMap()));
    } catch (_) {}
  }

  Future<GamerUser?> _loadCachedGamerProfile(String uid) async {
    if (uid.isEmpty) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey(uid));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final gamer = GamerUser.fromMap(Map<String, dynamic>.from(decoded), uid);
        if (gamer.username.trim().isNotEmpty) {
          return gamer;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> _clearCachedGamerProfile(String uid) async {
    if (uid.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_cacheKey(uid));
      await prefs.remove('user_age_$uid');
      await prefs.remove('user_dob_$uid');
      await prefs.remove('user_ign_$uid');
      await prefs.remove('user_role_$uid');
      await prefs.remove('user_gender_$uid');
      await prefs.remove('user_primary_game_$uid');
      await prefs.remove('user_primary_rank_$uid');
      await prefs.remove('user_game_ranks_$uid');
    } catch (_) {}
  }

  int _calculateAgeFromDob(DateTime dob) {
    final now = DateTime.now();
    int age = now.year - dob.year;
    if (now.month < dob.month || (now.month == dob.month && now.day < dob.day)) {
      age--;
    }
    return age;
  }

  Future<GamerUser> _hydrateLocalAge(GamerUser gamer) async {
    if (gamer.uid.isEmpty) return gamer;
    try {
      final prefs = await SharedPreferences.getInstance();
      DateTime? resolvedDob = gamer.dateOfBirth;
      int? resolvedAge = gamer.age;
      String resolvedIgn = gamer.inGameName;
      String resolvedRole = gamer.preferredRole;
      String resolvedGender = gamer.gender;

      if (resolvedDob == null) {
        final rawDob = prefs.getString('user_dob_${gamer.uid}');
        if (rawDob != null && rawDob.isNotEmpty) {
          resolvedDob = DateTime.tryParse(rawDob);
        }
      }
      if (resolvedAge == null && resolvedDob != null) {
        final computed = _calculateAgeFromDob(resolvedDob);
        if (computed > 0) resolvedAge = computed;
      }
      resolvedAge ??= prefs.getInt('user_age_${gamer.uid}');

      if (resolvedIgn.isEmpty) {
        final localIgn = prefs.getString('user_ign_${gamer.uid}');
        if (localIgn != null && localIgn.trim().isNotEmpty) {
          resolvedIgn = localIgn.trim();
        }
      }
      final localRole = prefs.getString('user_role_${gamer.uid}');
      if (localRole != null && localRole.trim().isNotEmpty) {
        resolvedRole = localRole.trim();
      }
      if (resolvedGender.isEmpty) {
        final localGender = prefs.getString('user_gender_${gamer.uid}');
        if (localGender != null && localGender.trim().isNotEmpty) {
          resolvedGender = localGender.trim();
        }
      }

      String resolvedPrimaryGame = gamer.primaryGame;
      String resolvedPrimaryRank = gamer.primaryRank;
      final Map<String, String> mergedGameRanks = <String, String>{};

      final rawLocalRanks = prefs.getString('user_game_ranks_${gamer.uid}');
      if (rawLocalRanks != null && rawLocalRanks.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawLocalRanks);
          if (decoded is Map) {
            mergedGameRanks.addAll(GameRanksData.sanitizeGameRanks(decoded));
          }
        } catch (_) {}
      }
      // Remote Supabase game_ranks take precedence over local cache per game.
      mergedGameRanks.addAll(GameRanksData.sanitizeGameRanks(gamer.gameRanks));

      if (resolvedPrimaryGame.trim().isEmpty) {
        final localGame = prefs.getString('user_primary_game_${gamer.uid}');
        if (localGame != null && localGame.trim().isNotEmpty) {
          resolvedPrimaryGame = localGame.trim();
        }
      }
      if (resolvedPrimaryRank.trim().isEmpty) {
        final localRank = prefs.getString('user_primary_rank_${gamer.uid}');
        if (localRank != null && localRank.trim().isNotEmpty) {
          resolvedPrimaryRank = localRank.trim();
        }
      }

      final bool gameRanksChanged = mergedGameRanks.length != gamer.gameRanks.length ||
          mergedGameRanks.entries.any((e) => gamer.gameRanks[e.key] != e.value);

      if (resolvedAge != gamer.age ||
          resolvedDob != gamer.dateOfBirth ||
          resolvedIgn != gamer.inGameName ||
          resolvedRole != gamer.preferredRole ||
          resolvedGender != gamer.gender ||
          resolvedPrimaryGame != gamer.primaryGame ||
          resolvedPrimaryRank != gamer.primaryRank ||
          gameRanksChanged) {
        return gamer.copyWith(
          age: resolvedAge,
          dateOfBirth: resolvedDob,
          inGameName: resolvedIgn,
          preferredRole: resolvedRole,
          gender: resolvedGender,
          primaryGame: resolvedPrimaryGame,
          primaryRank: resolvedPrimaryRank,
          favoriteGame: resolvedPrimaryGame.isNotEmpty
              ? resolvedPrimaryGame
              : gamer.favoriteGame,
          selectedGame: resolvedPrimaryGame.isNotEmpty
              ? resolvedPrimaryGame
              : gamer.selectedGame,
          selectedRank: resolvedPrimaryRank.isNotEmpty
              ? resolvedPrimaryRank
              : gamer.selectedRank,
          rank: resolvedPrimaryRank.isNotEmpty ? resolvedPrimaryRank : gamer.rank,
          gameRanks: mergedGameRanks,
        );
      }
    } catch (_) {}
    return gamer;
  }

  Future<void> init() async {
    await _authSubscription?.cancel();
    _authSubscription = _supabase.auth.onAuthStateChange.listen(
      (data) async {
        try {
          final event = data.event;
          final user = data.session?.user;
          if (user != null) {
            authUserNotifier.value = user;
            if (currentGamerNotifier.value == null || currentGamerNotifier.value!.uid != user.id) {
              final cached = await _loadCachedGamerProfile(user.id);
              if (cached != null) {
                currentGamerNotifier.value = cached;
                isLoadingNotifier.value = false;
              } else {
                isLoadingNotifier.value = true;
              }
            }
            await refreshCurrentGamer();
          } else if (event == AuthChangeEvent.signedOut) {
            // Only clear user/profile on explicit sign-out — never on transient
            // token refresh errors or intermittent connectivity drops.
            authUserNotifier.value = null;
            currentGamerNotifier.value = null;
            profileLoadErrorNotifier.value = false;
            isLoadingNotifier.value = false;
          } else if (authUserNotifier.value == null) {
            // Initial unauthenticated startup state
            currentGamerNotifier.value = null;
            profileLoadErrorNotifier.value = false;
            isLoadingNotifier.value = false;
          } else {
            // Keep existing logged-in session & cached profile intact during slow/offline glitches
            isLoadingNotifier.value = false;
          }
        } catch (e) {
          debugPrint('[GamerAuthService] onAuthStateChange callback error: $e');
          isLoadingNotifier.value = false;
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        debugPrint('[GamerAuthService] onAuthStateChange stream error: $error');
        if (NetworkResilienceService.isTransientNetworkError(error)) {
          NetworkResilienceService.instance.reportTransientFailure(error);
        }
        isLoadingNotifier.value = false;
      },
    );

    final initialUser = currentUser;
    authUserNotifier.value = initialUser;
    if (initialUser != null) {
      try {
        NotificationService().subscribeToUser(initialUser.id);
        unawaited(NotificationService().saveUserFcmToken(explicitUid: initialUser.id));
      } catch (_) {}
      final cached = await _loadCachedGamerProfile(initialUser.id);
      if (cached != null) {
        currentGamerNotifier.value = cached;
        profileLoadErrorNotifier.value = false;
        isLoadingNotifier.value = false;
        // Refresh silently in background without blocking startup
        unawaited(refreshCurrentGamer());
      } else {
        isLoadingNotifier.value = true;
        await refreshCurrentGamer();
      }
    } else {
      currentGamerNotifier.value = null;
      profileLoadErrorNotifier.value = false;
      isLoadingNotifier.value = false;
    }
  }

  static bool _hasUsersUidColumn = true;
  static final Map<String, GamerUser> _userProfileCache = {};
  static final Map<String, DateTime> _userProfileCacheTime = {};

  Future<(Map<String, dynamic>?, bool)> _fetchProfileRow(String authUserId) async {
    bool idQuerySucceeded = false;
    try {
      final res = await NetworkResilienceService.instance.runWithRetry(
        () => _supabase
            .from('users')
            .select()
            .eq('id', authUserId)
            .maybeSingle(),
        timeout: const Duration(seconds: 10),
        maxAttempts: 3,
      );
      idQuerySucceeded = true;
      if (res != null) return (res, true);
    } catch (_) {}

    if (_hasUsersUidColumn) {
      try {
        final res = await NetworkResilienceService.instance.runWithRetry(
          () => _supabase
              .from('users')
              .select()
              .eq('uid', authUserId)
              .maybeSingle(),
          timeout: const Duration(seconds: 10),
          maxAttempts: 2,
        );
        return (res, true);
      } catch (e) {
        final err = e.toString().toLowerCase();
        if (err.contains('42703') || err.contains('column') || err.contains('does not exist')) {
          _hasUsersUidColumn = false;
        }
        return (null, idQuerySucceeded);
      }
    }
    return (null, idQuerySucceeded);
  }

  Future<void> _applyPendingLoginReferralIfPresent(
    String userId,
    GamerUser gamer,
  ) async {
    try {
      final pending = await CoinWalletService.getPendingReferralCode();
      if (pending.isEmpty) return;
      final resolvedName = gamer.displayName.trim().isNotEmpty
          ? gamer.displayName.trim()
          : gamer.username.trim();
      final result = await CoinWalletService().claimReferralBonusWithResult(
        userId: userId,
        explicitCode: pending,
        newUserName: resolvedName,
        allowClearPendingOnFailure: true,
        requireCompletedProfile: true,
      );
      debugPrint(
        '[GamerAuthService] Pending referral RPC result -> ${result.formatSummary()}',
      );
    } catch (e, st) {
      debugPrint('[GamerAuthService] _applyPendingLoginReferralIfPresent error: $e\n$st');
    }
  }

  /// Internal sync and load user profile from Supabase users table
  Future<void> _syncAndLoadUser(User user) async {
    try {
      final authUserId = user.id;
      final (profile, querySucceeded) = await _fetchProfileRow(authUserId);

      if (querySucceeded && profile != null) {
        final gamer = await _hydrateLocalAge(GamerUser.fromMap(profile, authUserId));
        currentGamerNotifier.value = gamer;
        profileLoadErrorNotifier.value = false;
        await _cacheGamerProfile(gamer);
        if (gamer.username.trim().isNotEmpty) {
          unawaited(_applyPendingLoginReferralIfPresent(authUserId, gamer));
        }
      } else if (querySucceeded && profile == null) {
        final cached = await _loadCachedGamerProfile(authUserId);
        if (cached != null) {
          currentGamerNotifier.value = cached;
          profileLoadErrorNotifier.value = false;
        } else {
          // User genuinely has no row in users table yet (new signup)
          final initialGamer = GamerUser(
            uid: authUserId,
            username: '',
            displayName: user.userMetadata?['full_name']?.toString() ??
                user.userMetadata?['name']?.toString() ??
                (user.email?.split('@').first ?? 'Gamer'),
            photoUrl: user.userMetadata?['avatar_url']?.toString() ??
                user.userMetadata?['picture']?.toString() ??
                '',
            coverUrl: '',
            bio: '',
            favoriteGame: 'BGMI',
            selectedGame: 'BGMI',
            selectedRank: 'Bronze',
            rank: 'Bronze',
            coins: 100,
          );
          currentGamerNotifier.value = initialGamer;
          profileLoadErrorNotifier.value = false;
        }
      } else {
        // Network error / timeout: preserve existing or cached profile rather than forcing CreateGamerIdScreen
        final cached = await _loadCachedGamerProfile(authUserId);
        if (currentGamerNotifier.value != null && currentGamerNotifier.value!.uid == authUserId) {
          profileLoadErrorNotifier.value = false;
        } else if (cached != null) {
          currentGamerNotifier.value = cached;
          profileLoadErrorNotifier.value = false;
        } else {
          profileLoadErrorNotifier.value = true;
        }
      }

      try {
        NotificationService().subscribeToUser(authUserId);
        unawaited(NotificationService().saveUserFcmToken(explicitUid: authUserId));
      } catch (_) {}

      // Check and award 1000 coins welcome bonus on first signup
      checkAndAwardWelcomeBonus(authUserId);
    } catch (e) {
      debugPrint('[GamerAuthService] Error syncing user: $e');
      final cached = await _loadCachedGamerProfile(user.id);
      if (currentGamerNotifier.value != null && currentGamerNotifier.value!.uid == user.id) {
        profileLoadErrorNotifier.value = false;
      } else if (cached != null) {
        currentGamerNotifier.value = cached;
        profileLoadErrorNotifier.value = false;
      } else {
        profileLoadErrorNotifier.value = true;
      }
    } finally {
      isLoadingNotifier.value = false;
    }
  }

  /// Refresh current gamer profile from Supabase
  Future<GamerUser?> refreshCurrentGamer() {
    if (_inFlightRefresh != null) return _inFlightRefresh!;
    final future = _doRefreshCurrentGamer();
    _inFlightRefresh = future;
    future.whenComplete(() {
      if (identical(_inFlightRefresh, future)) {
        _inFlightRefresh = null;
      }
    });
    return future;
  }

  Future<GamerUser?> _doRefreshCurrentGamer() async {
    final authUser = SupabaseService.client.auth.currentUser;
    if (authUser == null) {
      currentGamerNotifier.value = null;
      profileLoadErrorNotifier.value = false;
      isLoadingNotifier.value = false;
      return null;
    }

    try {
      try {
        NotificationService().subscribeToUser(authUser.id);
        unawaited(NotificationService().saveUserFcmToken(explicitUid: authUser.id));
      } catch (_) {}
      final (profile, querySucceeded) = await _fetchProfileRow(authUser.id);

      if (querySucceeded && profile != null) {
        final gamer = await _hydrateLocalAge(GamerUser.fromMap(profile, authUser.id));
        currentGamerNotifier.value = gamer;
        profileLoadErrorNotifier.value = false;
        await _cacheGamerProfile(gamer);
        if (gamer.username.trim().isNotEmpty) {
          unawaited(_applyPendingLoginReferralIfPresent(authUser.id, gamer));
        }
        return gamer;
      } else if (querySucceeded && profile == null) {
        final cached = await _loadCachedGamerProfile(authUser.id);
        if (cached != null) {
          currentGamerNotifier.value = cached;
          profileLoadErrorNotifier.value = false;
          return cached;
        }
        // User has no row in users table yet (new signup)
        final initialGamer = GamerUser(
          uid: authUser.id,
          username: '',
          displayName: authUser.userMetadata?['full_name']?.toString() ??
              authUser.userMetadata?['name']?.toString() ??
              (authUser.email?.split('@').first ?? 'Gamer'),
          photoUrl: authUser.userMetadata?['avatar_url']?.toString() ??
              authUser.userMetadata?['picture']?.toString() ??
              '',
          coverUrl: '',
          bio: '',
          favoriteGame: 'BGMI',
          selectedGame: 'BGMI',
          selectedRank: 'Bronze',
          rank: 'Bronze',
          coins: 100,
        );
        currentGamerNotifier.value = initialGamer;
        profileLoadErrorNotifier.value = false;
        return initialGamer;
      } else {
        // Network error / timeout: preserve existing or cached profile
        if (currentGamerNotifier.value != null && currentGamerNotifier.value!.uid == authUser.id) {
          profileLoadErrorNotifier.value = false;
          return currentGamerNotifier.value;
        }
        final cached = await _loadCachedGamerProfile(authUser.id);
        if (cached != null) {
          currentGamerNotifier.value = cached;
          profileLoadErrorNotifier.value = false;
          return cached;
        }
        profileLoadErrorNotifier.value = true;
        return null;
      }
    } catch (e) {
      debugPrint('[GamerAuthService] Error refreshing gamer: $e');
      if (currentGamerNotifier.value != null && currentGamerNotifier.value!.uid == authUser.id) {
        profileLoadErrorNotifier.value = false;
        return currentGamerNotifier.value;
      }
      final cached = await _loadCachedGamerProfile(authUser.id);
      if (cached != null) {
        currentGamerNotifier.value = cached;
        profileLoadErrorNotifier.value = false;
        return cached;
      }
      profileLoadErrorNotifier.value = true;
      return null;
    } finally {
      isLoadingNotifier.value = false;
    }
  }

  /// Checks live if a username is available in Supabase
  Future<bool> isUsernameAvailable(String username, {String? currentUid}) async {
    final clean = username.toLowerCase().trim();
    if (clean.length < 3) return false;

    try {
      final res = await _supabase
          .from('users')
          .select('id, uid, username')
          .eq('username', clean)
          .limit(1)
          .timeout(const Duration(seconds: 2), onTimeout: () => []);
      if (res.isNotEmpty) {
        final row = res.first;
        final rowId = (row['id'] ?? '').toString();
        final rowUid = (row['uid'] ?? '').toString();
        if (currentUid != null && (rowId == currentUid || rowUid == currentUid)) {
          return true;
        }
        return false;
      }
      return true;
    } catch (e) {
      debugPrint('Error checking username: $e');
      return true;
    }
  }

  static const MethodChannel _authConfigChannel =
      MethodChannel('com.gameskhabar.games_khabar/auth_config');

  String lastUsedServerClientId = SupabaseService.webClientId;
  String? lastGoogleServicesDefaultWebClientId;
  String? lastApkSigningSha1;
  String? lastGoogleSignInDebugReport;

  String buildPlatformExceptionReport(
    PlatformException pe, {
    String? serverClientId,
    String? googleServicesDefaultWebClientId,
    String? apkSigningSha1,
  }) {
    final String usedServerClientId =
        (serverClientId ?? lastUsedServerClientId).trim();
    final String gsDefaultWebClientId =
        (googleServicesDefaultWebClientId ??
                lastGoogleServicesDefaultWebClientId)
            ?.trim()
            .isNotEmpty ==
            true
        ? (googleServicesDefaultWebClientId ??
              lastGoogleServicesDefaultWebClientId)!
            .trim()
        : 'not_set';
    final String sha1 =
        (apkSigningSha1 ?? lastApkSigningSha1)?.trim().isNotEmpty == true
        ? (apkSigningSha1 ?? lastApkSigningSha1)!.trim()
        : 'unavailable';
    final String nativeTrace =
        (pe.stacktrace != null && pe.stacktrace!.trim().isNotEmpty)
        ? pe.stacktrace!.trim()
        : 'null';

    return 'PlatformException (Native Google Sign-In)\n'
        'code: ${pe.code}\n'
        'message: ${pe.message ?? 'null'}\n'
        'details: ${pe.details ?? 'null'}\n'
        'serverClientId: ${usedServerClientId.isNotEmpty ? usedServerClientId : 'EMPTY'}\n'
        'googleServicesDefaultWebClientId: $gsDefaultWebClientId\n'
        'package: com.gameskhabar.games_khabar\n'
        'apkSigningSha1: $sha1\n'
        'nativeStacktrace:\n$nativeTrace';
  }

  /// Strictly Native Google Sign-In (in-app Android account picker -> Supabase `signInWithIdToken`).
  /// No browser OAuth fallback or external redirect is ever triggered.
  /// - Package / applicationId: `com.gameskhabar.games_khabar`
  /// - Web Client ID (`serverClientId`): `798094452885-mrs2cg24h1atqkutdmoe88ccpivl000m.apps.googleusercontent.com`
  Future<bool> signInWithGoogle({String? webClientId}) async {
    lastGoogleSignInDebugReport = null;

    String? nativeDefaultWebClientId;
    String? apkSigningSha1;
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final String? fromRes = await _authConfigChannel
            .invokeMethod<String>('getDefaultWebClientId')
            .timeout(const Duration(seconds: 2), onTimeout: () => null);
        if (fromRes != null && fromRes.trim().isNotEmpty) {
          nativeDefaultWebClientId = fromRes.trim();
        }
      } catch (e, st) {
        debugPrint('[GamerAuthService] getDefaultWebClientId check error: $e');
        debugPrintStack(
          stackTrace: st,
          label: '[GamerAuthService] getDefaultWebClientId stack',
        );
      }

      try {
        final String? sha1FromNative = await _authConfigChannel
            .invokeMethod<String>('getSigningSha1')
            .timeout(const Duration(seconds: 2), onTimeout: () => null);
        if (sha1FromNative != null && sha1FromNative.trim().isNotEmpty) {
          apkSigningSha1 = sha1FromNative.trim();
        }
      } catch (e, st) {
        debugPrint('[GamerAuthService] getSigningSha1 check error: $e');
        debugPrintStack(
          stackTrace: st,
          label: '[GamerAuthService] getSigningSha1 stack',
        );
      }
    }

    final String configuredWebClientId =
        (webClientId ?? SupabaseService.webClientId).trim();
    final String resolvedWebClientId = configuredWebClientId.isNotEmpty
        ? configuredWebClientId
        : (nativeDefaultWebClientId ?? '').trim();

    lastUsedServerClientId = resolvedWebClientId;
    lastGoogleServicesDefaultWebClientId = nativeDefaultWebClientId;
    lastApkSigningSha1 = apkSigningSha1;

    if (nativeDefaultWebClientId == null) {
      debugPrint(
        '[GamerAuthService] INFO: R.string.default_web_client_id was not resolved from resources; '
        'proceeding directly with explicit serverClientId="$resolvedWebClientId".',
      );
    } else if (nativeDefaultWebClientId != resolvedWebClientId) {
      debugPrint(
        '[GamerAuthService] WARNING: google-services.json default_web_client_id '
        '("$nativeDefaultWebClientId") differs from configured serverClientId '
        '("$resolvedWebClientId"). Ensure Android OAuth Client (com.gameskhabar.games_khabar + APK SHA-1) '
        'is registered in the same Google Cloud project as serverClientId.',
      );
    }

    try {
      debugPrint(
        '[GamerAuthService] Native Google Sign-In start | '
        'package=com.gameskhabar.games_khabar | '
        'serverClientId=$resolvedWebClientId | '
        'googleServicesDefaultWebClientId=${nativeDefaultWebClientId ?? 'not_set'} | '
        'apkSigningSha1=${apkSigningSha1 ?? 'unavailable'}',
      );

      final GoogleSignIn googleSignIn = GoogleSignIn(
        serverClientId:
            resolvedWebClientId.isNotEmpty ? resolvedWebClientId : null,
        scopes: const ['email', 'profile'],
      );

      try {
        await googleSignIn.signOut().timeout(const Duration(seconds: 3));
      } catch (e, st) {
        debugPrint('[GamerAuthService] Pre-login googleSignIn.signOut warning: $e');
        debugPrintStack(stackTrace: st, label: '[GamerAuthService] pre-signOut stack');
      }

      final GoogleSignInAccount? googleUser = await googleSignIn.signIn().timeout(
        const Duration(seconds: 60),
        onTimeout: () => throw TimeoutException(
          'Google Sign-In prompt timed out. Please try again.',
        ),
      );

      if (googleUser == null) {
        debugPrint('[GamerAuthService] Native Google Sign-In cancelled by user.');
        return false;
      }

      GoogleSignInAuthentication googleAuth =
          await googleUser.authentication.timeout(
        const Duration(seconds: 12),
        onTimeout: () => throw TimeoutException(
          'Retrieving Google authentication tokens timed out.',
        ),
      );

      String? idToken = googleAuth.idToken;
      String? accessToken = googleAuth.accessToken;

      if (idToken == null || idToken.isEmpty) {
        try {
          await googleUser.clearAuthCache();
          googleAuth = await googleUser.authentication.timeout(
            const Duration(seconds: 10),
          );
          idToken = googleAuth.idToken;
          accessToken = googleAuth.accessToken;
        } catch (e, st) {
          debugPrint('[GamerAuthService] clearAuthCache retry error: $e');
          debugPrintStack(stackTrace: st, label: '[GamerAuthService] clearAuthCache stack');
        }
      }

      if (idToken == null || idToken.isEmpty) {
        final String report =
            'Native Google Sign-In returned a null/empty ID token.\n'
            'serverClientId: $resolvedWebClientId\n'
            'googleServicesDefaultWebClientId: ${nativeDefaultWebClientId ?? 'not_set'}\n'
            'package: com.gameskhabar.games_khabar\n'
            'apkSigningSha1: ${apkSigningSha1 ?? 'unavailable'}';
        lastGoogleSignInDebugReport = report;
        final err = Exception(report);
        debugPrint('[GamerAuthService] ERROR:\n$report');
        throw err;
      }

      debugPrint(
        '[GamerAuthService] Native Google Sign-In obtained idToken (len=${idToken.length}), '
        'calling supabase.auth.signInWithIdToken...',
      );
      final AuthResponse authRes = await _supabase.auth
          .signInWithIdToken(
            provider: OAuthProvider.google,
            idToken: idToken,
            accessToken: accessToken,
          )
          .timeout(
            const Duration(seconds: 15),
            onTimeout: () => throw TimeoutException(
              'Supabase token exchange timed out. Please check your internet connection.',
            ),
          );

      final User? user = authRes.user ?? _supabase.auth.currentUser;
      if (user != null) {
        authUserNotifier.value = user;
        await refreshCurrentGamer().timeout(
          const Duration(seconds: 6),
          onTimeout: () => null,
        );
      }

      debugPrint(
        '[GamerAuthService] Native Google Sign-In + Supabase signInWithIdToken succeeded (uid=${user?.id ?? 'null'}).',
      );
      return true;
    } on PlatformException catch (pe, st) {
      final String codeLower = pe.code.toLowerCase();
      final String msgLower = (pe.message ?? '').toLowerCase();
      if (codeLower == 'sign_in_canceled' ||
          codeLower == 'canceled' ||
          msgLower.contains('12501') ||
          msgLower.contains('canceled') ||
          msgLower.contains('cancelled')) {
        debugPrint('[GamerAuthService] Native Google Sign-In cancelled (code=${pe.code}).');
        return false;
      }
      final String report = buildPlatformExceptionReport(
        pe,
        serverClientId: resolvedWebClientId,
        googleServicesDefaultWebClientId: nativeDefaultWebClientId,
        apkSigningSha1: apkSigningSha1,
      );
      lastGoogleSignInDebugReport = report;
      debugPrint('[GamerAuthService] $report');
      debugPrintStack(
        stackTrace: st,
        label: '[GamerAuthService] Native Google Sign-In PlatformException stack',
      );
      Error.throwWithStackTrace(pe, st);
    } on AuthException catch (ae, st) {
      final String report =
          'Supabase AuthException (signInWithIdToken)\n'
          'statusCode: ${ae.statusCode ?? 'null'}\n'
          'code: ${ae.code ?? 'null'}\n'
          'message: ${ae.message}\n'
          'serverClientId: $resolvedWebClientId\n'
          'googleServicesDefaultWebClientId: ${nativeDefaultWebClientId ?? 'not_set'}\n'
          'package: com.gameskhabar.games_khabar\n'
          'apkSigningSha1: ${apkSigningSha1 ?? 'unavailable'}';
      lastGoogleSignInDebugReport = report;
      debugPrint('[GamerAuthService] $report');
      debugPrintStack(
        stackTrace: st,
        label: '[GamerAuthService] Supabase signInWithIdToken AuthException stack',
      );
      Error.throwWithStackTrace(ae, st);
    } on TimeoutException catch (te, st) {
      final String report =
          'TimeoutException (Native Google Sign-In)\n'
          'message: ${te.message ?? 'null'}\n'
          'serverClientId: $resolvedWebClientId\n'
          'googleServicesDefaultWebClientId: ${nativeDefaultWebClientId ?? 'not_set'}\n'
          'package: com.gameskhabar.games_khabar\n'
          'apkSigningSha1: ${apkSigningSha1 ?? 'unavailable'}';
      lastGoogleSignInDebugReport = report;
      debugPrint('[GamerAuthService] $report');
      debugPrintStack(
        stackTrace: st,
        label: '[GamerAuthService] Native Google Sign-In TimeoutException stack',
      );
      Error.throwWithStackTrace(te, st);
    } catch (e, st) {
      final String errLower = e.toString().toLowerCase();
      if (errLower.contains('cancel') || errLower.contains('12501')) {
        debugPrint('[GamerAuthService] Native Google Sign-In cancelled: $e');
        return false;
      }
      final String report =
          'Unexpected Error (Native Google Sign-In)\n'
          'error: $e\n'
          'serverClientId: $resolvedWebClientId\n'
          'googleServicesDefaultWebClientId: ${nativeDefaultWebClientId ?? 'not_set'}\n'
          'package: com.gameskhabar.games_khabar\n'
          'apkSigningSha1: ${apkSigningSha1 ?? 'unavailable'}';
      lastGoogleSignInDebugReport = report;
      debugPrint('[GamerAuthService] $report');
      debugPrintStack(
        stackTrace: st,
        label: '[GamerAuthService] Native Google Sign-In unexpected stack',
      );
      Error.throwWithStackTrace(e, st);
    }
  }

  /// Guest / Instant Sign In
  Future<GamerUser> signInAnonymouslyOrGuest() async {
    isLoadingNotifier.value = true;
    try {
      final res = await _supabase.auth.signInAnonymously().timeout(
        const Duration(seconds: 3),
        onTimeout: () => throw Exception('Anonymous login timeout'),
      );
      final user = res.user;
      if (user != null) {
        await _syncAndLoadUser(user);
        final gamer = currentGamer;
        if (gamer != null) return gamer;
      }
    } catch (e) {
      debugPrint('[GamerAuthService] Guest/Anonymous Supabase fallback: $e');
    }

    final guestUid = 'guest_${DateTime.now().millisecondsSinceEpoch.toString().substring(6)}';
    final guestGamer = GamerUser(
      uid: guestUid,
      username: 'gamer_$guestUid',
      displayName: 'Guest Gamer',
      photoUrl: '',
      coverUrl: '',
      bio: 'Gamer on the rise! 🎮',
      favoriteGame: 'PUBG Mobile',
      selectedGame: 'PUBG Mobile',
      selectedRank: 'Bronze',
      rank: 'Bronze',
      coins: 100,
    );
    currentGamerNotifier.value = guestGamer;
    isLoadingNotifier.value = false;
    return guestGamer;
  }

  /// Alias for signInWithGoogle
  Future<void> loginWithGoogle() => signInWithGoogle();

  /// Uploads user avatar photo directly to Supabase Storage
  Future<String> uploadProfilePhoto(File imageFile, String uid) async {
    final fileName = 'avatar_${uid}_${DateTime.now().millisecondsSinceEpoch}.jpg';
    try {
      final url = await SupabaseService.uploadFile(
        file: imageFile,
        folder: 'user_avatars',
        bucket: SupabaseService.bucketAvatars,
        customFileName: fileName,
      );
      if (url != null && url.isNotEmpty) {
        return url;
      }
    } catch (e) {
      debugPrint('[GamerAuthService] Supabase avatar upload error: $e');
    }
    try {
      final fallbackUrl = await SupabaseService.uploadFile(
        file: imageFile,
        folder: 'user_avatars',
        bucket: SupabaseService.bucketPosts,
        customFileName: fileName,
      );
      if (fallbackUrl != null && fallbackUrl.isNotEmpty) {
        return fallbackUrl;
      }
    } catch (_) {}
    return '';
  }

  /// Uploads user cover photo directly to Supabase Storage
  Future<String> uploadCoverPhoto(File imageFile, String uid) async {
    try {
      final url = await SupabaseService.uploadFile(
        file: imageFile,
        folder: 'user_covers',
        bucket: SupabaseService.bucketCovers,
        customFileName: 'cover_${uid}_${DateTime.now().millisecondsSinceEpoch}.jpg',
      );
      if (url != null && url.isNotEmpty) {
        return url;
      }
    } catch (e) {
      debugPrint('[GamerAuthService] Supabase cover upload error: $e');
    }
    return '';
  }

  /// Uploads rank proof screenshot to Supabase Storage
  Future<String> uploadRankScreenshot(File imageFile, String uid) async {
    try {
      final url = await SupabaseService.uploadFile(
        file: imageFile,
        folder: 'rank_proofs',
        bucket: SupabaseService.bucketScreenshots,
        customFileName: 'rank_${uid}_${DateTime.now().millisecondsSinceEpoch}.jpg',
      );
      if (url != null && url.isNotEmpty) {
        return url;
      }
    } catch (e) {
      debugPrint('[GamerAuthService] Supabase rank screenshot upload error: $e');
    }
    return '';
  }

  /// Creates or updates `users` record in Supabase reliably.
  /// Persists guaranteed base schema columns first (including `username` and `game_id`),
  /// then best-effort updates optional extended columns so missing columns never break saves.
  Future<bool> saveGamerProfile(GamerUser user) async {
    try {
      final cleanUsername = user.username.trim().replaceFirst(RegExp(r'^@+'), '').toLowerCase();
      final cleanGameId = user.gameId.trim();
      final cleanDisplayName = user.displayName.trim().isNotEmpty ? user.displayName.trim() : cleanUsername;
      final authEmail = _supabase.auth.currentUser?.email?.trim() ?? '';

      final String resolvedPrimaryGame = user.primaryGame.trim().isNotEmpty
          ? user.primaryGame.trim()
          : (user.favoriteGame.trim().isNotEmpty
              ? user.favoriteGame.trim()
              : GameRanksData.defaultGame);
      final String resolvedPrimaryRank = user.primaryRank.trim().isNotEmpty
          ? user.primaryRank.trim()
          : (user.selectedRank.trim().isNotEmpty
              ? user.selectedRank.trim()
              : (user.rank.trim().isNotEmpty
                  ? user.rank.trim()
                  : GameRanksData.unrankedLabel));
      final Map<String, String> cleanGameRanks =
          GameRanksData.sanitizeGameRanks(user.gameRanks);

      final corePayload = <String, dynamic>{
        'uid': user.uid,
        if (authEmail.isNotEmpty) 'email': authEmail,
        'username': cleanUsername,
        'display_name': cleanDisplayName,
        'avatar_url': user.photoUrl,
        'cover_url': user.coverUrl,
        'bio': user.bio.trim(),
        'game_id': cleanGameId,
        'game_name': resolvedPrimaryGame,
        'gamer_rank': resolvedPrimaryRank,
        if (user.rankScreenshot.isNotEmpty) 'rank_proof_url': user.rankScreenshot,
        'coins': user.coins,
        'is_verified': user.isVerified,
        'updated_at': DateTime.now().toIso8601String(),
      };

      Map<String, dynamic>? existingRow;
      try {
        final rows = await _supabase
            .from('users')
            .select('id, uid')
            .or('id.eq.${user.uid},uid.eq.${user.uid}')
            .limit(5);
        if (rows.isNotEmpty) {
          existingRow = Map<String, dynamic>.from(rows.first);
        }
      } catch (_) {}

      bool coreSaved = false;
      if (existingRow != null && existingRow['id'] != null) {
        await _supabase
            .from('users')
            .update(corePayload)
            .or('id.eq.${user.uid},uid.eq.${user.uid}');
        coreSaved = true;
      } else {
        final insertPayload = <String, dynamic>{
          'id': SupabaseService.toUuid(user.uid),
          ...corePayload,
        };
        try {
          await _supabase.from('users').insert(insertPayload);
          coreSaved = true;
        } catch (insertError) {
          debugPrint('[GamerAuthService] insert fallback to upsert: $insertError');
          await _supabase.from('users').upsert(insertPayload);
          coreSaved = true;
        }
      }

      // Best-effort sync to `profiles` table if present
      try {
        await _supabase
            .from('profiles')
            .update({
              'username': cleanUsername,
              'display_name': cleanDisplayName,
              'avatar_url': user.photoUrl,
              'updated_at': DateTime.now().toIso8601String(),
            })
            .eq('id', SupabaseService.toUuid(user.uid));
      } catch (_) {}

      // Best-effort update for optional extended columns (ignore if any column is absent in DB)
      final extendedPayload = <String, dynamic>{
        'favorite_game': resolvedPrimaryGame,
        'selected_game': resolvedPrimaryGame,
        'rank': resolvedPrimaryRank,
        'selected_rank': resolvedPrimaryRank,
        'is_rank_verified': user.isRankVerified,
        'rank_status': user.rankStatus.isNotEmpty ? user.rankStatus : 'none',
        'in_game_name': user.inGameName.trim(),
        'preferred_role': user.preferredRole,
        if (user.gender.trim().isNotEmpty) 'gender': user.gender.trim(),
        if (user.age != null) 'age': user.age,
        if (user.dateOfBirth != null)
          'date_of_birth': user.dateOfBirth!.toIso8601String().split('T').first,
        'updated_at': DateTime.now().toIso8601String(),
      };
      try {
        await _supabase
            .from('users')
            .update(extendedPayload)
            .or('id.eq.${user.uid},uid.eq.${user.uid}');
      } catch (extError) {
        debugPrint('[GamerAuthService] optional extended update note: $extError');
      }

      // Best-effort update for structured per-game rank columns (`primary_game`,
      // `primary_rank`, `game_ranks` JSONB) isolated so missing columns never
      // roll back other profile updates.
      final gameRanksPayload = <String, dynamic>{
        'primary_game': resolvedPrimaryGame,
        'primary_rank': resolvedPrimaryRank,
        'game_ranks': cleanGameRanks,
      };
      try {
        await _supabase
            .from('users')
            .update(gameRanksPayload)
            .or('id.eq.${user.uid},uid.eq.${user.uid}');
      } catch (ranksErr) {
        debugPrint('[GamerAuthService] game_ranks batch update note: $ranksErr');
        for (final entry in gameRanksPayload.entries) {
          try {
            await _supabase
                .from('users')
                .update({entry.key: entry.value})
                .or('id.eq.${user.uid},uid.eq.${user.uid}');
          } catch (_) {}
        }
      }

      if (user.gender.trim().isNotEmpty) {
        try {
          await _supabase
              .from('users')
              .update({'gender': user.gender.trim()})
              .or('id.eq.${user.uid},uid.eq.${user.uid}');
        } catch (_) {}
      }

      if (coreSaved) {
        try {
          final prefs = await SharedPreferences.getInstance();
          if (user.age != null) {
            await prefs.setInt('user_age_${user.uid}', user.age!);
          } else {
            await prefs.remove('user_age_${user.uid}');
          }
          if (user.dateOfBirth != null) {
            await prefs.setString(
              'user_dob_${user.uid}',
              user.dateOfBirth!.toIso8601String().split('T').first,
            );
          } else {
            await prefs.remove('user_dob_${user.uid}');
          }
          if (user.inGameName.trim().isNotEmpty) {
            await prefs.setString('user_ign_${user.uid}', user.inGameName.trim());
          } else {
            await prefs.remove('user_ign_${user.uid}');
          }
          if (user.preferredRole.trim().isNotEmpty) {
            await prefs.setString('user_role_${user.uid}', user.preferredRole.trim());
          }
          if (user.gender.trim().isNotEmpty) {
            await prefs.setString('user_gender_${user.uid}', user.gender.trim());
          }
          await prefs.setString('user_primary_game_${user.uid}', resolvedPrimaryGame);
          await prefs.setString('user_primary_rank_${user.uid}', resolvedPrimaryRank);
          await prefs.setString(
            'user_game_ranks_${user.uid}',
            jsonEncode(cleanGameRanks),
          );
        } catch (_) {}
        final savedUser = user.copyWith(
          username: cleanUsername,
          displayName: cleanDisplayName,
          gameId: cleanGameId,
          inGameName: user.inGameName.trim(),
          preferredRole: user.preferredRole,
          gender: user.gender.trim(),
          favoriteGame: resolvedPrimaryGame,
          selectedGame: resolvedPrimaryGame,
          primaryGame: resolvedPrimaryGame,
          rank: resolvedPrimaryRank,
          selectedRank: resolvedPrimaryRank,
          primaryRank: resolvedPrimaryRank,
          gameRanks: cleanGameRanks,
        );
        currentGamerNotifier.value = savedUser;
        profileLoadErrorNotifier.value = false;
        await _cacheGamerProfile(savedUser);
        unawaited(checkAndAwardWelcomeBonus(user.uid));
      }
      return coreSaved;
    } catch (e) {
      debugPrint('[GamerAuthService] Error saving gamer profile in Supabase: $e');
      rethrow;
    }
  }

  static String _welcomeClaimedPrefsKey(String uid) =>
      'welcome_bonus_claimed_v2_$uid';

  Future<void> _markWelcomeBonusLocallyClaimed(String userId) async {
    _welcomeBonusCheckedUids.add(userId);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_welcomeClaimedPrefsKey(userId), true);
    } catch (_) {}
  }

  /// Awards 1000 G-Coins welcome bonus strictly ONCE per user (idempotent).
  /// 1) Prefers atomic DB RPC `claim_welcome_bonus_once` (PK ledger + advisory lock).
  /// 2) Falls back fail-closed ONLY if the RPC is not yet deployed, verifying
  ///    `users.welcome_bonus_claimed`, `coin_transactions`, and `notifications`
  ///    before granting anything so re-logins or retries never double-grant.
  Future<void> checkAndAwardWelcomeBonus(String userId) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return;
    if (_welcomeBonusCheckedUids.contains(cleanUid) ||
        _welcomeBonusInFlightUids.contains(cleanUid)) {
      return;
    }

    _welcomeBonusInFlightUids.add(cleanUid);
    try {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (prefs.getBool(_welcomeClaimedPrefsKey(cleanUid)) == true) {
          _welcomeBonusCheckedUids.add(cleanUid);
          return;
        }
      } catch (_) {}

      final targetUuid = SupabaseService.toUuid(cleanUid);

      // 1. Atomic server-side claim via RPC (preferred)
      try {
        final dynamic rpcRaw = await _supabase.rpc(
          'claim_welcome_bonus_once',
          params: {'p_user_id': targetUuid},
        );
        if (rpcRaw is Map) {
          final result = Map<String, dynamic>.from(rpcRaw);
          final bool claimed = result['claimed'] == true;
          final bool alreadyClaimed = result['already_claimed'] == true;
          if (claimed || alreadyClaimed) {
            await _markWelcomeBonusLocallyClaimed(cleanUid);
            if (claimed) {
              unawaited(CoinWalletService().getOrCreateWallet(cleanUid));
            }
            return;
          }
          // Unauthenticated/forbidden response: do not fall through and double-grant
          return;
        }
      } catch (rpcErr) {
        final lower = rpcErr.toString().toLowerCase();
        final bool rpcMissing = lower.contains('pgrst202') ||
            lower.contains('42883') ||
            lower.contains('could not find the function') ||
            lower.contains('does not exist');
        if (!rpcMissing) {
          debugPrint('[GamerAuthService] claim_welcome_bonus_once error (aborting fail-closed): $rpcErr');
          return;
        }
      }

      // 2. Fail-closed fallback ONLY when RPC is not yet deployed on Supabase
      final userRow = await _supabase
          .from('users')
          .select('welcome_bonus_claimed, id')
          .eq('id', targetUuid)
          .maybeSingle();

      if (userRow != null && userRow['welcome_bonus_claimed'] == true) {
        await _markWelcomeBonusLocallyClaimed(cleanUid);
        return;
      }

      // Check coin_transactions ledger
      final existingTx = await _supabase
          .from('coin_transactions')
          .select('id')
          .eq('user_id', targetUuid)
          .eq('type', 'welcome_bonus')
          .limit(1);

      if (existingTx.isNotEmpty) {
        try {
          await _supabase
              .from('users')
              .update({'welcome_bonus_claimed': true})
              .eq('id', targetUuid);
        } catch (_) {}
        await _markWelcomeBonusLocallyClaimed(cleanUid);
        return;
      }

      // Check notifications ledger as an extra duplicate guard
      final existingNotif = await _supabase
          .from('notifications')
          .select('id')
          .eq('user_id', targetUuid)
          .eq('type', 'welcome_bonus')
          .limit(1);

      if (existingNotif.isNotEmpty) {
        try {
          await _supabase
              .from('users')
              .update({'welcome_bonus_claimed': true})
              .eq('id', targetUuid);
        } catch (_) {}
        await _markWelcomeBonusLocallyClaimed(cleanUid);
        return;
      }

      // Persist claimed flag first (fail-closed if flag write fails)
      await _supabase
          .from('users')
          .update({'welcome_bonus_claimed': true})
          .eq('id', targetUuid);

      await _markWelcomeBonusLocallyClaimed(cleanUid);

      // Award 1000 G-Coins via CoinWalletService
      await CoinWalletService.updateCoins(
        userId: cleanUid,
        amount: 1000,
        type: 'welcome_bonus',
        title: 'Welcome Bonus',
        description: 'First time signup bonus',
      );

      // Send welcome notification once
      await NotificationService().createNotification(
        userId: cleanUid,
        title: 'Welcome to Gamers ID!',
        body: 'Welcome to Gamers ID! Aapko 1000 G-Coins mile hain!',
        type: 'welcome_bonus',
      );
    } catch (e) {
      debugPrint('[GamerAuthService] checkAndAwardWelcomeBonus error: $e');
    } finally {
      _welcomeBonusInFlightUids.remove(cleanUid);
    }
  }

  /// ✅ FIXED: Fetch any user's profile by UID from Supabase
  /// Pehle `id` se exact match, phir `uid` se fallback, plus `profiles` table avatar enrichment
  Future<GamerUser?> getUserProfile(String uid) async {
    if (uid.isEmpty) return null;

    final cached = _userProfileCache[uid];
    final cachedAt = _userProfileCacheTime[uid];
    if (cached != null &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt).inSeconds < 60) {
      return cached;
    }

    GamerUser? resolvedUser;
    try {
      // 1. Pehle `id` se exact match karo
      final rowsById = await _supabase
          .from('users')
          .select()
          .eq('id', uid)
          .limit(5);

      if (rowsById.isNotEmpty) {
        resolvedUser = GamerUser.fromMap(Map<String, dynamic>.from(rowsById.first), uid);
        for (final r in rowsById) {
          final candidate = GamerUser.fromMap(Map<String, dynamic>.from(r), uid);
          if (resolvedUser!.photoUrl.isEmpty && candidate.photoUrl.isNotEmpty) {
            resolvedUser = resolvedUser.copyWith(photoUrl: candidate.photoUrl);
          }
        }
      }

      // 2. Agar `id` se nahi mila to `uid` se try karo (if column exists)
      if (resolvedUser == null && _hasUsersUidColumn) {
        try {
          final rowsByUid = await _supabase
              .from('users')
              .select()
              .eq('uid', uid)
              .limit(5);

          if (rowsByUid.isNotEmpty) {
            final firstMap = Map<String, dynamic>.from(rowsByUid.first);
            final actualId = (firstMap['id'] ?? uid).toString();
            resolvedUser = GamerUser.fromMap(firstMap, actualId);
          }
        } catch (e) {
          final err = e.toString().toLowerCase();
          if (err.contains('42703') || err.contains('column') || err.contains('does not exist')) {
            _hasUsersUidColumn = false;
          }
        }
      }

      // 3. Fallback / enrichment from `profiles` table if photoUrl is still empty
      if (resolvedUser == null || resolvedUser.photoUrl.isEmpty) {
        try {
          final profRow = await _supabase
              .from('profiles')
              .select()
              .eq('id', SupabaseService.toUuid(uid))
              .maybeSingle();
          if (profRow != null) {
            final profUser = GamerUser.fromMap(Map<String, dynamic>.from(profRow), uid);
            if (resolvedUser == null) {
              resolvedUser = profUser;
            } else if (resolvedUser.photoUrl.isEmpty && profUser.photoUrl.isNotEmpty) {
              resolvedUser = resolvedUser.copyWith(photoUrl: profUser.photoUrl);
            }
          }
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[GamerAuthService] Supabase get user profile error: $e');
    }

    if (resolvedUser != null) {
      _userProfileCache[uid] = resolvedUser;
      _userProfileCacheTime[uid] = DateTime.now();
    }
    return resolvedUser;
  }

  Future<GamerUser?> fetchUserProfile(String uid) => getUserProfile(uid);

  /// Updates profile fields in Supabase
  Future<void> updateProfile({
    String? rank,
    double? kdRatio,
    String? gameId,
    String? bio,
    String? displayName,
    String? photoUrl,
    String? coverUrl,
    String? verificationStatus,
  }) async {
    final uid = currentUid;
    if (uid == null) return;

    final Map<String, dynamic> updates = {};
    if (rank != null) updates['rank'] = rank;
    if (bio != null) updates['bio'] = bio;
    if (displayName != null) updates['display_name'] = displayName;
    if (photoUrl != null) updates['avatar_url'] = photoUrl;
    if (coverUrl != null) updates['cover_url'] = coverUrl;
    if (verificationStatus != null) updates['is_verified'] = verificationStatus == 'verified';

    if (updates.isNotEmpty) {
      updates['updated_at'] = DateTime.now().toIso8601String();
      try {
        await _supabase
            .from('users')
            .update(updates)
            .or('id.eq.$uid,uid.eq.$uid');
        if (photoUrl != null || displayName != null) {
          try {
            await _supabase
                .from('profiles')
                .update({
                  if (photoUrl != null) 'avatar_url': photoUrl,
                  if (displayName != null) 'display_name': displayName,
                })
                .eq('id', SupabaseService.toUuid(uid));
          } catch (_) {}
        }
        await refreshCurrentGamer();
      } catch (e) {
        debugPrint('[GamerAuthService] Error updating profile: $e');
      }
    }
  }

  Stream<GamerUser?> userProfileStream(String uid) => _userProfileStreamInternal(uid).asBroadcastStream();

  Stream<GamerUser?> _userProfileStreamInternal(String uid) async* {
    if (currentGamerNotifier.value != null && currentGamerNotifier.value!.uid == uid) {
      yield currentGamerNotifier.value;
    } else {
      final cached = await _loadCachedGamerProfile(uid);
      if (cached != null) yield cached;
    }
    while (true) {
      final user = await getUserProfile(uid);
      yield user;
      await Future.delayed(const Duration(seconds: 45));
    }
  }

  /// Sign out
  Future<void> logout() async {
    final uidToClear = currentUid ?? currentGamerNotifier.value?.uid ?? '';
    try {
      await NotificationService().clearUserFcmToken(uidToClear);
    } catch (e) {
      debugPrint('[GamerAuthService] clearUserFcmToken error: $e');
    }
    try {
      await _supabase.auth.signOut();
    } catch (e) {
      debugPrint('[GamerAuthService] Supabase signOut error: $e');
    }
    try {
      await SupabaseService.signOut();
    } catch (_) {}
    try {
      await GoogleSignIn(serverClientId: SupabaseService.webClientId)
          .signOut()
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      try {
        await GoogleSignIn().signOut().timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
    if (uidToClear.isNotEmpty) {
      await _clearCachedGamerProfile(uidToClear);
    }
    authUserNotifier.value = null;
    currentGamerNotifier.value = null;
    profileLoadErrorNotifier.value = false;
    isLoadingNotifier.value = false;
    TournamentHostService.instance.resetCurrentUserRole();
  }

  Future<void> signOut() => logout();
}