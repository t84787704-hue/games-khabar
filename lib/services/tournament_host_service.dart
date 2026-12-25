// ===============================================================================
// TOURNAMENT HOST SERVICE — Role-Based Access Control & Host Metadata
// File: lib/services/tournament_host_service.dart
//
// Strictly uses `profiles.role` (completely independent of `is_verified`):
//   - 'tournament_host' -> Can create tournaments, manage own tournaments, HOST badge
//   - 'admin'           -> Can create tournaments & access My Hosted Tournaments
//   - 'user' (default)  -> No host privileges; controls hidden & mutations blocked
// ===============================================================================

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/admin_security.dart';
import 'supabase_service.dart';

class HostProfileInfo {
  final String userId;
  final String displayName;
  final String role;

  const HostProfileInfo({
    required this.userId,
    required this.displayName,
    required this.role,
  });

  bool get isTournamentHost => role == TournamentHostService.roleTournamentHost;
  bool get isAdmin => role == TournamentHostService.roleAdmin;
  bool get isHostOrAdmin => isTournamentHost || isAdmin;
}

class HostRoleUpdateResult {
  final bool success;
  final String? updatedRole;
  final String? errorMessage;
  final bool isRlsDenied;

  const HostRoleUpdateResult({
    required this.success,
    this.updatedRole,
    this.errorMessage,
    this.isRlsDenied = false,
  });
}

class TournamentHostService {
  TournamentHostService._internal();
  static final TournamentHostService instance = TournamentHostService._internal();

  static const String roleUser = 'user';
  static const String roleTournamentHost = 'tournament_host';
  static const String roleAdmin = 'admin';

  /// Live role notifier for the currently signed-in user (from `profiles.role`).
  final ValueNotifier<String> currentUserRoleNotifier =
      ValueNotifier<String>(roleUser);

  String? _lastRoleUserId;
  final Map<String, HostProfileInfo> _hostInfoCache = {};
  final Map<String, DateTime> _hostInfoCacheTime = {};
  static const Duration _hostCacheTtl = Duration(seconds: 60);

  String get currentUserRole => currentUserRoleNotifier.value;

  String get currentUserId =>
      SupabaseService.client.auth.currentUser?.id.trim() ?? '';

  static final RegExp _uuidPattern = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  /// Converts a user ID into a valid PostgreSQL UUID string, or returns null
  /// if it cannot be normalized (prevents 22P02 errors on UUID `profiles.id`).
  static String? _validUuidOrNull(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    if (_uuidPattern.hasMatch(clean)) return clean;
    final converted = SupabaseService.toUuid(clean).trim();
    if (_uuidPattern.hasMatch(converted)) return converted;
    return null;
  }

  static String normalizeRole(dynamic rawRole) {
    final normalized = (rawRole ?? '').toString().trim().toLowerCase();
    if (normalized == roleTournamentHost) return roleTournamentHost;
    if (normalized == roleAdmin) return roleAdmin;
    return roleUser;
  }

  static bool isTournamentHostRole(String? role) {
    return normalizeRole(role) == roleTournamentHost;
  }

  static bool isAdminRole(String? role) {
    return normalizeRole(role) == roleAdmin;
  }

  static bool isHostOrAdminRole(String? role) {
    final norm = normalizeRole(role);
    return norm == roleTournamentHost || norm == roleAdmin;
  }

  /// Fast synchronous check for initial UI rendering (combines cached
  /// `profiles.role` and `AdminSecurity.isAdminUser()`).
  bool get isCurrentUserAdminSync =>
      isAdminRole(currentUserRole) || isAdminUser();

  /// Live Admin verification combining `profiles.role == 'admin'` and
  /// `AdminSecurity.checkIsAdmin()` (`users.is_admin` / owner admin emails).
  Future<bool> isCurrentUserAdmin({bool forceRefresh = true}) async {
    final String uid = currentUserId;
    if (uid.isEmpty) return false;

    final String liveRole = await fetchCurrentUserRole(
      forceRefresh: forceRefresh,
    );
    if (isAdminRole(liveRole)) return true;

    try {
      final bool isAdm = await checkIsAdmin();
      if (isAdm) return true;
    } catch (e) {
      debugPrint('[TournamentHostService] isCurrentUserAdmin check error: $e');
    }
    return false;
  }

