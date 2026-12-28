// ===============================================================================
// GAMER ADMIN DASHBOARD SCREEN — Modular Dashboard Controller with Unseen Badges
// ===============================================================================

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../services/supabase_service.dart';
import '../../services/team_service.dart';
import '../../services/theme_service.dart';
import '../../services/tournament_entry_payment_service.dart';
import '../../services/tournament_payout_service.dart';

// Saare Tabs Imports
import 'admin_tournaments_tab.dart';
import 'admin_banner_tab.dart';
import 'admin_users_tab.dart';
import 'admin_rank_verify_tab.dart';
import 'admin_blue_tick_tab.dart';
import 'admin_uc_requests_tab.dart';
import 'admin_uc_history_tab.dart';
import 'admin_moderation_tab.dart';
import 'admin_team_matches_tab.dart';
import 'admin_reports_tab.dart';
import 'admin_coins_vault_tab.dart';
import 'admin_referrals_tab.dart';
import 'admin_under_review_tab.dart';
import 'admin_proof_history_tab.dart';
import 'admin_games_tab.dart';
import 'admin_topup_logos_tab.dart';
import 'admin_tournament_claims_tab.dart';
import 'admin_weekly_claim_counts_tab.dart';
import 'admin_payout_requests_tab.dart';
import 'admin_entry_payments_tab.dart';

class _AdminTabItemEntry {
  final String key;
  final int timestampMs;

  const _AdminTabItemEntry({
    required this.key,
    required this.timestampMs,
  });
}

class GamerAdminDashboardScreen extends StatefulWidget {
  const GamerAdminDashboardScreen({super.key});

  @override
  State<GamerAdminDashboardScreen> createState() =>
      _GamerAdminDashboardScreenState();
}

class _GamerAdminDashboardScreenState extends State<GamerAdminDashboardScreen> {
  int _currentIndex = 0;
  final Set<int> _mountedTabIndices = {0};

  // Unseen count tracking for all 20 tabs
  final Map<int, int> _unseenCounts = {for (int i = 0; i < 20; i++) i: 0};
  final Map<int, int> _lastSeenTimestampsMs = {};
  final Map<int, Set<String>> _seenItemKeys = {
    for (int i = 0; i < 20; i++) i: <String>{},
  };
  final Map<int, bool> _tabEverVisited = {
    for (int i = 0; i < 20; i++) i: false,
  };

  bool _prefsLoaded = false;
  bool _isRefreshingBadges = false;
  DateTime? _lastBadgeNetworkSyncAt;

  // Saare tabs ki list (Public Class Names ke sath)
  late final List<Widget> _adminTabs = [
    const AdminTournamentsTab(),        // 0: Tournaments
    const AdminBannerControlTab(),      // 1: Banner Control
    const AdminUsersTab(),              // 2: Users Management
    const AdminGamesTab(),              // 3: Games Management
    const AdminRankVerifyTab(),         // 4: Rank Verification
    const AdminBlueTickTab(),           // 5: Blue Tick Requests
    const AdminUcRequestsTab(),         // 6: Weekly Reward
    const AdminTournamentClaimsTab(),   // 7: Tournament & Claimed Rewards (Game-Wise)
    const AdminTopUpLogosTab(),         // 8: Top-Up Providers Logos (Zong, Ufone, Telenor, JazzCash)
    const AdminUcHistoryTab(),          // 9: UC History
    const AdminPostsModerationTab(),    // 10: Posts Moderation
    const AdminTeamMatchesTab(),        // 11: Team Matches
    const AdminReportsTab(),            // 12: Reports Management
    const AdminCoinsVaultTab(),         // 13: Coins Vault
    const AdminReferralsTrackerTab(),   // 14: Referrals Tracker
    const AdminUnderReviewTab(),        // 15: Under Review
    const AdminProofHistoryTab(),       // 16: Proof History
    const AdminWeeklyClaimCountsTab(),  // 17: Weekly Claim Counts
    const AdminPayoutRequestsTab(),     // 18: Payout Requests (Direct Tournament Payouts)
    const AdminEntryPaymentsTab(),      // 19: Entry Fee Payments (Pending Approval Queue)
  ];

  // Tabs ke naam Drawer ke liye
  final List<String> _tabTitles = const [
    'Tournaments Management',
    'Banner Control',
    'Users Management',
    'Games Management',
    'Rank Verification',
    'Blue Tick Requests',
    'Weekly Reward',
    'Milestone & Reward Claims',
    'Top-Up Providers Logos',
    'Reward Claims History',
    'Posts Moderation',
    'Team Matches',
    'Reports Management',
    'Coins Vault',
    'Referrals Tracker',
    'Under Review Items',
    'Proof History Logs',
    'Weekly Claim Counts',
    'Payout Requests',
    'Entry Payments',
  ];

