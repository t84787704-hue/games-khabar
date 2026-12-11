import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/gamer_auth_service.dart';
import '../services/network_resilience_service.dart';
import '../services/supabase_service.dart';

const String _cachedAdminPrefPrefix = 'cached_is_admin_v1_';

Future<bool?> loadCachedIsAdmin(String? userId) async {
  if (userId == null || userId.trim().isEmpty) return null;
  try {
    final prefs = await SharedPreferences.getInstance();
    final key = '$_cachedAdminPrefPrefix${userId.trim()}';
    if (!prefs.containsKey(key)) return null;
    return prefs.getBool(key);
  } catch (_) {
    return null;
  }
}

Future<void> saveCachedIsAdmin(String? userId, bool isAdmin) async {
  if (userId == null || userId.trim().isEmpty) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('$_cachedAdminPrefPrefix${userId.trim()}', isAdmin);
  } catch (_) {}
}

/// In-memory Admin Session manager to synchronize with Supabase Authentication
class AdminSession {
  static bool _isLoggedIn = false;
  static String? _adminEmail;

  static bool get isLoggedIn {
    try {
      final user = GamerAuthService().currentUser;
      return (user != null) || _isLoggedIn;
    } catch (_) {
      return _isLoggedIn;
    }
  }

  static String? get adminEmail {
    try {
      return GamerAuthService().currentUser?.email ?? _adminEmail;
    } catch (_) {
      return _adminEmail;
    }
  }

  static void setLoggedIn(String email) {
    _isLoggedIn = true;
    _adminEmail = email.trim();
  }

  static void logout() {
    _isLoggedIn = false;
    _adminEmail = null;
    try {
      GamerAuthService().signOut();
    } catch (_) {}
  }
}

/// Fallback email-based admin check (owner)
bool isEmailAdmin(String? email) {
  if (email == null) return false;
  final e = email.trim().toLowerCase();
  return e == 'tufailm483@gmail.com' || e == 'raffayhardwarecompany@gmail.com';
}

/// Primary admin check — reads `is_admin` from Supabase users table.
/// Priority: is_admin column > owner email fallback.
/// On transient network failures, falls back to the last cached admin status.
Future<bool> checkIsAdmin() async {
  final sbUser = SupabaseService.client.auth.currentUser;
  final authUser = GamerAuthService().currentUser;
  final activeUid = sbUser?.id ?? authUser?.id;

  if (isEmailAdmin(sbUser?.email) || isEmailAdmin(authUser?.email)) {
    await saveCachedIsAdmin(activeUid, true);
    return true;
  }

  try {
    // 1. Check Supabase Auth current user
    if (sbUser != null) {
      final userData = await NetworkResilienceService.instance.runWithRetry(
        () => SupabaseService.query(
          'users',
          select: 'is_admin,email',
          filters: {'id': 'eq.${sbUser.id}'},
          limit: 1,
        ),
        timeout: const Duration(seconds: 8),
        maxAttempts: 2,
        updateBannerState: false,
      );
      if (userData.isNotEmpty) {
        final data = userData.first;
        final isAdm = data['is_admin'] == true ||
            isEmailAdmin(data['email']?.toString());
        await saveCachedIsAdmin(sbUser.id, isAdm);
        return isAdm;
      }
    }

    // 2. Fallback to GamerAuthService current user
    if (authUser != null) {
      final userData = await NetworkResilienceService.instance.runWithRetry(
        () => SupabaseService.query(
          'users',
          select: 'is_admin,email',
          filters: {'uid': 'eq.${authUser.id}'},
          limit: 1,
        ),
        timeout: const Duration(seconds: 8),
        maxAttempts: 2,
        updateBannerState: false,
      );
      if (userData.isNotEmpty) {
        final data = userData.first;
        final isAdm = data['is_admin'] == true ||
            isEmailAdmin(data['email']?.toString());
        await saveCachedIsAdmin(authUser.id, isAdm);
        return isAdm;
      }
    }
  } catch (e) {
    debugPrint('[AdminSecurity] checkIsAdmin error: $e');
    // Preserve last known admin flag on network failure instead of dropping Admin tab
    final cached = await loadCachedIsAdmin(activeUid);
    if (cached != null) return cached;
  }

  final cached = await loadCachedIsAdmin(activeUid);
  return cached ?? false;
}

/// Synchronous version for quick UI checks (uses cached session)
bool isAdminUser({Map<String, dynamic>? userDocData, bool? docIsAdmin}) {
  try {
    if (docIsAdmin == true) return true;
    if (userDocData != null &&
        (userDocData['is_admin'] == true || userDocData['isAdmin'] == true)) {
      return true;
    }
    final user = GamerAuthService().currentUser;
    if (user != null && isEmailAdmin(user.email)) return true;
  } catch (_) {}
  return false;
}

/// Realtime stream of current user's admin state.
/// Emits only when an actual user row is present — skips empty transient snapshots
/// so unstable connections never hide the Admin tab.
Stream<bool> watchIsAdmin() {
  try {
    final sbUser = SupabaseService.client.auth.currentUser;
    if (sbUser == null) return const Stream<bool>.empty();

    if (isEmailAdmin(sbUser.email)) {
      return Stream.value(true);
    }

    return SupabaseService.client
        .from('users')
        .stream(primaryKey: ['id'])
        .eq('id', sbUser.id)
        .where((rows) => rows.isNotEmpty)
        .map((rows) {
      final data = rows.first;
      final isAdm = data['is_admin'] == true ||
          data['isAdmin'] == true ||
          isEmailAdmin(data['email']?.toString());
      saveCachedIsAdmin(sbUser.id, isAdm);
      return isAdm;
    });
  } catch (e) {
    return const Stream<bool>.empty();
  }
}

/// Confirmation dialog before performing admin actions
Future<bool> promptAdminPinDialog(BuildContext context) async {
  final ok = await checkIsAdmin();
  if (!ok) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          backgroundColor: Color(0xFFFF4655),
          behavior: SnackBarBehavior.floating,
          content: Text(
            'Access Denied - Please login as Admin first',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
        ),
      );
    }
    return false;
  }
  return true;
}