  /// Checks whether the signed-in user may create/manage their own hosted
  /// tournaments (`tournament_host` OR `admin`).
  Future<bool> canCurrentUserHostTournaments({bool forceRefresh = true}) async {
    final String uid = currentUserId;
    if (uid.isEmpty) return false;

    final String liveRole = await fetchCurrentUserRole(
      forceRefresh: forceRefresh,
    );
    if (isHostOrAdminRole(liveRole)) return true;

    try {
      return await checkIsAdmin();
    } catch (_) {
      return false;
    }
  }

  /// Clears cached host profile metadata (call on pull-to-refresh or logout).
  void clearHostInfoCache() {
    _hostInfoCache.clear();
    _hostInfoCacheTime.clear();
  }

  /// Resets signed-in user role state immediately (e.g., on sign-out).
  void resetCurrentUserRole() {
    _lastRoleUserId = null;
    if (currentUserRoleNotifier.value != roleUser) {
      currentUserRoleNotifier.value = roleUser;
    }
  }

  /// Fetches the signed-in user's live `profiles.role` directly from Supabase.
  /// Completely independent of `is_verified`. If the role was changed back to
  /// `'user'` (or the user signed out), access is revoked immediately.
  Future<String> fetchCurrentUserRole({bool forceRefresh = true}) async {
    final user = SupabaseService.client.auth.currentUser;
    if (user == null || user.id.trim().isEmpty) {
      resetCurrentUserRole();
      return roleUser;
    }

    final uid = user.id.trim();
    if (_lastRoleUserId != uid) {
      _lastRoleUserId = uid;
      currentUserRoleNotifier.value = roleUser;
    }

    if (!forceRefresh && _lastRoleUserId == uid) {
      return currentUserRoleNotifier.value;
    }

    try {
      final profileUuid = _validUuidOrNull(uid) ?? uid;
      final row = await SupabaseService.client
          .from('profiles')
          .select('role')
          .eq('id', profileUuid)
          .maybeSingle()
          .timeout(const Duration(seconds: 8));

      final resolvedRole =
          row != null ? normalizeRole(row['role']) : roleUser;
      _lastRoleUserId = uid;
      if (currentUserRoleNotifier.value != resolvedRole) {
        currentUserRoleNotifier.value = resolvedRole;
      }
      return resolvedRole;
    } catch (e) {
      debugPrint('[TournamentHostService] fetchCurrentUserRole error: $e');
      // Fail closed if account switched or if error is permission/RLS related
      if (isPermissionOrRlsError(e)) {
        currentUserRoleNotifier.value = roleUser;
        return roleUser;
      }
      return currentUserRoleNotifier.value;
    }
  }

  /// Fetches `profiles.role` for any target user ID (used for Profile HOST badge).
  Future<String> fetchUserRole(String userId) async {
    final profileUuid = _validUuidOrNull(userId);
    if (profileUuid == null) return roleUser;
    try {
      final row = await SupabaseService.client
          .from('profiles')
          .select('role')
          .eq('id', profileUuid)
          .maybeSingle()
          .timeout(const Duration(seconds: 8));
      return row != null ? normalizeRole(row['role']) : roleUser;
    } catch (e) {
      debugPrint('[TournamentHostService] fetchUserRole($userId) error: $e');
      return roleUser;
    }
  }