  // Drawer display order (keeps Entry Payments right under Tournaments and Payout Requests beside Rewards
  // without shifting persisted SharedPreferences badge keys for indices 0..18)
  static const List<int> _drawerTabOrder = [
    0, 19, 1, 2, 3, 4, 5, 18, 6, 7, 17, 8, 9, 10, 11, 12, 13, 14, 15, 16,
  ];

  @override
  void initState() {
    super.initState();
    _initBadgeTracking();
  }

  Future<void> _initBadgeTracking() async {
    await _loadSeenPrefs();
    _recomputeAllUnseenCounts();
    await _syncBadgeSourcesLightweight(force: false);
    if (mounted) {
      // Mark initial visible tab (0) as seen once baseline is loaded
      unawaited(_markTabAsSeen(_currentIndex));
    }
  }

  String _adminScopeSuffix() {
    final uid =
        (SupabaseService.client.auth.currentUser?.id ?? 'default_admin').trim();
    return uid.isEmpty ? 'default_admin' : uid;
  }

  Future<void> _loadSeenPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final scope = _adminScopeSuffix();
      for (int i = 0; i < _tabTitles.length; i++) {
        final int? lastMs =
            prefs.getInt('admin_tab_last_seen_ms_${scope}_$i') ??
                prefs.getInt('admin_tab_last_seen_ms_$i');
        final List<String>? savedKeys =
            prefs.getStringList('admin_tab_seen_keys_${scope}_$i') ??
                prefs.getStringList('admin_tab_seen_keys_$i');
        final bool visited =
            prefs.getBool('admin_tab_visited_${scope}_$i') ??
                prefs.getBool('admin_tab_visited_$i') ??
                (lastMs != null);

        if (lastMs != null) {
          _lastSeenTimestampsMs[i] = lastMs;
        }
        if (savedKeys != null) {
          _seenItemKeys[i] = savedKeys.toSet();
        }
        _tabEverVisited[i] = visited;
      }
      _prefsLoaded = true;
    } catch (_) {
      _prefsLoaded = true;
    }
  }

  Future<void> _markTabAsSeen(int tabIndex) async {
    if (tabIndex < 0 || tabIndex >= _tabTitles.length) return;
    final int nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final List<_AdminTabItemEntry> currentItems =
        _extractItemsForTab(tabIndex);
    final Set<String> updatedSeen = {
      ...(_seenItemKeys[tabIndex] ?? <String>{}),
      ...currentItems.map((e) => e.key),
    };

    // Keep stored keys bounded so SharedPreferences stays compact
    final List<String> boundedKeys = updatedSeen.length > 300
        ? updatedSeen.toList().sublist(updatedSeen.length - 300)
        : updatedSeen.toList();

    _lastSeenTimestampsMs[tabIndex] = nowMs;
    _seenItemKeys[tabIndex] = boundedKeys.toSet();
    _tabEverVisited[tabIndex] = true;

    if (mounted) {
      setState(() {
        _unseenCounts[tabIndex] = 0;
      });
    } else {
      _unseenCounts[tabIndex] = 0;
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final scope = _adminScopeSuffix();
      await prefs.setInt('admin_tab_last_seen_ms_${scope}_$tabIndex', nowMs);
      await prefs.setStringList(
        'admin_tab_seen_keys_${scope}_$tabIndex',
        boundedKeys,
      );
      await prefs.setBool('admin_tab_visited_${scope}_$tabIndex', true);
    } catch (_) {}
  }

  /// Lightweight, TTL-guarded sync of cached admin lists to compute unseen badge counts
  /// without tight polling loops or redundant full-table downloads.
  Future<void> _syncBadgeSourcesLightweight({bool force = false}) async {
    if (_isRefreshingBadges) return;
    final now = DateTime.now();
    if (!force &&
        _lastBadgeNetworkSyncAt != null &&
        now.difference(_lastBadgeNetworkSyncAt!) <
            const Duration(seconds: 45)) {
      _recomputeAllUnseenCounts();
      return;
    }

    _isRefreshingBadges = true;
    _lastBadgeNetworkSyncAt = now;

    try {
      final List<Future<void>> tasks = [];

      // 1. Reward claims (feeds Weekly Reward [6], Tournament Claims [7], History [9], Under Review [15])
      if (force || SupabaseService.cachedRewardClaims.isEmpty) {
        tasks.add(
          SupabaseService.fetchRewardClaims(
            limit: 60,
            forceRefresh: force,
          ).then((_) {}).catchError((_) {}),
        );
      }

      // 2. Tournaments (feeds Tournaments [0], Banner Control [1], Under Review [15])
      if (force || SupabaseService.cachedTournaments.isEmpty) {
        tasks.add(
          SupabaseService.getRealtimeTournaments()
              .first
              .timeout(const Duration(seconds: 4))
              .then((_) {})
              .catchError((_) {}),
        );
      }

      // 3. Users (feeds Users [2], Rank Verify [4], Blue Tick [5], Referrals [14])
      if (force || SupabaseService.cachedUsers.isEmpty) {
        tasks.add(
          SupabaseService.getRealtimeUsers()
              .first
              .timeout(const Duration(seconds: 4))
              .then((_) {})
              .catchError((_) {}),
        );
      }

      // 4. Posts (feeds Posts Moderation [10])
      if (force || SupabaseService.cachedPosts.isEmpty) {
        tasks.add(
          SupabaseService.getRealtimePosts()
              .first
              .timeout(const Duration(seconds: 4))
              .then((_) {})
              .catchError((_) {}),
        );
      }

      // 5. Active / Team Matches (feeds Team Matches [11], Under Review [15])
      if (force || SupabaseService.cachedActiveMatches.isEmpty) {
        tasks.add(
          SupabaseService.getRealtimeActiveMatches()
              .first
              .timeout(const Duration(seconds: 4))
              .then((_) {})
              .catchError((_) {}),
        );
      }

      // 6. Reports (feeds Reports Management [12])
      if (force || SupabaseService.cachedReports.isEmpty) {
        tasks.add(
          SupabaseService.getRealtimeReports()
              .first
              .timeout(const Duration(seconds: 4))
              .then((_) {})
              .catchError((_) {}),
        );
      }

      // 7. Coin Transactions (feeds Coins Vault [13])
      if (force || SupabaseService.cachedCoinTransactions.isEmpty) {
        tasks.add(
          SupabaseService.getRealtimeCoinTransactions()
              .first
              .timeout(const Duration(seconds: 4))
              .then((_) {})
              .catchError((_) {}),
        );
      }

      // 8. Proof History Logs (feeds Proof History [16])
      if (force || SupabaseService.cachedProofHistory.isEmpty) {
        tasks.add(
          SupabaseService.getProofHistoryLogs(limit: 30)
              .then((_) {})
              .catchError((_) {}),
        );
      }

      // 9. Direct Tournament Payout Requests (feeds Payout Requests [18])
      if (force || TournamentPayoutService.cachedAdminRequests.isEmpty) {
        tasks.add(
          TournamentPayoutService.fetchAllPayoutRequestsForAdmin(
            forceRefresh: force,
          ).then((_) {}).catchError((_) {}),
        );
      }

      // 10. Tournament Entry Fee Payments (feeds Entry Payments [19])
      if (force || TournamentEntryPaymentService.cachedAdminRequests.isEmpty) {
        tasks.add(
          TournamentEntryPaymentService.instance
              .fetchAllAdminEntryPayments(forceRefresh: force)
              .then((_) {})
              .catchError((_) {}),
        );
      }

      if (tasks.isNotEmpty) {
        await Future.wait(tasks);
      }
    } catch (_) {
    } finally {
      _isRefreshingBadges = false;
      _recomputeAllUnseenCounts();
    }
  }

  int _parseTimestampMs(Map<String, dynamic> row, List<String> fields) {
    for (final field in fields) {
      final raw = (row[field] ?? '').toString().trim();
      if (raw.isEmpty || raw.toLowerCase() == 'null') continue;
      final parsed = DateTime.tryParse(raw);
      if (parsed != null) {
        return parsed.toUtc().millisecondsSinceEpoch;
      }
    }
    return 0;
  }

  bool _isPendingRewardClaimStatus(String rawStatus) {
    final s = rawStatus.trim().toLowerCase();
    return s == 'pending' ||
        s == 'new' ||
        s == 'new_request' ||
        s == 'processing' ||
        s == 'waiting' ||
        s == 'claimed' ||
        s == 'redeemed' ||
        s == 'submitted';
  }

  List<_AdminTabItemEntry> _extractItemsForTab(int tabIndex) {
    final List<_AdminTabItemEntry> items = [];

    switch (tabIndex) {
      case 0: // Tournaments Management
        for (final t in SupabaseService.cachedTournaments) {
          final id = (t['id'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final ts = _parseTimestampMs(t, const ['updated_at', 'created_at']);
          items.add(_AdminTabItemEntry(key: 'tourn_$id', timestampMs: ts));
        }
        break;

      case 1: // Banner Control
        for (final t in SupabaseService.cachedTournaments) {
          final id = (t['id'] ?? '').toString().trim();
          final banner =
              (t['banner_url'] ?? t['image_url'] ?? '').toString().trim();
          if (id.isEmpty || banner.isEmpty) continue;
          final ts = _parseTimestampMs(t, const ['updated_at', 'created_at']);
          items.add(_AdminTabItemEntry(key: 'banner_$id', timestampMs: ts));
        }
        break;

      case 2: // Users Management
        for (final u in SupabaseService.cachedUsers) {
          final id = (u['id'] ?? u['uid'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final ts = _parseTimestampMs(u, const ['created_at', 'updated_at']);
          items.add(_AdminTabItemEntry(key: 'user_$id', timestampMs: ts));
        }
        break;

      case 3: // Games Management
        for (final g in SupabaseService.all14AppGamesSpecs) {
          final name = (g['gameName'] ?? '').toString().trim();
          if (name.isEmpty) continue;
          items.add(_AdminTabItemEntry(key: 'game_$name', timestampMs: 0));
        }
        break;

      case 4: // Rank Verification (pending rank verification requests)
        for (final u in SupabaseService.cachedUsers) {
          final id = (u['id'] ?? u['uid'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final rankStatus =
              (u['rank_status'] ?? u['rank_verification_status'] ?? '')
                  .toString()
                  .trim()
                  .toLowerCase();
          final proofUrl = (u['rank_proof_url'] ??
                  u['rank_screenshot_url'] ??
                  u['rank_image_url'] ??
                  '')
              .toString()
              .trim();
          final bool isVerified = u['is_rank_verified'] == true ||
              rankStatus == 'verified' ||
              rankStatus == 'approved';
          final bool isRejected = rankStatus == 'rejected';
          final bool isPendingRequest = rankStatus == 'pending' ||
              rankStatus == 'under_review' ||
              (proofUrl.isNotEmpty && !isVerified && !isRejected);
          if (!isPendingRequest) continue;
          final ts = _parseTimestampMs(u, const ['updated_at', 'created_at']);
          items.add(
            _AdminTabItemEntry(
              key: 'rank_req_${id}_$proofUrl',
              timestampMs: ts,
            ),
          );
        }
        break;

      case 5: // Blue Tick Requests (pending blue tick verification requests)
        for (final u in SupabaseService.cachedUsers) {
          final id = (u['id'] ?? u['uid'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final btStatus =
              (u['blue_tick_status'] ?? u['verification_status'] ?? '')
                  .toString()
                  .trim()
                  .toLowerCase();
          final bool isBlueVerified = u['is_blue_tick_verified'] == true ||
              u['is_verified_blue'] == true;
          final bool isPendingBt = !isBlueVerified &&
              (btStatus == 'pending' ||
                  btStatus == 'requested' ||
                  btStatus == 'under_review');
          if (!isPendingBt) continue;
          final ts = _parseTimestampMs(u, const ['updated_at', 'created_at']);
          items.add(
            _AdminTabItemEntry(
              key: 'bluetick_req_${id}_$btStatus',
              timestampMs: ts,
            ),
          );
        }
        break;

      case 6: // Weekly Reward (pending weekly reward claims only)
        for (final c in SupabaseService.cachedRewardClaims) {
          final id = (c['id'] ?? c['claim_code'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          if (TeamService.isWinProofSubmissionRow(c) ||
              SupabaseService.isWinProofRecordMap(c) ||
              TeamService.isTournamentRewardClaimRow(c) ||
              TeamService.isMilestoneRewardClaimRow(c) ||
              TeamService.isDirectPayoutRequestRow(c)) {
            continue;
          }
          final pUid = (c['player_uid'] ?? '').toString().trim().toUpperCase();
          if (pUid.isEmpty ||
              pUid == 'UNCLAIMED' ||
              pUid.startsWith('WIN_PROOF')) {
            continue;
          }
          final status = (c['status'] ?? '').toString().trim().toLowerCase();
          if (!_isPendingRewardClaimStatus(status)) continue;
          final ts = _parseTimestampMs(
            c,
            const ['redeemed_at', 'updated_at', 'created_at'],
          );
          items.add(
            _AdminTabItemEntry(
              key: 'weekly_claim_${id}_$status',
              timestampMs: ts,
            ),
          );
        }
        break;

      case 7: // Milestone & Reward Claims (pending milestone & tournament claims)
        for (final c in SupabaseService.cachedRewardClaims) {
          final id = (c['id'] ?? c['claim_code'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          if (TeamService.isWinProofSubmissionRow(c) ||
              SupabaseService.isWinProofRecordMap(c) ||
              TeamService.isDirectPayoutRequestRow(c) ||
              (!TeamService.isMilestoneRewardClaimRow(c) &&
                  !TeamService.isTournamentRewardClaimRow(c))) {
            continue;
          }
          final pUid = (c['player_uid'] ?? '').toString().trim().toUpperCase();
          if (pUid.isEmpty ||
              pUid == 'UNCLAIMED' ||
              pUid.startsWith('WIN_PROOF')) {
            continue;
          }
          final status = (c['status'] ?? '').toString().trim().toLowerCase();
          if (!_isPendingRewardClaimStatus(status)) continue;
          final ts = _parseTimestampMs(
            c,
            const ['redeemed_at', 'updated_at', 'created_at'],
          );
          items.add(
            _AdminTabItemEntry(
              key: 'tourn_claim_${id}_$status',
              timestampMs: ts,
            ),
          );
        }
        break;

      case 8: // Top-Up Providers Logos
        for (final provider in const ['zong', 'ufone', 'telenor', 'jazzcash']) {
          items.add(
            _AdminTabItemEntry(key: 'topup_$provider', timestampMs: 0),
          );
        }
        break;

      case 9: // Reward Claims History (delivered & rejected claims)
        for (final c in SupabaseService.cachedRewardClaims) {
          final id = (c['id'] ?? c['claim_code'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final wk = (c['week_key'] ?? '').toString().trim().toLowerCase();
          if (wk.startsWith('tourn_proof_')) continue;
          final status = (c['status'] ?? '').toString().trim().toLowerCase();
          if (status != 'delivered' &&
              status != 'completed' &&
              status != 'rejected') {
            continue;
          }
          final ts = _parseTimestampMs(
            c,
            const ['delivered_at', 'updated_at', 'created_at'],
          );
          items.add(
            _AdminTabItemEntry(
              key: 'claim_hist_${id}_$status',
              timestampMs: ts,
            ),
          );
        }
        break;

      case 10: // Posts Moderation
        for (final p in SupabaseService.cachedPosts) {
          final id = (p['id'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final ts = _parseTimestampMs(p, const ['created_at', 'updated_at']);
          items.add(_AdminTabItemEntry(key: 'post_$id', timestampMs: ts));
        }
        break;

      case 11: // Team Matches
        for (final m in SupabaseService.cachedActiveMatches) {
          if (!SupabaseService.isRealTeamMatchRow(m)) continue;
          final id = (m['id'] ?? m['match_id'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final status = (m['status'] ?? '').toString().trim().toLowerCase();
          if (status == 'completed' ||
              status == 'verified' ||
              status == 'cancelled' ||
              status == 'rejected') {
            continue;
          }
          final ts = _parseTimestampMs(m, const ['created_at', 'match_time']);
          items.add(
            _AdminTabItemEntry(
              key: 'match_${id}_$status',
              timestampMs: ts,
            ),
          );
        }
        break;

      case 12: // Reports Management
        for (final r in SupabaseService.cachedReports) {
          if (!SupabaseService.isRealModerationReport(r)) continue;
          final id = (r['id'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final status =
              (r['status'] ?? 'pending').toString().trim().toLowerCase();
          if (status == 'resolved' || status == 'dismissed') continue;
          final ts = _parseTimestampMs(r, const ['created_at']);
          items.add(
            _AdminTabItemEntry(
              key: 'report_${id}_$status',
              timestampMs: ts,
            ),
          );
        }
        break;

      case 13: // Coins Vault
        for (final tx in SupabaseService.cachedCoinTransactions) {
          final id = (tx['id'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final ts = _parseTimestampMs(tx, const ['created_at']);
          items.add(_AdminTabItemEntry(key: 'cointx_$id', timestampMs: ts));
        }
        break;

      case 14: // Referrals Tracker
        for (final u in SupabaseService.cachedUsers) {
          final id = (u['id'] ?? u['uid'] ?? '').toString().trim();
          final refBy = (u['referred_by'] ?? '').toString().trim();
          final refByNorm =
              refBy.replaceFirst(RegExp(r'^@+'), '').trim().toLowerCase();
          final usernameNorm =
              (u['username'] ?? '').toString().trim().toLowerCase();
          final displayNorm =
              (u['display_name'] ?? '').toString().trim().toLowerCase();
          if (id.isEmpty ||
              refByNorm.isEmpty ||
              refByNorm == 'null' ||
              refByNorm == 'none' ||
              refByNorm == 'n/a' ||
              refByNorm == 'hhh' ||
              usernameNorm == 'hhh' ||
              displayNorm == 'hhh' ||
              refByNorm == id.toLowerCase()) {
            continue;
          }
          final ts = _parseTimestampMs(u, const ['created_at']);
          items.add(_AdminTabItemEntry(key: 'ref_$id', timestampMs: ts));
        }
        break;

      case 15: // Under Review Items (1 Tournament Win Proof = 1 Review Item per tournament_id)
        final Set<String> seenUnderReviewIds = <String>{};
        final Set<String> resolvedTournamentIds = <String>{};
        for (final t in SupabaseService.cachedTournaments) {
          final id = (t['id'] ?? '').toString().trim().toLowerCase();
          if (id.isEmpty) continue;
          final tStatus = (t['status'] ?? '').toString().trim().toLowerCase();
          final proofStatus =
              (t['proof_status'] ?? t['win_proof_status'] ?? '')
                  .toString()
                  .trim()
                  .toLowerCase();
          if (tStatus == 'completed' ||
              proofStatus == 'approved' ||
              proofStatus == 'accepted' ||
              proofStatus == 'rejected' ||
              proofStatus == 'declined') {
            resolvedTournamentIds.add(id);
            continue;
          }
          final proofUrl = SupabaseService.extractProofImageUrlFromRow(t);
          if (proofUrl.isNotEmpty) {
            final key = 'ur_tourn_$id';
            if (seenUnderReviewIds.add(key)) {
              final ts = _parseTimestampMs(
                t,
                const [
                  'submitted_at',
                  'win_proof_submitted_at',
                  'updated_at',
                  'created_at',
                ],
              );
              items.add(_AdminTabItemEntry(key: key, timestampMs: ts));
            }
          }
        }
        for (final c in SupabaseService.cachedRewardClaims) {
          final wk = (c['week_key'] ?? '').toString().trim().toLowerCase();
          if (!wk.startsWith('tourn_proof_')) continue;
          final tid = wk.substring('tourn_proof_'.length).trim();
          if (tid.isEmpty || resolvedTournamentIds.contains(tid)) continue;
          final status = (c['status'] ?? '').toString().trim().toLowerCase();
          if (status == 'delivered' ||
              status == 'approved' ||
              status == 'completed' ||
              status == 'rejected' ||
              status == 'declined') {
            continue;
          }
          final proofUrl = SupabaseService.extractProofImageUrlFromRow(c);
          if (proofUrl.isEmpty) continue;
          final key = 'ur_tourn_$tid';
          if (seenUnderReviewIds.add(key)) {
            final ts = _parseTimestampMs(
              c,
              const ['updated_at', 'created_at'],
            );
            items.add(_AdminTabItemEntry(key: key, timestampMs: ts));
          }
        }
        break;

      case 16: // Proof History Logs
        for (final p in SupabaseService.cachedProofHistory) {
          if (SupabaseService.isProofHistoryLogDeleted(p)) continue;
          final id = SupabaseService.proofHistoryLogKey(p);
          if (id.isEmpty) continue;
          final ts = _parseTimestampMs(p, const ['created_at']);
          items.add(_AdminTabItemEntry(key: 'proofhist_$id', timestampMs: ts));
        }
        break;

      case 17: // Weekly Claim Counts
        for (final c in SupabaseService.cachedRewardClaims) {
          final id = (c['id'] ?? c['claim_code'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final wk = (c['week_key'] ?? '').toString().trim().toLowerCase();
          if (wk.startsWith('tourn_proof_')) continue;
          final status = (c['status'] ?? '').toString().trim().toLowerCase();
          if (status == 'unclaimed' ||
              status == 'rejected' ||
              status == 'deleted') {
            continue;
          }
          final ts = _parseTimestampMs(
            c,
            const ['created_at', 'updated_at', 'delivered_at'],
          );
          items.add(
            _AdminTabItemEntry(
              key: 'weekly_claim_count_$id',
              timestampMs: ts,
            ),
          );
        }
        break;

      case 18: // Payout Requests (submitted & pending direct tournament payouts)
        for (final r in TournamentPayoutService.cachedAdminRequests) {
          if (r.status != 'submitted' && r.status != 'pending_details') continue;
          final int ts = (r.submittedAt ?? r.updatedAt ?? r.createdAt)
                  ?.toUtc()
                  .millisecondsSinceEpoch ??
              0;
          items.add(
            _AdminTabItemEntry(
              key: 'payout_${r.tournamentId}_${r.userId}_${r.status}',
              timestampMs: ts,
            ),
          );
        }
        break;

      case 19: // Entry Payments (pending tournament entry fee proofs)
        for (final r in TournamentEntryPaymentService.cachedAdminRequests) {
          if (!r.isPending) continue;
          final int ts = (r.updatedAt ?? r.createdAt)
                  ?.toUtc()
                  .millisecondsSinceEpoch ??
              0;
          items.add(
            _AdminTabItemEntry(
              key: 'entry_pay_${r.weekKey}_${r.status}',
              timestampMs: ts,
            ),
          );
        }
        break;
    }

    return items;
  }

  int _computeUnseenCountForTab(int tabIndex) {
    // Active visible tab is currently being viewed by the admin
    if (tabIndex == _currentIndex && (_tabEverVisited[tabIndex] ?? false)) {
      return 0;
    }

    final List<_AdminTabItemEntry> items = _extractItemsForTab(tabIndex);
    if (items.isEmpty) return 0;

    final Set<String> seenKeys = _seenItemKeys[tabIndex] ?? const <String>{};
    final int? lastSeenMs = _lastSeenTimestampsMs[tabIndex];
    final bool hasVisited = _tabEverVisited[tabIndex] ?? false;

    // Tabs that represent actionable queues / incoming requests
    const Set<int> requestQueueTabs = {4, 5, 6, 7, 12, 15, 18, 19};
    final int cutoff24hMs = DateTime.now()
        .toUtc()
        .subtract(const Duration(hours: 24))
        .millisecondsSinceEpoch;

    int unseen = 0;
    for (final entry in items) {
      if (seenKeys.contains(entry.key)) continue;

      if (!hasVisited) {
        if (requestQueueTabs.contains(tabIndex)) {
          // Every pending request in an unvisited request tab counts immediately
          unseen++;
        } else if (entry.timestampMs >= cutoff24hMs) {
          // For catalog/log tabs, show items from the last 24h before first visit
          unseen++;
        }
      } else {
        // Tab was visited previously: count any new item not in seenKeys
        // whose timestamp is newer than lastSeenMs (or has no timestamp / just arrived)
        if (lastSeenMs == null ||
            entry.timestampMs == 0 ||
            entry.timestampMs > lastSeenMs) {
          unseen++;
        } else if (!seenKeys.contains(entry.key)) {
          // Also count newly arrived IDs that were not present when tab was last opened
          unseen++;
        }
      }
    }

    return unseen;
  }

  void _recomputeAllUnseenCounts() {
    if (!_prefsLoaded) return;
    final Map<int, int> nextCounts = {};
    for (int i = 0; i < _tabTitles.length; i++) {
      nextCounts[i] = _computeUnseenCountForTab(i);
    }
    if (mounted) {
      setState(() {
        _unseenCounts.addAll(nextCounts);
      });
    } else {
      _unseenCounts.addAll(nextCounts);
    }
  }

  int get _totalUnseenAcrossTabs {
    int sum = 0;
    for (final c in _unseenCounts.values) {
      sum += c;
    }
    return sum;
  }

  Widget _buildTabCountBadge(int count, {bool isSelected = false}) {
    if (count <= 0) return const SizedBox.shrink();
    final String label = count > 99 ? '99+' : '$count';
    return Container(
      constraints: const BoxConstraints(minWidth: 22, minHeight: 20),
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: isSelected
            ? const Color(0xFF00FF88)
            : const Color(0xFFFF3B5C),
        borderRadius: BorderRadius.circular(999),
        boxShadow: [
          BoxShadow(
            color: (isSelected
                    ? const Color(0xFF00FF88)
                    : const Color(0xFFFF3B5C))
                .withOpacity(0.35),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Text(
        label,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: isSelected ? Colors.black : Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w900,
          height: 1.1,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final int totalUnseen = _totalUnseenAcrossTabs;

    return Scaffold(
      backgroundColor: ThemeService.bg,
      onDrawerChanged: (isOpened) {
        if (isOpened) {
          _recomputeAllUnseenCounts();
          unawaited(_syncBadgeSourcesLightweight(force: false));
        }
      },
      appBar: AppBar(
        backgroundColor: ThemeService.card,
        title: Row(
          children: [
            Expanded(
              child: Text(
                _tabTitles[_currentIndex],
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (totalUnseen > 0) ...[
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFFFF3B5C).withOpacity(0.16),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: const Color(0xFFFF3B5C).withOpacity(0.6),
                  ),
                ),
                child: Text(
                  '$totalUnseen new',
                  style: const TextStyle(
                    color: Color(0xFFFF3B5C),
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ],
        ),
        iconTheme: IconThemeData(color: ThemeService.textPrimary),
        actions: [
          IconButton(
            tooltip: 'Refresh Counts',
            icon: _isRefreshingBadges
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Color(0xFF00FF88),
                    ),
                  )
                : Icon(
                    Icons.refresh_rounded,
                    color: ThemeService.textSecondary,
                  ),
            onPressed: () {
              unawaited(_syncBadgeSourcesLightweight(force: true));
            },
          ),
        ],
      ),
      drawer: Drawer(
        backgroundColor: ThemeService.card,
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            DrawerHeader(
              decoration: const BoxDecoration(color: Color(0xFF00FF88)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Admin Dashboard',
                          style: TextStyle(
                            color: Colors.black,
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                      if (totalUnseen > 0)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '$totalUnseen Unseen',
                            style: const TextStyle(
                              color: Color(0xFF00FF88),
                              fontSize: 11,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${_tabTitles.length} Modular Tabs Panel',
                    style: TextStyle(
                      color: Colors.black.withOpacity(0.8),
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            for (final int i in _drawerTabOrder)
              ListTile(
                selected: _currentIndex == i,
                selectedTileColor: const Color(0xFF00FF88).withOpacity(0.15),
                leading: Icon(
                  _getIconForIndex(i),
                  color: _currentIndex == i
                      ? const Color(0xFF00FF88)
                      : ThemeService.textSecondary,
                  size: 20,
                ),
                title: Text(
                  _tabTitles[i],
                  style: TextStyle(
                    color: _currentIndex == i
                        ? const Color(0xFF00FF88)
                        : ThemeService.textPrimary,
                    fontWeight:
                        _currentIndex == i ? FontWeight.bold : FontWeight.normal,
                    fontSize: 13,
                  ),
                ),
                trailing: (_unseenCounts[i] ?? 0) > 0
                    ? _buildTabCountBadge(
                        _unseenCounts[i]!,
                        isSelected: _currentIndex == i,
                      )
                    : null,
                onTap: () {
                  setState(() {
                    _currentIndex = i;
                    _mountedTabIndices.add(i);
                    _unseenCounts[i] = 0;
                  });
                  unawaited(_markTabAsSeen(i));
                  Navigator.pop(context); // Drawer close karein
                },
              ),
          ],
        ),
      ),
      // Yahan body mein sirf visited tabs mount kiye jate hain taake 17 tabs ek sath database query na karein
      body: IndexedStack(
        index: _currentIndex,
        children: [
          for (int i = 0; i < _adminTabs.length; i++)
            _mountedTabIndices.contains(i)
                ? _adminTabs[i]
                : const SizedBox.shrink(),
        ],
      ),
    );
  }

  IconData _getIconForIndex(int index) {
    switch (index) {
      case 0:
        return Icons.emoji_events_rounded;
      case 1:
        return Icons.view_carousel_rounded;
      case 2:
        return Icons.people_rounded;
      case 3:
        return Icons.sports_esports_rounded;
      case 4:
        return Icons.verified_rounded;
      case 5:
        return Icons.verified_user_rounded;
      case 6:
        return Icons.flash_on_rounded;
      case 7:
        return Icons.card_giftcard_rounded;
      case 8:
        return Icons.phone_android_rounded;
      case 9:
        return Icons.history_rounded;
      case 10:
        return Icons.dynamic_feed_rounded;
      case 11:
        return Icons.sports_esports_rounded;
      case 12:
        return Icons.report_rounded;
      case 13:
        return Icons.monetization_on_rounded;
      case 14:
        return Icons.group_rounded;
      case 15:
        return Icons.rate_review_rounded;
      case 16:
        return Icons.history_edu_rounded;
      case 17:
        return Icons.analytics_rounded;
      case 18:
        return Icons.payments_rounded;
      case 19:
        return Icons.fact_check_rounded;
      default:
        return Icons.folder_rounded;
    }
  }
}