// ===============================================================================
// Profile / Settings & Preferences Screen — Full Multi-Language Support
// File: lib/screens/profile_screen.dart
// ===============================================================================

import 'package:flutter/material.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/supabase_service.dart';
import '../utils/admin_security.dart';
import '../services/theme_service.dart';
import '../services/language_service.dart';
import 'admin_login_screen.dart';
import 'saved_news_screen.dart';
import 'about_us_screen.dart';
import 'contact_us_screen.dart';
import 'privacy_policy_screen.dart';
import 'follow_us_screen.dart';
import '../constants/gamer_theme.dart';
import '../services/gamer_auth_service.dart';
import '../services/coin_wallet_service.dart';
import '../services/wallet_repository.dart';
import '../models/gamer_user_model.dart';
import 'verification_screen.dart';
import '../widgets/coin_history_sheet.dart';
import 'coin_wallet_screen.dart';
import 'blocked_users_screen.dart';
import 'gamer_download_data_screen.dart';
import 'gamer_terms_of_service_screen.dart';
import 'gamer_delete_account_screen.dart';
import 'gamer_auth_screen.dart';
import '../services/app_share_service.dart';
import '../services/direct_message_service.dart';
import 'gamer_profile_screen.dart';
import '../services/gamer_social_service.dart';
import '../services/notification_service.dart';
import '../widgets/gamer_avatar.dart';
import '../services/tournament_host_service.dart';
import '../widgets/tournament_host_badge.dart';
import 'my_hosted_tournaments_screen.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  bool _gamingNewsAlerts = true;
  String _currentUserRole = TournamentHostService.roleUser;

  Color get neonGreen => ThemeService.primaryGreen;
  Color get bgDark => ThemeService.bg;
  Color get cardDark => ThemeService.card;
  Color get cardDark2 => ThemeService.cardSecondary;
  Color get borderDark => ThemeService.border;
  Color get alertRed => const Color(0xFFFF4655);
  Color get textWhite => ThemeService.textPrimary;
  Color get textGray => ThemeService.textSecondary;

  bool get _isCurrentAdminSafe {
    try {
      final curEmail = SupabaseService.client.auth.currentUser?.email?.toLowerCase().trim() ?? '';
      if (curEmail == 'tufailm483@gmail.com' || curEmail == 'raffayhardwarecompany@gmail.com') return true;
      return isAdminUser();
    } catch (_) {
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    _currentUserRole =
        TournamentHostService.instance.currentUserRoleNotifier.value;
    TournamentHostService.instance.currentUserRoleNotifier
        .addListener(_onHostRoleChanged);
    _refreshHostRole();
    _loadSettings();
    WalletRepository.instance.refreshForCurrentUser();
    final uid = GamerAuthService().currentUid ?? '';
    if (uid.isNotEmpty) {
      CoinWalletService().getOrCreateWallet(uid);
    }
  }

  @override
  void dispose() {
    TournamentHostService.instance.currentUserRoleNotifier
        .removeListener(_onHostRoleChanged);
    super.dispose();
  }

  void _onHostRoleChanged() {
    if (!mounted) return;
    final nextRole =
        TournamentHostService.instance.currentUserRoleNotifier.value;
    if (_currentUserRole != nextRole) {
      setState(() => _currentUserRole = nextRole);
    }
  }

  Future<void> _refreshHostRole() async {
    final role = await TournamentHostService.instance
        .fetchCurrentUserRole(forceRefresh: true);
    if (!mounted) return;
    if (_currentUserRole != role) {
      setState(() => _currentUserRole = role);
    }
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() {
        _gamingNewsAlerts = prefs.getBool('gaming_news_alerts') ?? true;
      });
    }
  }

  Stream<List<Map<String, dynamic>>> _getUserCoinsStream() {
    try {
      final uid = GamerAuthService().currentUid;
      if (uid != null && uid.isNotEmpty) {
        return SupabaseService.client
            .from('users')
            .stream(primaryKey: ['id'])
            .eq('id', uid)
            .handleError((e) {
              debugPrint('[ProfileScreen] user coins stream error: $e');
            });
      }
    } catch (e) {
      debugPrint('[ProfileScreen] _getUserCoinsStream init error: $e');
    }
    return const Stream.empty();
  }

  Future<void> _openAdminDashboard() async {
    final verified = await promptAdminPinDialog(context);
    if (!verified) return;
    if (!mounted) return;
    Navigator.pushNamed(context, '/admin-dashboard');
  }

  void _confirmSignOut() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: cardDark,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'log_out'.tr(),
          style: TextStyle(color: textWhite, fontWeight: FontWeight.bold),
        ),
        content: Text(
          'log_out_confirm'.tr(),
          style: TextStyle(color: textGray),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(
              'btn_cancel'.tr(),
              style: TextStyle(color: textGray),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: alertRed,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: () async {
              Navigator.pop(ctx);
              AdminSession.logout();
              TournamentHostService.instance.resetCurrentUserRole();
              await GamerAuthService().signOut();
              if (mounted) {
                Navigator.of(context).pushAndRemoveUntil(
                  MaterialPageRoute(builder: (_) => const GamerAuthScreen()),
                  (route) => false,
                );
              }
            },
            child: Text(
              'log_out'.tr(),
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  bool _parsePrivacyBool(dynamic val, {required bool defaultValue}) {
    if (val == null) return defaultValue;
    if (val is bool) return val;
    if (val is num) return val != 0;
    if (val is String) {
      final s = val.trim().toLowerCase();
      if (s == 'true' || s == '1' || s == 't' || s == 'yes') return true;
      if (s == 'false' || s == '0' || s == 'f' || s == 'no') return false;
    }
    return defaultValue;
  }

  void _showPrivacySettingsSheet() {
    final currentUser = SupabaseService.client.auth.currentUser;
    final String currentUserId =
        currentUser?.id ?? (GamerAuthService().currentUid ?? '');
    final meta = currentUser?.userMetadata ?? {};
    final privacy = (meta['privacy_settings'] is Map)
        ? Map<String, dynamic>.from(meta['privacy_settings'])
        : <String, dynamic>{};
    final currentGamer = GamerAuthService().currentGamer;

    bool isPrivate = _parsePrivacyBool(
      privacy['is_private'] ?? currentGamer?.isPrivate,
      defaultValue: false,
    );
    bool showUid = _parsePrivacyBool(
      privacy['show_game_uid'] ?? currentGamer?.showGameUid,
      defaultValue: true,
    );
    bool showStats = _parsePrivacyBool(
      privacy['show_match_stats'] ?? currentGamer?.showMatchStats,
      defaultValue: true,
    );
    bool showSquad = _parsePrivacyBool(
      privacy['show_squad'] ??
          privacy['show_followers'] ??
          currentGamer?.showSquad,
      defaultValue: true,
    );
    bool showAllies = _parsePrivacyBool(
      privacy['show_allies'] ??
          privacy['show_following'] ??
          currentGamer?.showAllies,
      defaultValue: true,
    );
    bool allowChallenges = _parsePrivacyBool(
      privacy['allow_challenges'] ?? currentGamer?.allowChallenges,
      defaultValue: true,
    );
    bool showGcoinsBalance = _parsePrivacyBool(
      privacy['show_gcoins_balance'] ?? currentGamer?.showGcoinsBalance,
      defaultValue: true,
    );
    bool showMainGameRank = _parsePrivacyBool(
      privacy['show_main_game_rank'] ?? currentGamer?.showMainGameRank,
      defaultValue: true,
    );
    bool showOnlineLastSeen = _parsePrivacyBool(
      privacy['show_online_last_seen'] ?? currentGamer?.showOnlineLastSeen,
      defaultValue: true,
    );
    bool allowDirectMessages = _parsePrivacyBool(
      privacy['allow_direct_messages'] ?? currentGamer?.allowDirectMessages,
      defaultValue: true,
    );

    bool isSaving = false;
    bool didFetchInitial = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          if (!didFetchInitial) {
            didFetchInitial = true;
            Future<void>(() async {
              if (currentUserId.isEmpty) return;
              try {
                Map<String, dynamic>? row;
                try {
                  row = await SupabaseService.client
                      .from('profiles')
                      .select(
                        'is_private, show_game_uid, show_match_stats, show_squad, show_allies, allow_challenges, show_gcoins_balance, show_main_game_rank, show_online_last_seen, allow_direct_messages',
                      )
                      .eq('id', currentUserId)
                      .maybeSingle();
                } catch (_) {
                  row = await SupabaseService.client
                      .from('profiles')
                      .select()
                      .eq('id', currentUserId)
                      .maybeSingle();
                }

                Map<String, dynamic>? userRow;
                try {
                  userRow = await SupabaseService.client
                      .from('users')
                      .select()
                      .or('id.eq.$currentUserId,uid.eq.$currentUserId')
                      .maybeSingle();
                } catch (_) {}

                final rowPriv = (row != null && row['privacy_settings'] is Map)
                    ? Map<String, dynamic>.from(row['privacy_settings'])
                    : <String, dynamic>{};
                final userPriv =
                    (userRow != null && userRow['privacy_settings'] is Map)
                        ? Map<String, dynamic>.from(userRow['privacy_settings'])
                        : <String, dynamic>{};

                dynamic pickKey(String key, [String? altKey]) {
                  if (row != null && row[key] != null) return row[key];
                  if (altKey != null && row != null && row[altKey] != null) {
                    return row[altKey];
                  }
                  if (rowPriv[key] != null) return rowPriv[key];
                  if (altKey != null && rowPriv[altKey] != null) {
                    return rowPriv[altKey];
                  }
                  if (userRow != null && userRow[key] != null) {
                    return userRow[key];
                  }
                  if (altKey != null &&
                      userRow != null &&
                      userRow[altKey] != null) {
                    return userRow[altKey];
                  }
                  if (userPriv[key] != null) return userPriv[key];
                  if (altKey != null && userPriv[altKey] != null) {
                    return userPriv[altKey];
                  }
                  if (privacy[key] != null) return privacy[key];
                  if (altKey != null && privacy[altKey] != null) {
                    return privacy[altKey];
                  }
                  return null;
                }

                if ((row != null || userRow != null) && sheetCtx.mounted) {
                  setSheetState(() {
                    isPrivate = _parsePrivacyBool(
                      pickKey('is_private'),
                      defaultValue: isPrivate,
                    );
                    showUid = _parsePrivacyBool(
                      pickKey('show_game_uid', 'is_uid_public'),
                      defaultValue: showUid,
                    );
                    showStats = _parsePrivacyBool(
                      pickKey('show_match_stats'),
                      defaultValue: showStats,
                    );
                    showSquad = _parsePrivacyBool(
                      pickKey('show_squad', 'show_followers'),
                      defaultValue: showSquad,
                    );
                    showAllies = _parsePrivacyBool(
                      pickKey('show_allies', 'show_following'),
                      defaultValue: showAllies,
                    );
                    allowChallenges = _parsePrivacyBool(
                      pickKey('allow_challenges'),
                      defaultValue: allowChallenges,
                    );
                    showGcoinsBalance = _parsePrivacyBool(
                      pickKey('show_gcoins_balance', 'is_coins_public'),
                      defaultValue: showGcoinsBalance,
                    );
                    showMainGameRank = _parsePrivacyBool(
                      pickKey('show_main_game_rank', 'is_rank_public'),
                      defaultValue: showMainGameRank,
                    );
                    showOnlineLastSeen = _parsePrivacyBool(
                      pickKey('show_online_last_seen'),
                      defaultValue: showOnlineLastSeen,
                    );
                    allowDirectMessages = _parsePrivacyBool(
                      pickKey('allow_direct_messages'),
                      defaultValue: allowDirectMessages,
                    );
                  });
                }
              } catch (e) {
                debugPrint(
                    '[ProfileScreen] Error fetching privacy settings: $e');
              }
            });
          }

          return Container(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.88,
            ),
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            decoration: BoxDecoration(
              color: ThemeService.card,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(20)),
              border: Border.all(color: ThemeService.border),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: ThemeService.border,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1877F2).withOpacity(0.15),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(Icons.lock_rounded,
                            color: Color(0xFF1877F2), size: 22),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'privacy_settings'.tr(),
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                            Text(
                              'privacy_settings_sub'.tr(),
                              style: TextStyle(
                                  color: ThemeService.textSecondary,
                                  fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Divider(color: ThemeService.border, height: 1),

                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeColor: const Color(0xFF1877F2),
                    title: Text(
                      'private_profile'.tr(),
                      style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14),
                    ),
                    subtitle: Text(
                      'private_profile_sub'.tr(),
                      style: TextStyle(
                          color: ThemeService.textSecondary, fontSize: 11.5),
                    ),
                    value: isPrivate,
                    onChanged: isSaving
                        ? null
                        : (val) => setSheetState(() => isPrivate = val),
                  ),
                  Divider(color: ThemeService.border, height: 1),

                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeColor: const Color(0xFF1877F2),
                    title: Text(
                      'show_game_uid'.tr(),
                      style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14),
                    ),
                    subtitle: Text(
                      'show_game_uid_sub'.tr(),
                      style: TextStyle(
                          color: ThemeService.textSecondary, fontSize: 11.5),
                    ),
                    value: showUid,
                    onChanged: isSaving
                        ? null
                        : (val) => setSheetState(() => showUid = val),
                  ),
                  Divider(color: ThemeService.border, height: 1),

                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeColor: const Color(0xFF1877F2),
                    title: Text(
                      'show_match_stats'.tr(),
                      style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14),
                    ),
                    subtitle: Text(
                      'show_match_stats_sub'.tr(),
                      style: TextStyle(
                          color: ThemeService.textSecondary, fontSize: 11.5),
                    ),
                    value: showStats,
                    onChanged: isSaving
                        ? null
                        : (val) => setSheetState(() => showStats = val),
                  ),
                  Divider(color: ThemeService.border, height: 1),

                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeColor: const Color(0xFF1877F2),
                    title: Text(
                      'show_squad'.tr(),
                      style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14),
                    ),
                    subtitle: Text(
                      'show_squad_sub'.tr(),
                      style: TextStyle(
                          color: ThemeService.textSecondary, fontSize: 11.5),
                    ),
                    value: showSquad,
                    onChanged: isSaving
                        ? null
                        : (val) => setSheetState(() => showSquad = val),
                  ),
                  Divider(color: ThemeService.border, height: 1),

                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeColor: const Color(0xFF1877F2),
                    title: Text(
                      'show_allies'.tr(),
                      style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14),
                    ),
                    subtitle: Text(
                      'show_allies_sub'.tr(),
                      style: TextStyle(
                          color: ThemeService.textSecondary, fontSize: 11.5),
                    ),
                    value: showAllies,
                    onChanged: isSaving
                        ? null
                        : (val) => setSheetState(() => showAllies = val),
                  ),
                  Divider(color: ThemeService.border, height: 1),

                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeColor: const Color(0xFF1877F2),
                    title: Text(
                      'allow_challenges'.tr(),
                      style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14),
                    ),
                    subtitle: Text(
                      'allow_challenges_sub'.tr(),
                      style: TextStyle(
                          color: ThemeService.textSecondary, fontSize: 11.5),
                    ),
                    value: allowChallenges,
                    onChanged: isSaving
                        ? null
                        : (val) => setSheetState(() => allowChallenges = val),
                  ),
                  Divider(color: ThemeService.border, height: 1),

                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeColor: const Color(0xFF1877F2),
                    title: Text(
                      'Show G-Coins Balance',
                      style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14),
                    ),
                    subtitle: Text(
                      'Display your G-Coins balance on profile and About tab',
                      style: TextStyle(
                          color: ThemeService.textSecondary, fontSize: 11.5),
                    ),
                    value: showGcoinsBalance,
                    onChanged: isSaving
                        ? null
                        : (val) => setSheetState(() => showGcoinsBalance = val),
                  ),
                  Divider(color: ThemeService.border, height: 1),

                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeColor: const Color(0xFF1877F2),
                    title: Text(
                      'Show Main Game & Rank',
                      style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14),
                    ),
                    subtitle: Text(
                      'Display your primary game and rank badge on profile',
                      style: TextStyle(
                          color: ThemeService.textSecondary, fontSize: 11.5),
                    ),
                    value: showMainGameRank,
                    onChanged: isSaving
                        ? null
                        : (val) => setSheetState(() => showMainGameRank = val),
                  ),
                  Divider(color: ThemeService.border, height: 1),

                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeColor: const Color(0xFF1877F2),
                    title: Text(
                      'Show Online & Last Seen Status',
                      style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 14),
                    ),
                    subtitle: Text(
                      'Show when you are online or your last seen time',
                      style: TextStyle(
                          color: ThemeService.textSecondary, fontSize: 11.5),
                    ),
                    value: showOnlineLastSeen,
                    onChanged: isSaving
                        ? null
                        : (val) =>
                            setSheetState(() => showOnlineLastSeen = val),
                  ),
                  const SizedBox(height: 18),

                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF1877F2),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                      onPressed: isSaving
                          ? null
                          : () async {
                              setSheetState(() => isSaving = true);
                              final existingDmPerms = currentUserId.isNotEmpty
                                  ? await DirectMessageService()
                                      .getOwnerPerUserDmPermissions(
                                          currentUserId)
                                  : <String, bool>{};
                              if (currentUserId.isNotEmpty) {
                                DirectMessageService().cacheShowOnlineLastSeen(
                                  currentUserId,
                                  showOnlineLastSeen,
                                );
                              }
                              final base6Columns = <String, dynamic>{
                                'is_private': isPrivate,
                                'show_game_uid': showUid,
                                'show_match_stats': showStats,
                                'show_squad': showSquad,
                                'show_allies': showAllies,
                                'allow_challenges': allowChallenges,
                              };
                              final all10Columns = <String, dynamic>{
                                ...base6Columns,
                                'show_gcoins_balance': showGcoinsBalance,
                                'show_main_game_rank': showMainGameRank,
                                'show_online_last_seen': showOnlineLastSeen,
                                'allow_direct_messages': allowDirectMessages,
                              };
                              final metaUpdated = <String, dynamic>{
                                ...all10Columns,
                                'show_followers': showSquad,
                                'show_following': showAllies,
                                'is_coins_public': showGcoinsBalance,
                                'is_rank_public': showMainGameRank,
                                'is_game_public': showMainGameRank,
                                'is_uid_public': showUid,
                                'dm_user_permissions': existingDmPerms,
                              };

                              try {
                                if (currentUserId.isNotEmpty) {
                                  // 1. Update public.profiles with all 10 privacy columns (fallback to base 6 + privacy_settings JSON if schema hasn't added the 4 new columns yet)
                                  bool updatedAll10OnProfiles = false;
                                  try {
                                    final updatedRows = await SupabaseService
                                        .client
                                        .from('profiles')
                                        .update(all10Columns)
                                        .eq('id', currentUserId)
                                        .select('id');
                                    if ((updatedRows as List).isEmpty) {
                                      await SupabaseService.client
                                          .from('profiles')
                                          .upsert({
                                        'id': currentUserId,
                                        ...all10Columns,
                                      });
                                    }
                                    updatedAll10OnProfiles = true;
                                  } catch (_) {
                                    try {
                                      final updatedRows = await SupabaseService
                                          .client
                                          .from('profiles')
                                          .update(base6Columns)
                                          .eq('id', currentUserId)
                                          .select('id');
                                      if ((updatedRows as List).isEmpty) {
                                        await SupabaseService.client
                                            .from('profiles')
                                            .upsert({
                                          'id': currentUserId,
                                          ...base6Columns,
                                        });
                                      }
                                    } catch (_) {}
                                    // Best-effort individual column updates on profiles
                                    for (final entry in <String, dynamic>{
                                      ...all10Columns,
                                      'privacy_settings': metaUpdated,
                                    }.entries) {
                                      try {
                                        await SupabaseService.client
                                            .from('profiles')
                                            .update({entry.key: entry.value})
                                            .eq('id', currentUserId);
                                      } catch (_) {}
                                    }
                                  }

                                  if (updatedAll10OnProfiles) {
                                    try {
                                      await SupabaseService.client
                                          .from('profiles')
                                          .update({
                                            'privacy_settings': metaUpdated,
                                          })
                                          .eq('id', currentUserId);
                                    } catch (_) {}
                                  }

                                  // 2. Mirror to public.users table best-effort
                                  try {
                                    await SupabaseService.client
                                        .from('users')
                                        .update({
                                      ...all10Columns,
                                      'show_followers': showSquad,
                                      'show_following': showAllies,
                                      'is_coins_public': showGcoinsBalance,
                                      'is_rank_public': showMainGameRank,
                                      'is_game_public': showMainGameRank,
                                      'is_uid_public': showUid,
                                      if (!showOnlineLastSeen)
                                        'is_online': false,
                                    }).or(
                                            'id.eq.$currentUserId,uid.eq.$currentUserId');
                                  } catch (_) {
                                    for (final payload
                                        in <Map<String, dynamic>>[
                                      {
                                        ...base6Columns,
                                        'show_followers': showSquad,
                                        'show_following': showAllies,
                                      },
                                      {
                                        'is_private': isPrivate,
                                        'show_followers': showSquad,
                                        'show_following': showAllies,
                                      },
                                      {
                                        'privacy_settings': metaUpdated,
                                      },
                                      {
                                        'is_coins_public': showGcoinsBalance,
                                        'is_rank_public': showMainGameRank,
                                        'is_game_public': showMainGameRank,
                                        'is_uid_public': showUid,
                                      },
                                      {
                                        'show_gcoins_balance':
                                            showGcoinsBalance,
                                        'show_main_game_rank': showMainGameRank,
                                        'show_online_last_seen':
                                            showOnlineLastSeen,
                                        'allow_direct_messages':
                                            allowDirectMessages,
                                      },
                                    ]) {
                                      try {
                                        await SupabaseService.client
                                            .from('users')
                                            .update(payload)
                                            .or(
                                              'id.eq.$currentUserId,uid.eq.$currentUserId',
                                            );
                                      } catch (_) {}
                                    }
                                    for (final entry in <String, dynamic>{
                                      ...all10Columns,
                                      'show_followers': showSquad,
                                      'show_following': showAllies,
                                      'is_coins_public': showGcoinsBalance,
                                      'is_rank_public': showMainGameRank,
                                      'is_game_public': showMainGameRank,
                                      'is_uid_public': showUid,
                                      'privacy_settings': metaUpdated,
                                    }.entries) {
                                      try {
                                        await SupabaseService.client
                                            .from('users')
                                            .update({entry.key: entry.value})
                                            .or(
                                              'id.eq.$currentUserId,uid.eq.$currentUserId',
                                            );
                                      } catch (_) {}
                                    }
                                  }

                                  // 3. If show_online_last_seen was disabled, immediately set user offline in DB
                                  if (!showOnlineLastSeen) {
                                    try {
                                      await SupabaseService.client
                                          .from('profiles')
                                          .update({'is_online': false})
                                          .eq('id', currentUserId);
                                    } catch (_) {}
                                    try {
                                      await SupabaseService.client
                                          .from('users')
                                          .update({'is_online': false})
                                          .or(
                                            'id.eq.$currentUserId,uid.eq.$currentUserId',
                                          );
                                    } catch (_) {}
                                  }
                                }

                                try {
                                  await SupabaseService.client.auth.updateUser(
                                    UserAttributes(
                                      data: {
                                        ...meta,
                                        'privacy_settings': metaUpdated,
                                      },
                                    ),
                                  );
                                } catch (_) {}

                                GamerProfileScreen.invalidateProfileCache(
                                  currentUserId,
                                );

                                final existingGamer =
                                    GamerAuthService().currentGamer;
                                if (existingGamer != null) {
                                  GamerAuthService().currentGamerNotifier.value =
                                      existingGamer.copyWith(
                                    isPrivate: isPrivate,
                                    showGameUid: showUid,
                                    showMatchStats: showStats,
                                    showSquad: showSquad,
                                    showAllies: showAllies,
                                    allowChallenges: allowChallenges,
                                    showGcoinsBalance: showGcoinsBalance,
                                    showMainGameRank: showMainGameRank,
                                    showOnlineLastSeen: showOnlineLastSeen,
                                    allowDirectMessages: allowDirectMessages,
                                    isFollowersPublic: showSquad,
                                    isFollowingPublic: showAllies,
                                    isCoinsPublic: showGcoinsBalance,
                                    isRankPublic: showMainGameRank,
                                    isGamePublic: showMainGameRank,
                                    isUidPublic: showUid,
                                    isOnline: showOnlineLastSeen
                                        ? existingGamer.isOnline
                                        : false,
                                  );
                                }

                                if (sheetCtx.mounted) {
                                  Navigator.pop(sheetCtx);
                                }
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                          'privacy_settings_updated'.tr()),
                                      backgroundColor: const Color(0xFF00FF88),
                                      behavior: SnackBarBehavior.floating,
                                    ),
                                  );
                                }
                              } catch (e) {
                                debugPrint(
                                    'Error updating privacy settings: $e');
                                if (sheetCtx.mounted) {
                                  setSheetState(() => isSaving = false);
                                }
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                          'Failed to save privacy settings: $e'),
                                      backgroundColor: const Color(0xFFFF4655),
                                      behavior: SnackBarBehavior.floating,
                                    ),
                                  );
                                }
                              }
                            },
                      child: isSaving
                          ? const SizedBox(
                              height: 18,
                              width: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.2,
                                color: Colors.white,
                              ),
                            )
                          : Text(
                              'save_settings'.tr(),
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 14),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _openManageFriendAndTeamDmSheet(
    BuildContext context,
    String currentUserId,
  ) async {
    final effectiveOwnerId = currentUserId.trim().isNotEmpty
        ? currentUserId.trim()
        : (GamerAuthService().currentUid ?? '');
    if (effectiveOwnerId.isEmpty) return;

    final ownerUuid = SupabaseService.toUuid(effectiveOwnerId).toLowerCase();
    final socialService = GamerSocialService();
    final dmService = DirectMessageService();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: ThemeService.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        bool isLoading = true;
        final List<GamerUser> eligibleUsers = [];
        final Map<String, String> relationLabels = {};
        Map<String, bool> dmPerms = {};
        bool initialized = false;

        Future<void> loadFriendsAndTeammates(StateSetter setModalState) async {
          try {
            final results = await Future.wait<dynamic>([
              socialService.getSquadMembers(effectiveOwnerId),
              socialService.getAllies(effectiveOwnerId),
              dmService.getOwnerPerUserDmPermissions(
                effectiveOwnerId,
                forceRefresh: true,
              ),
            ]);

            final squad = results[0] as List<GamerUser>;
            final allies = results[1] as List<GamerUser>;
            dmPerms = Map<String, bool>.from(results[2] as Map<String, bool>);

            final Map<String, GamerUser> byUuid = {};
            for (final u in [...squad, ...allies]) {
              final uUuid = SupabaseService.toUuid(u.uid).toLowerCase();
              if (uUuid.isEmpty || uUuid == ownerUuid) continue;
              byUuid[uUuid] = u;
              relationLabels[uUuid] = 'Friend / Ally';
            }

            // Also fetch team members sharing any team with ownerUuid
            try {
              final teamMemberIds = <String>{};
              final tmRows = await SupabaseService.client
                  .from('team_members')
                  .select('team_id')
                  .eq('user_id', ownerUuid)
                  .timeout(const Duration(seconds: 5));
              final myTeamIds = (tmRows as List)
                  .map((r) => (r['team_id'] ?? '').toString().trim())
                  .where((id) => id.isNotEmpty)
                  .toSet()
                  .toList();
              if (myTeamIds.isNotEmpty) {
                final teammateRows = await SupabaseService.client
                    .from('team_members')
                    .select('user_id')
                    .inFilter('team_id', myTeamIds)
                    .timeout(const Duration(seconds: 5));
                for (final r in (teammateRows as List)) {
                  final uid = SupabaseService.toUuid(
                    (r['user_id'] ?? '').toString(),
                  ).toLowerCase();
                  if (uid.isNotEmpty && uid != ownerUuid) {
                    teamMemberIds.add(uid);
                  }
                }
              }

              final teamsRows = await SupabaseService.client
                  .from('teams')
                  .select('leader_id, member_ids')
                  .limit(80)
                  .timeout(const Duration(seconds: 5));
              for (final raw in (teamsRows as List)) {
                if (raw is! Map) continue;
                final members = <String>{};
                final leader = (raw['leader_id'] ?? '').toString().trim();
                if (leader.isNotEmpty) {
                  members.add(SupabaseService.toUuid(leader).toLowerCase());
                }
                if (raw['member_ids'] is List) {
                  for (final m in (raw['member_ids'] as List)) {
                    final s = m?.toString().trim() ?? '';
                    if (s.isNotEmpty) {
                      members.add(SupabaseService.toUuid(s).toLowerCase());
                    }
                  }
                }
                if (members.contains(ownerUuid)) {
                  for (final m in members) {
                    if (m.isNotEmpty && m != ownerUuid) {
                      teamMemberIds.add(m);
                    }
                  }
                }
              }

              for (final tmUuid in teamMemberIds) {
                if (relationLabels.containsKey(tmUuid)) {
                  relationLabels[tmUuid] = 'Friend & Team Member';
                } else {
                  relationLabels[tmUuid] = 'Team Member';
                }
              }

              final missingTeamUuids = teamMemberIds
                  .where((id) => !byUuid.containsKey(id))
                  .toList();
              if (missingTeamUuids.isNotEmpty) {
                final uRows = await SupabaseService.client
                    .from('users')
                    .select()
                    .inFilter('id', missingTeamUuids)
                    .timeout(const Duration(seconds: 5));
                for (final raw in (uRows as List)) {
                  if (raw is Map) {
                    final id = (raw['id'] ?? '').toString();
                    final uUuid = SupabaseService.toUuid(id).toLowerCase();
                    if (uUuid.isNotEmpty && uUuid != ownerUuid) {
                      byUuid[uUuid] =
                          GamerUser.fromMap(Map<String, dynamic>.from(raw), id);
                    }
                  }
                }
              }
            } catch (_) {}

            eligibleUsers
              ..clear()
              ..addAll(byUuid.values);
          } catch (_) {}

          if (sheetCtx.mounted) {
            setModalState(() => isLoading = false);
          }
        }

        return StatefulBuilder(
          builder: (ctx, setModalState) {
            if (!initialized) {
              initialized = true;
              loadFriendsAndTeammates(setModalState);
            }

            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(ctx).size.height * 0.78,
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: ThemeService.border,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          const Icon(
                            Icons.lock_person_rounded,
                            color: Color(0xFF1877F2),
                            size: 22,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              'Friend & Team Member DM Access',
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontWeight: FontWeight.w900,
                                fontSize: 16,
                              ),
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.pop(ctx),
                            icon: Icon(
                              Icons.close_rounded,
                              color: ThemeService.textSecondary,
                            ),
                          ),
                        ],
                      ),
                      Text(
                        'Non-friends and non-team members are always locked from sending you DMs. Toggle below to unlock or lock DM access for each individual friend/ally or team member.',
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 11.5,
                          height: 1.35,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Divider(color: ThemeService.border, height: 1),
                      const SizedBox(height: 8),
                      if (isLoading)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 36),
                          child: Center(
                            child: CircularProgressIndicator(
                              color: Color(0xFF1877F2),
                            ),
                          ),
                        )
                      else if (eligibleUsers.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 32),
                          child: Center(
                            child: Column(
                              children: [
                                Icon(
                                  Icons.group_off_rounded,
                                  color: ThemeService.textSecondary,
                                  size: 40,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  'No friends/allies or team members yet.',
                                  style: TextStyle(
                                    color: ThemeService.textSecondary,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      else
                        Flexible(
                          child: ListView.separated(
                            shrinkWrap: true,
                            itemCount: eligibleUsers.length,
                            separatorBuilder: (_, __) =>
                                Divider(color: ThemeService.border, height: 1),
                            itemBuilder: (_, idx) {
                              final u = eligibleUsers[idx];
                              final uUuid =
                                  SupabaseService.toUuid(u.uid).toLowerCase();
                              final unlocked = dmPerms[uUuid] ??
                                  dmPerms[u.uid.toLowerCase()] ??
                                  true;
                              final relation =
                                  relationLabels[uUuid] ?? 'Friend / Ally';

                              return ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: GamerAvatar(
                                  photoUrl: u.photoUrl,
                                  displayName: u.displayName,
                                  radius: 20,
                                ),
                                title: Text(
                                  u.displayName.isNotEmpty
                                      ? u.displayName
                                      : u.username,
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 13.5,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        '@${u.username}',
                                        style: const TextStyle(
                                          color: Color(0xFFFF8A00),
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF1877F2)
                                            .withOpacity(0.12),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        relation,
                                        style: const TextStyle(
                                          color: Color(0xFF1877F2),
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                trailing: Switch(
                                  activeColor: const Color(0xFF00C853),
                                  value: unlocked,
                                  onChanged: (nextVal) async {
                                    setModalState(() {
                                      dmPerms[uUuid] = nextVal;
                                      dmPerms[u.uid.toLowerCase()] = nextVal;
                                    });
                                    await dmService.setDmUnlockedForUser(
                                      ownerId: effectiveOwnerId,
                                      targetUserId: u.uid,
                                      unlocked: nextVal,
                                    );
                                  },
                                ),
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isCurrentAdmin = _isCurrentAdminSafe;
    final userEmail = SupabaseService.client.auth.currentUser?.email;

    String langCode = 'en';
    try {
      langCode = LanguageService.currentLanguage.value;
    } catch (_) {}
    try {
      langCode = context.locale.languageCode;
    } catch (_) {}
    final currentLanguageModel = LanguageService.getLanguageModel(langCode);

    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return Scaffold(
          backgroundColor: bgDark,
          appBar: AppBar(
            backgroundColor: cardDark,
            elevation: 0,
            centerTitle: true,
            title: Text(
              'profile_settings'.tr(),
              style: TextStyle(
                color: textWhite,
                fontWeight: FontWeight.w900,
                fontSize: 18,
              ),
            ),
            actions: [
              ValueListenableBuilder<int>(
                valueListenable: WalletRepository.instance.gCoinsBalance,
                builder: (context, repoCoins, _) {
                  final int liveCoins = repoCoins > 0
                      ? repoCoins
                      : (CoinWalletService().currentWallet?.gCoins ??
                          GamerAuthService().currentGamer?.coins ??
                          0);
                  final String formattedCoins = NumberFormat('#,###').format(liveCoins);
                  return GestureDetector(
                    onTap: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(builder: (_) => const CoinWalletScreen()),
                      );
                    },
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFD700).withOpacity(0.15),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: const Color(0xFFFFD700), width: 1.2),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('🪙', style: TextStyle(fontSize: 13)),
                          const SizedBox(width: 4),
                          Text(
                            '$formattedCoins G-Coins',
                            style: const TextStyle(
                              color: Color(0xFFFFD700),
                              fontWeight: FontWeight.w900,
                              fontSize: 12.5,
                            ),
                          ),
                          const SizedBox(width: 3),
                          const Icon(Icons.history_rounded, size: 14, color: Color(0xFFFFD700)),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
          body: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
            child: Column(
              children: [
                Center(
                  child: Column(
                    children: [
                      Container(
                        width: 80,
                        height: 80,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: const LinearGradient(
                            colors: [Color(0xFF38BDF8), Color(0xFFFF8A00)],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFF38BDF8).withOpacity(0.35),
                              blurRadius: 16,
                              spreadRadius: 2,
                            ),
                          ],
                        ),
                        child: const Center(
                          child: Icon(
                            Icons.sports_esports_rounded,
                            color: Colors.white,
                            size: 40,
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'app_name'.tr(),
                        style: TextStyle(
                          color: textWhite,
                          fontWeight: FontWeight.w900,
                          fontSize: 20,
                          letterSpacing: 0.5,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        userEmail ?? 'community_member'.tr(),
                        style: TextStyle(
                          color: isCurrentAdmin ? neonGreen : textGray,
                          fontSize: 13,
                          fontWeight: isCurrentAdmin ? FontWeight.bold : FontWeight.normal,
                        ),
                      ),
                      if (TournamentHostService.isTournamentHostRole(
                          _currentUserRole)) ...[
                        const SizedBox(height: 6),
                        const TournamentHostBadge(),
                      ],
                      if (isCurrentAdmin) ...[
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: neonGreen.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: neonGreen, width: 1),
                          ),
                          child: Text(
                            '🛡️ ${'verified_admin'.tr()}',
                            style: TextStyle(
                              color: neonGreen,
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 20),

                ValueListenableBuilder<GamerUser?>(
                  valueListenable: GamerAuthService().currentGamerNotifier,
                  builder: (context, gamer, _) {
                    final bool isVerified = gamer?.isVerifiedBadge ?? false;
                    final bool isPending = gamer?.isPendingVerification ?? false;

                    return Container(
                      margin: const EdgeInsets.only(bottom: 20),
                      decoration: BoxDecoration(
                        color: cardDark,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: isVerified
                              ? Colors.blue
                              : (isPending ? const Color(0xFFFF8A00) : Colors.blue.withOpacity(0.5)),
                          width: 1.5,
                        ),
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: () {
                            Navigator.push(
                              context,
                              MaterialPageRoute(builder: (_) => VerificationScreen(user: gamer)),
                            );
                          },
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: (isVerified ? Colors.blue : (isPending ? const Color(0xFFFF8A00) : Colors.blue)).withOpacity(0.15),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Icon(
                                    isVerified
                                        ? Icons.verified_rounded
                                        : (isPending ? Icons.hourglass_top_rounded : Icons.verified_outlined),
                                    color: isVerified ? Colors.blue : (isPending ? const Color(0xFFFF8A00) : Colors.blue),
                                    size: 26,
                                  ),
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Text(
                                            isVerified
                                                ? 'official_verified_gamer'.tr()
                                                : (isPending
                                                    ? 'under_review_24h'.tr()
                                                    : 'apply_for_verification'.tr()),
                                            style: TextStyle(
                                              color: textWhite,
                                              fontWeight: FontWeight.w900,
                                              fontSize: 15,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          if (isVerified)
                                            const Icon(Icons.verified, color: Colors.blue, size: 16)
                                          else if (isPending)
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFFFF8A00).withOpacity(0.15),
                                                borderRadius: BorderRadius.circular(4),
                                              ),
                                              child: Text(
                                                'review_24h_tag'.tr(),
                                                style: const TextStyle(color: Color(0xFFFF8A00), fontSize: 9, fontWeight: FontWeight.w900),
                                              ),
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        isVerified
                                            ? 'blue_tick_active_desc'.tr()
                                            : (isPending
                                                ? 'app_under_review_desc'.tr()
                                                : 'get_blue_tick_desc'.tr()),
                                        style: TextStyle(color: textGray, fontSize: 12),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: (isVerified ? Colors.blue : (isPending ? const Color(0xFFFF8A00) : Colors.blue)).withOpacity(0.15),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    isVerified
                                        ? 'verified'.tr()
                                        : (isPending
                                            ? 'pending'.tr()
                                            : 'apply'.tr()),
                                    style: TextStyle(
                                      color: isVerified ? Colors.blue : (isPending ? const Color(0xFFFF8A00) : Colors.blue),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 8),

                if (TournamentHostService.isHostOrAdminRole(
                    _currentUserRole)) ...[
                  Container(
                    margin: const EdgeInsets.only(bottom: 20),
                    decoration: BoxDecoration(
                      color: cardDark,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: const Color(0xFF7C3AED),
                        width: 1.5,
                      ),
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 6,
                      ),
                      leading: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: [Color(0xFF7C3AED), Color(0xFFFF6B00)],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(
                          Icons.emoji_events_rounded,
                          color: Colors.white,
                          size: 24,
                        ),
                      ),
                      title: Row(
                        children: [
                          Flexible(
                            child: Text(
                              'My Hosted Tournaments',
                              style: TextStyle(
                                color: textWhite,
                                fontWeight: FontWeight.w900,
                                fontSize: 15,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (TournamentHostService.isTournamentHostRole(
                              _currentUserRole)) ...[
                            const SizedBox(width: 6),
                            const TournamentHostBadge(compact: true),
                          ],
                        ],
                      ),
                      subtitle: Text(
                        'Create tournaments, set Room ID/Pass & manage squads',
                        style: TextStyle(color: textGray, fontSize: 12),
                      ),
                      trailing: const Icon(
                        Icons.arrow_forward_ios_rounded,
                        color: Color(0xFF7C3AED),
                        size: 16,
                      ),
                      onTap: () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const MyHostedTournamentsScreen(),
                          ),
                        );
                        if (mounted) {
                          _refreshHostRole();
                        }
                      },
                    ),
                  ),
                ],

                if (isCurrentAdmin) ...[
                  Container(
                    margin: const EdgeInsets.only(bottom: 20),
                    decoration: BoxDecoration(
                      color: cardDark,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: neonGreen, width: 1.5),
                    ),
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                      leading: Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: neonGreen.withOpacity(0.15),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(Icons.admin_panel_settings_rounded, color: neonGreen, size: 24),
                      ),
                      title: Text(
                        'admin_panel'.tr(),
                        style: TextStyle(
                          color: textWhite,
                          fontWeight: FontWeight.w900,
                          fontSize: 15,
                        ),
                      ),
                      subtitle: Text(
                        'admin_panel_desc'.tr(),
                        style: TextStyle(color: textGray, fontSize: 12),
                      ),
                      trailing: Icon(Icons.arrow_forward_ios_rounded, color: neonGreen, size: 16),
                      onTap: _openAdminDashboard,
                    ),
                  ),
                ],

                Container(
                  decoration: BoxDecoration(
                    color: cardDark,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: borderDark),
                  ),
                  child: Column(
                    children: [
                      ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: neonGreen.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(Icons.language_rounded, color: neonGreen, size: 20),
                        ),
                        title: Text(
                          'app_language'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: Row(
                          children: [
                            Text(currentLanguageModel.flag, style: const TextStyle(fontSize: 14)),
                            const SizedBox(width: 6),
                            Text(
                              currentLanguageModel.nativeName,
                              style: TextStyle(color: neonGreen, fontSize: 13, fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                        trailing: Icon(Icons.arrow_forward_ios_rounded, color: textGray, size: 14),
                        onTap: () {
                          LanguageService.showLanguageBottomSheet(
                            context,
                            onLanguageChanged: () {
                              if (mounted) setState(() {});
                            },
                          );
                        },
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFD700).withOpacity(0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(Icons.history_edu_rounded, color: Color(0xFFFFD700), size: 20),
                        ),
                        title: Text(
                          'coin_history_passbook'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'coin_history_sub'.tr(),
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        trailing: Icon(Icons.arrow_forward_ios_rounded, color: textGray, size: 14),
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => const CoinWalletScreen()),
                          );
                        },
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE7F3FF),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(Icons.lock_rounded, color: Color(0xFF1877F2), size: 20),
                        ),
                        title: Text(
                          'privacy_settings'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'privacy_settings_sub'.tr(),
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        trailing: Icon(Icons.arrow_forward_ios_rounded, color: textGray, size: 14),
                        onTap: _showPrivacySettingsSheet,
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFEE2E2),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(Icons.block_rounded, color: Color(0xFFDC2626), size: 20),
                        ),
                        title: Text(
                          'blocked_users'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'blocked_users_sub'.tr(),
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        trailing: Icon(Icons.arrow_forward_ios_rounded, color: textGray, size: 14),
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(builder: (_) => const BlockedUsersScreen()),
                          );
                        },
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: const Color(0xFFE7F3FF),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(Icons.bookmark_rounded, color: Color(0xFF1877F2), size: 20),
                        ),
                        title: Text(
                          'saved_posts_news'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'saved_posts_news_sub'.tr(),
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        trailing: Icon(Icons.arrow_forward_ios_rounded, color: textGray, size: 14),
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(builder: (_) => const SavedNewsScreen()),
                          );
                        },
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Icon(Icons.notifications_active_outlined, color: neonGreen, size: 22),
                        title: Text(
                          'gaming_news_alerts'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'gaming_alerts_sub'.tr(),
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        trailing: Switch(
                          value: _gamingNewsAlerts,
                          activeColor: neonGreen,
                          onChanged: (val) async {
                            setState(() {
                              _gamingNewsAlerts = val;
                            });
                            await NotificationService().setGamingNewsAlertsEnabled(val);
                          },
                        ),
                      ),
                      Divider(color: borderDark, height: 1),

                      ValueListenableBuilder<ThemeMode>(
                        valueListenable: ThemeService.themeModeNotifier,
                        builder: (context, mode, _) {
                          final isDark = mode == ThemeMode.dark;
                          return ListTile(
                            leading: Icon(
                              isDark ? Icons.dark_mode_rounded : Icons.light_mode_rounded,
                              color: neonGreen,
                              size: 22,
                            ),
                            title: Text(
                              'day_night_mode'.tr(),
                              style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                            ),
                            subtitle: Text(
                              isDark
                                  ? 'dark_theme_sub'.tr()
                                  : 'light_theme_sub'.tr(),
                              style: TextStyle(color: textGray, fontSize: 12),
                            ),
                            trailing: Switch(
                              value: isDark,
                              activeColor: neonGreen,
                              onChanged: (val) async {
                                await ThemeService.setTheme(val);
                              },
                            ),
                          );
                        },
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Icon(Icons.cleaning_services_rounded, color: neonGreen, size: 22),
                        title: Text(
                          'clear_cache'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'clear_cache_sub'.tr(),
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        trailing: Icon(Icons.arrow_forward_ios_rounded, color: textGray, size: 14),
                        onTap: () {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              backgroundColor: cardDark2,
                              content: Text(
                                'cache_cleared'.tr(),
                                style: TextStyle(color: neonGreen),
                              ),
                            ),
                          );
                        },
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: neonGreen.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(Icons.download_rounded, color: neonGreen, size: 20),
                        ),
                        title: Text(
                          'download_my_data'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'download_my_data_sub'.tr(),
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        trailing: Icon(Icons.arrow_forward_ios_rounded, color: textGray, size: 14),
                        onTap: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(builder: (_) => const GamerDownloadDataScreen()),
                          );
                        },
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Icon(Icons.groups_rounded, color: neonGreen, size: 22),
                        title: Text(
                          'about_us'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'about_us_sub'.tr(),
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        trailing: Icon(Icons.arrow_forward_ios_rounded, color: textGray, size: 14),
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => const AboutUsScreen()),
                          );
                        },
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Icon(Icons.support_agent_rounded, color: neonGreen, size: 22),
                        title: Text(
                          'contact_us'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'contact_us_sub'.tr(),
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        trailing: Icon(Icons.arrow_forward_ios_rounded, color: textGray, size: 14),
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => const ContactUsScreen()),
                          );
                        },
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Icon(Icons.share_rounded, color: neonGreen, size: 22),
                        title: Text(
                          'share_app'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'Doston ke sath app share karein & Play Store link dein',
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        trailing: Icon(Icons.arrow_forward_ios_rounded, color: textGray, size: 14),
                        onTap: () {
                          AppShareService.shareApp();
                        },
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Icon(Icons.public_rounded, color: neonGreen, size: 22),
                        title: Text(
                          'follow_us'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'follow_us_sub'.tr(),
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        trailing: Icon(Icons.arrow_forward_ios_rounded, color: textGray, size: 14),
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => const FollowUsScreen()),
                          );
                        },
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: neonGreen.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(Icons.privacy_tip_rounded, color: neonGreen, size: 20),
                        ),
                        title: Text(
                          'privacy_policy'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'privacy_policy_sub'.tr(),
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        trailing: Icon(Icons.arrow_forward_ios_rounded, color: textGray, size: 14),
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => const PrivacyPolicyScreen()),
                          );
                        },
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: neonGreen.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(Icons.gavel_rounded, color: neonGreen, size: 20),
                        ),
                        title: Text(
                          'terms_of_service'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: Text(
                          'terms_of_service_sub'.tr(),
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        trailing: Icon(Icons.arrow_forward_ios_rounded, color: textGray, size: 14),
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => const GamerTermsOfServiceScreen()),
                          );
                        },
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Icon(Icons.info_outline_rounded, color: neonGreen, size: 22),
                        title: Text(
                          'app_version'.tr(),
                          style: TextStyle(color: textWhite, fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        subtitle: const Text(
                          'v1.2.0 (Build 4)',
                          style: TextStyle(color: GamerTheme.textMuted, fontSize: 11),
                        ),
                        trailing: const Text(
                          'v1.2.0',
                          style: TextStyle(color: GamerTheme.textMuted, fontSize: 13),
                        ),
                        onTap: null,
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: const BoxDecoration(
                            color: Color(0xFFFEE2E2),
                            borderRadius: BorderRadius.all(Radius.circular(8)),
                          ),
                          child: const Icon(Icons.logout_rounded, color: Color(0xFFDC2626), size: 20),
                        ),
                        title: Text(
                          'log_out'.tr(),
                          style: const TextStyle(color: Color(0xFFDC2626), fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                        subtitle: Text(
                          'log_out_sub'.tr(),
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        onTap: _confirmSignOut,
                      ),
                      Divider(color: borderDark, height: 1),

                      ListTile(
                        leading: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: const BoxDecoration(
                            color: Color(0xFFFFEBEE),
                            borderRadius: BorderRadius.all(Radius.circular(8)),
                          ),
                          child: const Icon(Icons.delete_forever_rounded, color: Color(0xFFDC2626), size: 20),
                        ),
                        title: Text(
                          'delete_account'.tr(),
                          style: const TextStyle(color: Color(0xFFDC2626), fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                        subtitle: Text(
                          'delete_account_sub'.tr(),
                          style: TextStyle(color: textGray, fontSize: 12),
                        ),
                        trailing: Icon(Icons.arrow_forward_ios_rounded, color: textGray, size: 14),
                        onTap: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(builder: (_) => const GamerDeleteAccountScreen()),
                          );
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Text(
                      '© 2026 Gamers ID. All rights reserved.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: textGray.withOpacity(ThemeService.isDarkMode ? 0.75 : 0.85),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
              ],
            ),
          ),
        );
      },
    );
  }
}