  /// Batch-fetches live `profiles.role` values for a list of user IDs.
  /// Strictly reads only `id`, `username`, and `role` from `profiles`.
  /// Safely converts IDs to UUIDs so non-UUID IDs never trigger PostgreSQL 22P02 errors.
  Future<Map<String, String>> fetchRolesByUserIds(
    Iterable<String> userIds, {
    Map<String, String>? usernamesByUserId,
  }) async {
    final cleanIds = userIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (cleanIds.isEmpty) return <String, String>{};

    final Map<String, String> roles = {};
    final Map<String, List<String>> uuidToRawIds = {};

    for (final rawId in cleanIds) {
      final uuid = _validUuidOrNull(rawId);
      if (uuid != null) {
        uuidToRawIds.putIfAbsent(uuid.toLowerCase(), () => <String>[]).add(rawId);
      }
    }

    final validUuids = uuidToRawIds.keys.toList();
    // Query in chunks of 50 so large user lists never exceed PostgREST query limits
    for (int i = 0; i < validUuids.length; i += 50) {
      final chunk = validUuids.sublist(
        i,
        (i + 50) > validUuids.length ? validUuids.length : (i + 50),
      );
      try {
        final rows = await SupabaseService.client
            .from('profiles')
            .select('id, role')
            .inFilter('id', chunk)
            .timeout(const Duration(seconds: 8));
        if (rows is Iterable) {
          for (final raw in rows) {
            if (raw is! Map) continue;
            final map = Map<String, dynamic>.from(raw);
            final id = (map['id'] ?? '').toString().trim();
            if (id.isEmpty) continue;
            final role = normalizeRole(map['role']);
            roles[id] = role;
            final mappedRawIds = uuidToRawIds[id.toLowerCase()];
            if (mappedRawIds != null) {
              for (final orig in mappedRawIds) {
                roles[orig] = role;
              }
            }
          }
        }
      } catch (e) {
        debugPrint('[TournamentHostService] fetchRolesByUserIds chunk error: $e');
      }
    }

    // Secondary lookup by username for any user whose `users.id` did not match `profiles.id`
    if (usernamesByUserId != null && usernamesByUserId.isNotEmpty) {
      final Map<String, List<String>> unameLowerToRawIds = {};
      final List<String> missingUsernames = [];
      for (final rawId in cleanIds) {
        if (roles.containsKey(rawId)) continue;
        final uname = (usernamesByUserId[rawId] ?? '').trim();
        if (uname.isEmpty) continue;
        final lower = uname.toLowerCase();
        if (!unameLowerToRawIds.containsKey(lower)) {
          missingUsernames.add(uname);
        }
        unameLowerToRawIds.putIfAbsent(lower, () => <String>[]).add(rawId);
      }

      for (int i = 0; i < missingUsernames.length; i += 50) {
        final chunk = missingUsernames.sublist(
          i,
          (i + 50) > missingUsernames.length ? missingUsernames.length : (i + 50),
        );
        try {
          final rows = await SupabaseService.client
              .from('profiles')
              .select('id, username, role')
              .inFilter('username', chunk)
              .timeout(const Duration(seconds: 8));
          if (rows is Iterable) {
            for (final raw in rows) {
              if (raw is! Map) continue;
              final map = Map<String, dynamic>.from(raw);
              final unameLower =
                  (map['username'] ?? '').toString().trim().toLowerCase();
              if (unameLower.isEmpty) continue;
              final role = normalizeRole(map['role']);
              final mappedRawIds = unameLowerToRawIds[unameLower];
              if (mappedRawIds != null) {
                for (final orig in mappedRawIds) {
                  roles[orig] = role;
                }
              }
            }
          }
        } catch (e) {
          debugPrint(
            '[TournamentHostService] fetchRolesByUserIds username fallback error: $e',
          );
        }
      }
    }

    return roles;
  }

  /// Admin-only toggle for assigning or revoking `'tournament_host'` in `profiles.role`.
  /// - Verifies the signed-in caller is an admin (`profiles.role == 'admin'` or verified admin session).
  /// - Never modifies `profiles.is_verified` or any column other than `role`.
  /// - Never allows modifying accounts whose `profiles.role == 'admin'`.
  /// - Handles Supabase RLS denials and empty-row policy filters cleanly.
  Future<HostRoleUpdateResult> setUserHostRole({
    required String targetUserId,
    String? targetUsername,
    required bool makeHost,
  }) async {
    final cleanTargetId = targetUserId.trim();
    final cleanUsername = (targetUsername ?? '').trim();
    if (cleanTargetId.isEmpty && cleanUsername.isEmpty) {
      return const HostRoleUpdateResult(
        success: false,
        errorMessage: 'Invalid user ID.',
      );
    }

    // 1. Live caller admin verification (profiles.role == 'admin' or verified admin session)
    final callerRole = await fetchCurrentUserRole(forceRefresh: true);
    final bool callerVerifiedAdmin =
        isAdminRole(callerRole) || await checkIsAdmin();
    if (!callerVerifiedAdmin) {
      return const HostRoleUpdateResult(
        success: false,
        isRlsDenied: true,
        errorMessage:
            'Permission denied: Only admins can manage Tournament Host access.',
      );
    }

    try {
      // 2. Locate target profile row in `profiles` (by UUID first, then username fallback)
      Map<String, dynamic>? targetRow;
      final targetUuid = _validUuidOrNull(cleanTargetId);
      if (targetUuid != null) {
        targetRow = await SupabaseService.client
            .from('profiles')
            .select('id, role')
            .eq('id', targetUuid)
            .maybeSingle()
            .timeout(const Duration(seconds: 8));
      }

      if (targetRow == null && cleanUsername.isNotEmpty) {
        targetRow = await SupabaseService.client
            .from('profiles')
            .select('id, role')
            .ilike('username', cleanUsername)
            .limit(1)
            .maybeSingle()
            .timeout(const Duration(seconds: 8));
      }

      if (targetRow == null) {
        return const HostRoleUpdateResult(
          success: false,
          errorMessage: 'User profile not found in profiles table.',
        );
      }

      final resolvedProfileId = (targetRow['id'] ?? '').toString().trim();
      final currentTargetRole = normalizeRole(targetRow['role']);
      if (isAdminRole(currentTargetRole)) {
        return const HostRoleUpdateResult(
          success: false,
          errorMessage: 'Admin accounts cannot be changed.',
        );
      }

      final String nextRole = makeHost ? roleTournamentHost : roleUser;

      // 3. Update ONLY `profiles.role` (never touch `is_verified`) and guard `.neq('role', 'admin')`
      final updatedRow = await SupabaseService.client
          .from('profiles')
          .update({'role': nextRole})
          .eq('id', resolvedProfileId)
          .neq('role', roleAdmin)
          .select('id, role')
          .maybeSingle()
          .timeout(const Duration(seconds: 8));

      if (updatedRow == null) {
        return const HostRoleUpdateResult(
          success: false,
          isRlsDenied: true,
          errorMessage:
              'Permission denied by Supabase RLS policy. Ensure your account has profiles.role = admin and RLS allows admins to update profiles.role.',
        );
      }

      final confirmedRole = normalizeRole(updatedRow['role']);
      if (confirmedRole != nextRole) {
        return const HostRoleUpdateResult(
          success: false,
          isRlsDenied: true,
          errorMessage:
              'Role update was blocked by database policy. Please check your profiles RLS rules.',
        );
      }

      // Invalidate cached host metadata for this user so UI reflects change everywhere
      _hostInfoCache.remove(cleanTargetId);
      _hostInfoCacheTime.remove(cleanTargetId);
      _hostInfoCache.remove(resolvedProfileId);
      _hostInfoCacheTime.remove(resolvedProfileId);

      return HostRoleUpdateResult(
        success: true,
        updatedRole: confirmedRole,
      );
    } catch (e) {
      debugPrint('[TournamentHostService] setUserHostRole($cleanTargetId) error: $e');
      if (isPermissionOrRlsError(e)) {
        return const HostRoleUpdateResult(
          success: false,
          isRlsDenied: true,
          errorMessage:
              'Permission denied by Supabase RLS policy. Only admins can update profiles.role.',
        );
      }
      return HostRoleUpdateResult(
        success: false,
        errorMessage: formatRlsOrActionError(
          e,
          fallbackAction: makeHost ? 'grant Host role' : 'remove Host role',
        ),
      );
    }
  }

  /// Batch-fetches host profile name & role from `profiles` for tournament `created_by` IDs.
  Future<Map<String, HostProfileInfo>> fetchHostInfoByUserIds(
    Iterable<String> userIds, {
    bool forceRefresh = false,
  }) async {
    final cleanIds = userIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (cleanIds.isEmpty) return <String, HostProfileInfo>{};

    final now = DateTime.now();
    final result = <String, HostProfileInfo>{};
    final toFetch = <String>[];

    for (final id in cleanIds) {
      final cached = _hostInfoCache[id];
      final cachedAt = _hostInfoCacheTime[id];
      if (!forceRefresh &&
          cached != null &&
          cachedAt != null &&
          now.difference(cachedAt) < _hostCacheTtl) {
        result[id] = cached;
      } else {
        toFetch.add(id);
      }
    }

    if (toFetch.isEmpty) return result;

    try {
      dynamic rows;
      try {
        rows = await SupabaseService.client
            .from('profiles')
            .select('id, display_name, username, full_name, role')
            .inFilter('id', toFetch)
            .timeout(const Duration(seconds: 8));
      } catch (_) {
        rows = await SupabaseService.client
            .from('profiles')
            .select('id, username, role')
            .inFilter('id', toFetch)
            .timeout(const Duration(seconds: 8));
      }

      if (rows is Iterable) {
        for (final raw in rows) {
          if (raw is! Map) continue;
          final map = Map<String, dynamic>.from(raw);
          final id = (map['id'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final name = _pickBestName(map);
          final role = normalizeRole(map['role']);
          final info = HostProfileInfo(
            userId: id,
            displayName: name,
            role: role,
          );
          _hostInfoCache[id] = info;
          _hostInfoCacheTime[id] = now;
          result[id] = info;
        }
      }

      // If any fetched profile had an empty name, supplement display name from `users`
      // while keeping `role` strictly from `profiles.role`.
      final missingNameIds = toFetch.where((id) {
        final info = result[id];
        return info != null && info.displayName.isEmpty;
      }).toList();

      if (missingNameIds.isNotEmpty) {
        try {
          final userRows = await SupabaseService.client
              .from('users')
              .select('id, display_name, username')
              .inFilter('id', missingNameIds)
              .timeout(const Duration(seconds: 6));
          if (userRows is Iterable) {
            for (final raw in userRows) {
              if (raw is! Map) continue;
              final map = Map<String, dynamic>.from(raw);
              final id = (map['id'] ?? '').toString().trim();
              final existing = result[id];
              if (id.isEmpty || existing == null) continue;
              final fallbackName = _pickBestName(map);
              if (fallbackName.isNotEmpty) {
                final updated = HostProfileInfo(
                  userId: id,
                  displayName: fallbackName,
                  role: existing.role,
                );
                _hostInfoCache[id] = updated;
                _hostInfoCacheTime[id] = now;
                result[id] = updated;
              }
            }
          }
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('[TournamentHostService] fetchHostInfoByUserIds error: $e');
    }

    return result;
  }

  /// Fetches host info for a single tournament `created_by` user ID.
  Future<HostProfileInfo?> fetchHostInfoForUser(
    String userId, {
    bool forceRefresh = false,
  }) async {
    final cleanId = userId.trim();
    if (cleanId.isEmpty) return null;
    final map = await fetchHostInfoByUserIds(
      [cleanId],
      forceRefresh: forceRefresh,
    );
    return map[cleanId];
  }

  static String _pickBestName(Map<String, dynamic> map) {
    for (final key in ['display_name', 'full_name', 'username', 'name']) {
      final v = (map[key] ?? '').toString().trim();
      if (v.isNotEmpty && v.toLowerCase() != 'null') {
        return v;
      }
    }
    return '';
  }

  static bool isPermissionOrRlsError(Object error) {
    if (error is PostgrestException) {
      final code = (error.code ?? '').trim();
      final msg = '${error.message} ${error.details ?? ''}'.toLowerCase();
      if (code == '42501' ||
          code == 'PGRST301' ||
          msg.contains('row-level security') ||
          msg.contains('permission denied') ||
          msg.contains('not authorized') ||
          msg.contains('violates row-level security')) {
        return true;
      }
    }
    final lower = error.toString().toLowerCase();
    return lower.contains('42501') ||
        lower.contains('row-level security') ||
        lower.contains('permission denied') ||
        lower.contains('violates row-level security') ||
        lower.contains('insufficient_privilege') ||
        lower.contains('not authorized');
  }

  static String formatRlsOrActionError(
    Object error, {
    String fallbackAction = 'complete this action',
  }) {
    if (isPermissionOrRlsError(error)) {
      return 'Permission denied: Your Tournament Host access may have changed, or you can only manage tournaments you created.';
    }
    final lower = error.toString().toLowerCase();
    if (lower.contains('socketexception') ||
        lower.contains('clientexception') ||
        lower.contains('timed out') ||
        lower.contains('timeoutexception') ||
        lower.contains('connection reset')) {
      return 'Network interrupted while trying to $fallbackAction. Please try again.';
    }
    if (error is PostgrestException && error.message.trim().isNotEmpty) {
      return 'Could not $fallbackAction: ${error.message.trim()}';
    }
    return 'Could not $fallbackAction. Please try again.';
  }

  /// Verifies live Admin authorization before allowing ANY win proof
  /// approval, rejection, or bulk proof review action.
  ///
  /// Strictly Admin-only: Tournament Hosts and regular users are denied.
  Future<ProofReviewAuthResult> verifyAdminCanReviewAnyProof() async {
    final String uid = currentUserId;
    if (uid.isEmpty) {
      return const ProofReviewAuthResult(
        allowed: false,
        isAdmin: false,
        reviewerLabel: 'User',
        errorMessage: 'Please sign in before reviewing win proofs.',
      );
    }

    final bool adminAllowed = await isCurrentUserAdmin(forceRefresh: true);
    if (adminAllowed) {
      return const ProofReviewAuthResult(
        allowed: true,
        isAdmin: true,
        reviewerLabel: 'Admin',
        enforceCreatedByUid: null,
      );
    }

    final String roleLabel = isTournamentHostRole(currentUserRole)
        ? 'Tournament Host'
        : 'User';
    return ProofReviewAuthResult(
      allowed: false,
      isAdmin: false,
      reviewerLabel: roleLabel,
      errorMessage:
          'Permission denied: Only an Admin can approve or reject win proofs.',
    );
  }

  /// Verifies live Admin authorization before allowing tournament win proof
  /// approval or rejection.
  ///
  /// Strictly Admin-only: Tournament Hosts cannot approve or reject win proofs.
  /// Uploaded win proofs are routed to the Admin review queue.
  Future<ProofReviewAuthResult> verifyCanReviewTournamentProof({
    required String tournamentId,
    String? tournamentCreatedBy,
  }) async {
    final String cleanTournamentId = tournamentId.trim();
    if (cleanTournamentId.isEmpty) {
      return const ProofReviewAuthResult(
        allowed: false,
        isAdmin: false,
        reviewerLabel: 'User',
        errorMessage: 'Invalid tournament ID.',
      );
    }

    return verifyAdminCanReviewAnyProof();
  }
}

class ProofReviewAuthResult {
  final bool allowed;
  final bool isAdmin;
  final String reviewerLabel;
  final String? enforceCreatedByUid;
  final String? errorMessage;

  const ProofReviewAuthResult({
    required this.allowed,
    required this.isAdmin,
    required this.reviewerLabel,
    this.enforceCreatedByUid,
    this.errorMessage,
  });
}
