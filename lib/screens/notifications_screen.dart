// ===============================================================================
// EXACT DIFF — Dynamic Thematic Avatars, Real-time Unread Count & Theme Support
// -------------------------------------------------------------------------------
// File: lib/screens/notifications_screen.dart
// ===============================================================================

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:easy_localization/easy_localization.dart';
import '../constants/gamer_theme.dart';
import '../models/notification_model.dart';
import '../services/gamer_auth_service.dart';
import '../services/supabase_service.dart';
import '../services/notification_service.dart';
import '../services/dm_group_chat_service.dart';
import '../services/live_stream_service.dart';
import '../services/challenge_service.dart';
import '../services/theme_service.dart';
import '../services/team_service.dart';
import '../services/tournament_entry_payment_service.dart';
import '../services/tournament_payout_service.dart';
import '../widgets/gamer_avatar.dart';
import '../widgets/payout_receipt_preview_dialog.dart';
import '../widgets/reward_currency_icon.dart';
import '../widgets/tournament_payout_banner.dart';
import '../widgets/tournament_payout_form_sheet.dart';
import 'gamer_chat_screen.dart';
import 'gamer_profile_screen.dart';
import 'team_match_room_screen.dart';
import 'team_profile_screen.dart';
import 'teams_screen.dart';
import 'coin_wallet_screen.dart';
import 'coin_store_screen.dart';
import 'gamer_rooms_screen.dart';
import 'leaderboard_screen.dart';
import 'live_stream_room_screen.dart';
import 'tournament_detail_screen.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  final NotificationService _notificationService = NotificationService();
  int _selectedFilterIndex = 0; // 0: All, 1: Payouts, 2: Unread, 3: Social, 4: Matches, 5: Coins
  List<InAppNotification>? _localNotifications;
  Key _streamKey = UniqueKey();
  final Set<String> _locallyReadIds = {};
  Timer? _timeAgoRefreshTimer;

  String get _currentUid =>
      GamerAuthService().currentUid ?? SupabaseService.client.auth.currentUser?.id ?? '';

  String _formatNotifText(String text) {
    if (text.isEmpty) return '';
    String normalized = text;
    if (normalized.contains('Giveaway Reward Delivered')) {
      normalized = normalized
          .replaceAll('🎁 Giveaway Reward Delivered!', '🏆 Tournament Reward Delivered!')
          .replaceAll('Giveaway Reward Delivered!', '🏆 Tournament Reward Delivered!')
          .replaceAll('Giveaway Reward Delivered', 'Tournament Reward Delivered');
    }
    if (normalized.contains('wallet_referral_bonus_reason')) {
      normalized = normalized.replaceAll(
        'wallet_referral_bonus_reason',
        'Referral coin bonus credited to your G-Coins wallet',
      );
    }
    if (normalized.contains('wallet_referral_bonus_title')) {
      normalized = normalized.replaceAll(
        'wallet_referral_bonus_title',
        'Referral Bonus!',
      );
    }
    // Strip legacy hardcoded 1,500 Scale / 1,500 PKR / Diamonds or UC Pool breakdown phrases
    normalized = normalized
        .replaceAll(
          RegExp(
            r'\s*Your calculated share is\s+[\d,]+\s*PKR\s*\([^)]*\)\.?',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(r'\bYour\s+[\d,]+\s*PKR\s+payout\b', caseSensitive: false),
          'Your direct payout',
        )
        .replaceAll(
          RegExp(
            r'\s*\(\s*1,500\s*(?:Scale|PKR(?:\s+(?:Share|Pool|Prize|Equivalent))?)\s*\)',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(
            r'\s*\(\s*\d+\s*(?:Diamonds|UC)[^)]*Pool\s*\)',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(
            r'\s*[•\-]?\s*\(?1,500\s*(?:Scale|PKR)(?:\s+(?:pool|share|prize|equivalent))?\)?',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'\(\s*\)'), '')
        .replaceAll(RegExp(r'\s+\)'), ')')
        .replaceAll(RegExp(r' {2,}'), ' ')
        .trim();
    final translated = normalized.tr();
    return (translated.isNotEmpty && translated != normalized)
        ? translated
        : normalized;
  }

  @override
  void initState() {
    super.initState();
    _notificationService.refreshUnreadCount(_currentUid);
    TournamentPayoutService.revisionNotifier.addListener(_onPayoutRevisionChanged);
    _syncUserPayoutRequests(forceRefresh: false);
    // Refresh relative timestamps ("1m ago", "2m ago", etc.) live while viewing
    _timeAgoRefreshTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    TournamentPayoutService.revisionNotifier.removeListener(_onPayoutRevisionChanged);
    _timeAgoRefreshTimer?.cancel();
    super.dispose();
  }

  void _onPayoutRevisionChanged() {
    if (!mounted) return;
    _syncUserPayoutRequests(forceRefresh: true);
  }

  Future<void> _syncUserPayoutRequests({bool forceRefresh = false}) async {
    final uid = _currentUid.trim();
    if (uid.isEmpty) return;
    try {
      await TournamentPayoutService.fetchMyPayoutRequests(
        userId: uid,
        forceRefresh: forceRefresh,
      );
      if (mounted) setState(() {});
    } catch (_) {}
  }

  TournamentPayoutRequest? _findSyncedPayoutForNotif(InAppNotification notif) {
    final uid = _currentUid.trim();
    if (uid.isEmpty) return null;
    final data = notif.data ?? const <String, dynamic>{};
    final rawTId =
        (data['tournament_id'] ?? data['tournamentId'] ?? '').toString().trim();
    if (rawTId.isEmpty) return null;
    final cleanTarget = SupabaseService.extractTournamentIdFromKey(rawTId)
        .trim()
        .toLowerCase();
    final cached = TournamentPayoutService.getCachedRequestsForUser(uid);
    for (final req in cached) {
      if (req.tournamentId.trim().toLowerCase() == cleanTarget) {
        return req;
      }
    }
    return null;
  }

  String? _resolvePayoutReceiptUrl(
    InAppNotification notif, {
    TournamentPayoutRequest? synced,
  }) {
    if (synced != null &&
        TournamentPayoutService.isValidReceiptUrl(synced.proofImageUrl)) {
      return synced.proofImageUrl!.trim();
    }
    final data = notif.data ?? const <String, dynamic>{};
    for (final key in const ['proof_image_url', 'receipt_url', 'proofUrl']) {
      final candidate = (data[key] ?? '').toString().trim();
      if (TournamentPayoutService.isValidReceiptUrl(candidate)) {
        return candidate;
      }
    }
    return null;
  }

  bool _isPayoutOrRewardNotification(InAppNotification n) {
    final t = n.type.trim().toLowerCase();
    final title = n.title.trim().toLowerCase();
    final body = n.body.trim().toLowerCase();
    final data = n.data ?? const <String, dynamic>{};

    if (t.startsWith('tournament_payout') ||
        t.contains('payout') ||
        t.contains('payment') ||
        t.contains('withdraw') ||
        t.contains('reward') ||
        t.contains('milestone') ||
        t.contains('uc_claim') ||
        t.contains('diamond_claim') ||
        t == 'claim_approved' ||
        t == 'claim_rejected' ||
        t == 'claim_submitted') {
      return true;
    }

    if (_isRewardSentNotification(n)) return true;

    if (title.contains('payout') ||
        title.contains('payment receipt') ||
        title.contains('weekly reward') ||
        title.contains('reward champion') ||
        title.contains('milestone reward') ||
        title.contains('claim reward') ||
        title.contains('reward approved') ||
        title.contains('reward delivered') ||
        title.contains('reward sent') ||
        body.contains('direct payout') ||
        body.contains('submit payout details') ||
        body.contains('payout details') ||
        body.contains('payment receipt') ||
        body.contains('easypaisa') ||
        body.contains('jazzcash') ||
        body.contains('weekly reward') ||
        body.contains('milestone reward')) {
      return true;
    }

    if (data.containsKey('calculated_share_pkr') ||
        data.containsKey('payout_method') ||
        data.containsKey('claim_code') ||
        data.containsKey('claimCode') ||
        data.containsKey('milestone_id')) {
      return true;
    }

    return false;
  }

  ({String label, Color color, IconData icon}) _resolvePayoutHighlightMeta(
    InAppNotification notif,
  ) {
    final t = notif.type.trim().toLowerCase();
    final title = notif.title.trim().toLowerCase();
    final body = notif.body.trim().toLowerCase();
    final data = notif.data ?? const <String, dynamic>{};
    final dataStatus = (data['status'] ?? '').toString().trim().toLowerCase();
    final synced =
        t.startsWith('tournament_payout') ? _findSyncedPayoutForNotif(notif) : null;

    if (synced != null) {
      if (synced.isPaid) {
        return (
          label: 'PAID',
          color: const Color(0xFF10B981),
          icon: Icons.verified_rounded,
        );
      }
      if (synced.isRejected) {
        return (
          label: 'ACTION NEEDED',
          color: const Color(0xFFFF4655),
          icon: Icons.warning_amber_rounded,
        );
      }
      if (synced.isSubmitted) {
        return (
          label: 'SUBMITTED',
          color: const Color(0xFF38BDF8),
          icon: Icons.hourglass_top_rounded,
        );
      }
      return (
        label: 'ACTION NEEDED',
        color: const Color(0xFFF59E0B),
        icon: Icons.priority_high_rounded,
      );
    }

    if (t == 'tournament_payout_paid' ||
        dataStatus == 'paid' ||
        dataStatus == 'delivered' ||
        _isRewardSentNotification(notif) ||
        title.contains('payout sent') ||
        title.contains('payout paid') ||
        body.contains('has been paid') ||
        body.contains('payment receipt')) {
      return (
        label: 'PAID',
        color: const Color(0xFF10B981),
        icon: Icons.verified_rounded,
      );
    }

    if (t == 'tournament_payout_rejected' ||
        dataStatus == 'rejected' ||
        title.contains('rejected') ||
        body.contains('re-submit')) {
      return (
        label: 'ACTION NEEDED',
        color: const Color(0xFFFF4655),
        icon: Icons.warning_amber_rounded,
      );
    }

    if (t == 'tournament_payout_ready' ||
        t == 'tournament_payout_pending' ||
        t == 'tournament_payout_action' ||
        dataStatus == 'pending_details' ||
        title.contains('submit payout') ||
        title.contains('action needed') ||
        title.contains('claim your') ||
        body.contains('submit payout details') ||
        body.contains('submit your payout')) {
      return (
        label: 'ACTION NEEDED',
        color: const Color(0xFFF59E0B),
        icon: Icons.priority_high_rounded,
      );
    }

    if (t == 'tournament_payout_submitted' ||
        dataStatus == 'submitted' ||
        title.contains('submitted') ||
        body.contains('payout submitted') ||
        body.contains('in admin queue') ||
        body.contains('under review')) {
      return (
        label: 'SUBMITTED',
        color: const Color(0xFF38BDF8),
        icon: Icons.hourglass_top_rounded,
      );
    }

    return (
      label: 'REWARD',
      color: const Color(0xFFF59E0B),
      icon: Icons.emoji_events_rounded,
    );
  }

  List<InAppNotification> _filterNotifications(List<InAppNotification> list) {
    switch (_selectedFilterIndex) {
      case 1:
        return list.where(_isPayoutOrRewardNotification).toList();
      case 2:
        return list
            .where((n) => !n.isRead && !_locallyReadIds.contains(n.id))
            .toList();
      case 3:
        return list
            .where((n) =>
                n.type == 'follow' ||
                n.type == 'post_like' ||
                n.type == 'like' ||
                n.type == 'post_comment' ||
                n.type == 'comment' ||
                n.type.startsWith('live_stream'))
            .toList();
      case 4:
        return list
            .where((n) =>
                n.type.contains('challenge') ||
                n.type.contains('team') ||
                n.type.contains('proof') ||
                n.type.contains('match') ||
                n.type.contains('tournament') ||
                n.type.contains('room'))
            .toList();
      case 5:
        return list.where((n) {
          final t = n.type.toLowerCase();
          final b = n.body.toLowerCase();
          return t.contains('coin') ||
              t.contains('store') ||
              t.contains('perk') ||
              t.contains('bonus') ||
              t.contains('reward') ||
              t.contains('payout') ||
              t.contains('referral') ||
              b.contains('wallet_referral_bonus_reason');
        }).toList();
      case 0:
      default:
        return list;
    }
  }

  bool _isRewardSentNotification(InAppNotification notif) {
    final lowerType = notif.type.trim().toLowerCase();
    final lowerTitle = notif.title.trim().toLowerCase();
    final lowerBody = notif.body.toLowerCase();
    final data = notif.data ?? {};
    final hasDeliveryProofInData = (data['proof_image_url'] ??
                data['delivery_proof_url'] ??
                data['proof_url'] ??
                '')
            .toString()
            .trim()
            .isNotEmpty &&
        (lowerType.contains('reward') || lowerType.contains('claim'));
    return lowerType == 'reward_claim_delivered' ||
        lowerType == 'reward_delivered' ||
        lowerType == 'tournament_reward_delivered' ||
        lowerTitle.startsWith('reward sent') ||
        lowerTitle.contains('reward sent') ||
        lowerTitle.contains('reward delivered') ||
        lowerBody.contains('reward sent') ||
        lowerBody.contains('reward has been sent') ||
        lowerBody.contains('reward delivered') ||
        lowerBody.contains('has been delivered') ||
        notif.body.contains('آپ کا ریوارڈ بھیج دیا گیا ہے') ||
        hasDeliveryProofInData;
  }

  /// Extracts a concise reward amount/details string (e.g. "310 Diamonds (750 PKR Share) • free")
  /// from structured notification data or the notification body so it can be emphasized inside the card.
  String _extractRewardHighlightSummary(InAppNotification notif) {
    final data = notif.data ?? {};
    for (final key in const [
      'reward_label',
      'rewardLabel',
      'reward_text',
      'reward_amount',
      'rewardAmount',
      'prize_label',
      'prizeLabel',
      'reward',
    ]) {
      final val = (data[key] ?? '').toString().trim();
      if (val.isNotEmpty && val.toLowerCase() != 'null') {
        return val;
      }
    }

    final body = _formatNotifText(notif.body);
    // Extract balanced parentheses immediately following "reward ("
    final lowerBody = body.toLowerCase();
    final markerIdx = lowerBody.indexOf('reward (');
    if (markerIdx != -1) {
      final openIdx = body.indexOf('(', markerIdx);
      if (openIdx != -1) {
        int depth = 0;
        for (int i = openIdx; i < body.length; i++) {
          final ch = body[i];
          if (ch == '(') {
            depth++;
          } else if (ch == ')') {
            depth--;
            if (depth == 0) {
              final extracted = body.substring(openIdx + 1, i).trim();
              if (extracted.isNotEmpty) return extracted;
              break;
            }
          }
        }
      }
    }

    // Fallback regex for explicit currency/reward quantities (e.g., "310 Diamonds", "60 UC", "500 G-Coins")
    final qtyMatch = RegExp(
      r'\b\d[\d,\.]*\s*(?:Diamonds?|UC|G-Coins?|Coins?|CP|VP|PKR|INR|USD)\b(?:\s*\([^)]*\))?',
      caseSensitive: false,
    ).firstMatch(body);
    if (qtyMatch != null) {
      return (qtyMatch.group(0) ?? '').trim();
    }

    return '';
  }

  String _extractRewardClaimCode(InAppNotification notif) {
    final data = notif.data ?? {};
    final fromData = (data['claim_code'] ?? data['claimCode'] ?? '').toString().trim();
    if (fromData.isNotEmpty) return fromData;
    final reg = RegExp(r'#RW-[0-9A-Za-z_-]+');
    final titleMatch = reg.firstMatch(notif.title);
    if (titleMatch != null) return titleMatch.group(0) ?? '';
    final bodyMatch = reg.firstMatch(notif.body);
    if (bodyMatch != null) return bodyMatch.group(0) ?? '';
    return '';
  }

  String _extractRewardGameUid(InAppNotification notif) {
    final data = notif.data ?? {};
    final fromData =
        (data['player_uid'] ?? data['playerUid'] ?? data['game_uid'] ?? '').toString().trim();
    if (fromData.isNotEmpty) return fromData;
    final reg = RegExp(r'Game UID:\s*([^\)\s•,]+)', caseSensitive: false);
    final match = reg.firstMatch(notif.body);
    if (match != null) return (match.group(1) ?? '').trim();
    return '';
  }

  String _resolveRewardDeliveryProofUrl(
    InAppNotification notif, {
    List<Map<String, dynamic>>? extraClaims,
  }) {
    // Check 24-hour (1-day) expiration on notification timestamp
    if (DateTime.now().toUtc().difference(notif.createdAt.toUtc()) >=
        const Duration(hours: 24)) {
      return '';
    }

    final data = notif.data ?? {};
    final String fromData = SupabaseService.extractProofImageUrlFromRow(data);
    if (fromData.isNotEmpty) return fromData;

    final String claimId =
        (data['claim_id'] ?? data['claimId'] ?? '').toString().trim();
    final String claimCode = _extractRewardClaimCode(notif).trim();

    // Never guess or fall back to another historical claim's proof image
    if (claimId.isEmpty && claimCode.isEmpty) {
      return '';
    }

    final List<Map<String, dynamic>> pool = [
      ...?extraClaims,
      ...?SupabaseService.cachedRewardClaims,
    ];

    for (final row in pool) {
      final String rowId = (row['id'] ?? '').toString().trim();
      final String rowCode = (row['claim_code'] ?? '').toString().trim();

      final bool matchedById = claimId.isNotEmpty && rowId == claimId;
      final bool matchedByCode =
          claimCode.isNotEmpty && rowCode.toLowerCase() == claimCode.toLowerCase();

      if (matchedById || matchedByCode) {
        if (SupabaseService.isProofImageExpired24h(row)) {
          return '';
        }
        return SupabaseService.extractProofImageUrlFromRow(row);
      }
    }
    return '';
  }

  void _openFullScreenDeliveryProof(String imageUrl, String claimCode) {
    if (!TournamentPayoutService.isValidReceiptUrl(imageUrl)) return;
    PayoutReceiptPreviewDialog.show(
      context,
      imageUrl: imageUrl,
      title: 'Delivery Proof Receipt',
      subtitle: claimCode.isNotEmpty ? 'Claim ID: $claimCode' : null,
    );
  }

  void _showRewardSentPopupDialog(InAppNotification notif) {
    final bool isDark = ThemeService.isDarkMode;
    final String claimCode = _extractRewardClaimCode(notif);
    final String gameUid = _extractRewardGameUid(notif);
    final Color accentGreen = isDark ? GamerTheme.neonGreen : const Color(0xFF059669);
    final bool isExpired24h =
        DateTime.now().toUtc().difference(notif.createdAt.toUtc()) >=
            const Duration(hours: 24);
    String resolvedProofUrl = _resolveRewardDeliveryProofUrl(notif);
    bool triedLookup = resolvedProofUrl.isNotEmpty || isExpired24h;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          if (!triedLookup) {
            triedLookup = true;
            SupabaseService.fetchRewardClaims(userId: _currentUid, limit: 20).then((claims) {
              if (!ctx.mounted) return;
              final found = _resolveRewardDeliveryProofUrl(
                notif,
                extraClaims: claims,
              );
              if (found.isNotEmpty && found != resolvedProofUrl) {
                setModalState(() {
                  resolvedProofUrl = found;
                });
              }
            }).catchError((_) {});
          }

          return AlertDialog(
            backgroundColor: ThemeService.card,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(
                color: accentGreen.withOpacity(0.6),
                width: 1.3,
              ),
            ),
            titlePadding: const EdgeInsets.fromLTRB(18, 18, 18, 8),
            contentPadding: const EdgeInsets.fromLTRB(18, 6, 18, 14),
            actionsPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: accentGreen.withOpacity(0.15),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.verified_rounded,
                    color: accentGreen,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    (notif.type.toLowerCase().contains('tournament') ||
                            notif.title.toLowerCase().contains('tournament') ||
                            notif.title.toLowerCase().contains('giveaway reward delivered') ||
                            ((notif.data?['week_key'] ?? '')
                                .toString()
                                .toLowerCase()
                                .startsWith('tourn_')))
                        ? 'Tournament Reward Delivered! 🏆'
                        : 'Reward Sent! 🎁',
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Check your game account! Your reward has been sent from Gamers ID / Admin.',
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      height: 1.4,
                    ),
                  ),
                  if (claimCode.isNotEmpty || gameUid.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: ThemeService.cardSecondary,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: ThemeService.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (claimCode.isNotEmpty)
                            Text(
                              'Claim ID: $claimCode',
                              style: TextStyle(
                                color: isDark ? const Color(0xFFFFD700) : const Color(0xFFB45309),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          if (claimCode.isNotEmpty && gameUid.isNotEmpty)
                            const SizedBox(height: 4),
                          if (gameUid.isNotEmpty)
                            Text(
                              'Game UID: $gameUid',
                              style: TextStyle(
                                color: accentGreen,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (resolvedProofUrl.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Icon(
                          Icons.verified_user_rounded,
                          color: accentGreen,
                          size: 15,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Reward Delivery Proof Screenshot',
                            style: TextStyle(
                              color: accentGreen,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    GestureDetector(
                      onTap: () => _openFullScreenDeliveryProof(
                        resolvedProofUrl,
                        claimCode,
                      ),
                      child: Container(
                        width: double.infinity,
                        constraints: const BoxConstraints(maxHeight: 220),
                        decoration: BoxDecoration(
                          color: Colors.black26,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: accentGreen.withOpacity(0.5),
                            width: 1.2,
                          ),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(11),
                          child: Stack(
                            alignment: Alignment.bottomRight,
                            children: [
                              CachedNetworkImage(
                                imageUrl: resolvedProofUrl,
                                width: double.infinity,
                                height: 200,
                                fit: BoxFit.cover,
                                placeholder: (_, __) => const SizedBox(
                                  height: 160,
                                  child: Center(
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Color(0xFF00FF88),
                                    ),
                                  ),
                                ),
                                errorWidget: (_, __, ___) => SizedBox(
                                  height: 120,
                                  child: Center(
                                    child: Text(
                                      'Proof image unavailable',
                                      style: TextStyle(
                                        color: ThemeService.textSecondary,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Container(
                                margin: const EdgeInsets.all(8),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black87,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.zoom_in_rounded,
                                      color: Color(0xFF00FF88),
                                      size: 14,
                                    ),
                                    SizedBox(width: 4),
                                    Text(
                                      'Tap to View Proof',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const CoinWalletScreen(initialPage: 1),
                    ),
                  );
                },
                child: Text(
                  'View Rewards History',
                  style: TextStyle(
                    color: accentGreen,
                    fontWeight: FontWeight.w800,
                    fontSize: 12.5,
                  ),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: GamerTheme.neonGreen,
                  foregroundColor: Colors.black,
                  elevation: 0,
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => Navigator.pop(ctx),
                child: const Text(
                  'OK',
                  style: TextStyle(
                    color: Colors.black,
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  void _handleNotificationTap(InAppNotification notif) async {
    final notifId = notif.id;
    if (!notif.isRead && !_locallyReadIds.contains(notifId)) {
      setState(() {
        _locallyReadIds.add(notifId);
      });
      await _notificationService.markAsRead(notifId);
    }

    final data = notif.data ?? {};
    final matchId = data['match_id'] ?? data['matchId'];
    final tournamentId = data['tournament_id'] ?? data['tournamentId'];
    final teamId = (data['team_id'] ?? data['teamId'])?.toString().trim();
    final streamId = (data['stream_id'] ?? data['streamId'])?.toString().trim();
    final senderId = notif.senderId;

    if (!mounted) return;

    final lowerType = notif.type.trim().toLowerCase();
    final String groupId =
        (data['group_id'] ?? data['groupId'] ?? '').toString().trim();

    if (lowerType.startsWith('tournament_payout')) {
      await _openPayoutFormFromNotification(notif);
      return;
    }

    if (_isRewardSentNotification(notif)) {
      _showRewardSentPopupDialog(notif);
      return;
    }

    if (lowerType == 'group_message' && groupId.isNotEmpty) {
      final group = DmGroupChatService().getCachedGroup(groupId);
      if (group != null) {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => GamerChatScreen(groupChat: group)),
        );
        return;
      }
    }

    if (lowerType == 'direct_message' ||
        lowerType == 'chat' ||
        lowerType == 'message' ||
        lowerType == 'dm') {
      final chatPartnerId = (senderId ??
              data['sender_id'] ??
              data['senderId'] ??
              '')
          .toString()
          .trim();
      if (chatPartnerId.isNotEmpty &&
          chatPartnerId != 'admin' &&
          chatPartnerId != _currentUid) {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => GamerChatScreen(
              otherUserId: chatPartnerId,
              otherUserName: (notif.senderName ?? data['sender_name'] ?? 'Gamer')
                  .toString()
                  .trim(),
              otherUserPhoto:
                  (notif.senderAvatar ?? data['sender_avatar'] ?? '').toString(),
            ),
          ),
        );
        return;
      }
    }

    if (lowerType.startsWith('live_stream') || (streamId != null && streamId.isNotEmpty)) {
      final fallbackHostId = (data['host_id'] ??
              data['hostId'] ??
              data['sender_id'] ??
              data['senderId'] ??
              senderId ??
              '')
          .toString()
          .trim();
      String fallbackHostName = (data['host_name'] ??
              data['hostName'] ??
              data['sender_name'] ??
              data['senderName'] ??
              notif.senderName ??
              '')
          .toString()
          .trim();
      if (fallbackHostName.isEmpty) {
        fallbackHostName = LiveStreamService.extractHostNameFromLiveTitle(
          notif.title,
        );
      }
      final fallbackHostAvatar = (data['host_avatar'] ??
              data['hostAvatar'] ??
              data['sender_avatar'] ??
              data['senderAvatar'] ??
              notif.senderAvatar ??
              '')
          .toString()
          .trim();
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => LiveStreamRoomScreen(
            isHost: false,
            streamId: streamId,
            fallbackHostId: fallbackHostId.isNotEmpty ? fallbackHostId : null,
            fallbackHostName:
                fallbackHostName.isNotEmpty ? fallbackHostName : null,
            fallbackHostAvatar:
                fallbackHostAvatar.isNotEmpty ? fallbackHostAvatar : null,
          ),
        ),
      );
      return;
    }

    if (lowerType == 'store_purchase' || lowerType == 'perk_expiry') {
      Navigator.push(context, MaterialPageRoute(builder: (_) => const CoinStoreScreen()));
      return;
    }

    final lowerTitle = notif.title.trim().toLowerCase();
    final lowerBody = notif.body.toLowerCase();
    final bool isReferralCoinBonus = lowerType.contains('referral') ||
        lowerBody.contains('wallet_referral_bonus_reason') ||
        lowerTitle.contains('referral bonus') ||
        lowerBody.contains('referral bonus') ||
        lowerBody.contains('referral coin');
    final bool isPersonalCoinActivity = isReferralCoinBonus ||
        lowerType == 'coin_reward' ||
        lowerType == 'ad_reward' ||
        lowerType == 'daily_bonus' ||
        lowerType == 'welcome_bonus' ||
        lowerType.contains('coin') ||
        lowerType.contains('bonus');

    if (isPersonalCoinActivity ||
        lowerType.contains('reward') ||
        lowerType.contains('claim')) {
      final bool openRewardsPage = !isPersonalCoinActivity &&
          (lowerType.contains('reward') || lowerType.contains('claim'));
      final bool openPassbook = isReferralCoinBonus ||
          (!openRewardsPage && isPersonalCoinActivity);
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => CoinWalletScreen(
            initialPage: openRewardsPage ? 1 : 0,
            openPassbookOnStart: openPassbook,
          ),
        ),
      );
      return;
    }

    if (lowerType.contains('tournament') ||
        (tournamentId != null && tournamentId.toString().trim().isNotEmpty)) {
      _navigateToTournament(notif);
      return;
    }

    if (lowerType.contains('team') || (teamId != null && teamId.isNotEmpty)) {
      if (teamId != null && teamId.isNotEmpty) {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => TeamProfileScreen(teamId: teamId)),
        );
      } else {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const TeamsScreen()),
        );
      }
      return;
    }

    if (lowerType.contains('dispute') ||
        lowerType.contains('room') ||
        lowerType.contains('proof')) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => const GamerRoomsScreen()));
      return;
    }

    if (matchId != null && matchId.toString().isNotEmpty) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => TeamMatchRoomScreen(matchId: matchId.toString())),
      );
      return;
    }

    if (senderId != null && senderId.isNotEmpty && senderId != 'admin' && senderId != _currentUid) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => GamerProfileScreen(userId: senderId)),
      );
      return;
    }
  }

  Future<void> _confirmClearAll() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: ThemeService.border),
        ),
        title: Row(
          children: [
            const Icon(Icons.delete_sweep_rounded, color: Color(0xFFFF4655), size: 22),
            const SizedBox(width: 8),
            Text(
              'clear_all_activities_title'.tr(),
              style: const TextStyle(color: Color(0xFFFF4655), fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ],
        ),
        content: Text(
          'clear_all_activities_desc'.tr(),
          style: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('btn_cancel'.tr(), style: TextStyle(color: ThemeService.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('btn_clear_all'.tr(), style: const TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirm == true) {
      setState(() {
        _localNotifications = [];
        _locallyReadIds.clear();
        _streamKey = UniqueKey();
      });

      await _notificationService.clearAll(_currentUid);

      if (mounted) {
        setState(() {
          _localNotifications = [];
          _locallyReadIds.clear();
          _streamKey = UniqueKey();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('all_notifs_cleared_msg'.tr()),
            backgroundColor: const Color(0xFF1877F2),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return Scaffold(
          backgroundColor: ThemeService.bg,
          appBar: AppBar(
            backgroundColor: ThemeService.appBarBg,
            elevation: ThemeService.isDarkMode ? 0 : 1,
            title: Text(
              'activities_and_notifications_title'.tr(),
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontWeight: FontWeight.bold,
              ),
            ),
            actions: [
              IconButton(
                tooltip: 'mark_all_read_tooltip'.tr(),
                icon: const Icon(Icons.done_all_rounded, color: Color(0xFF1877F2), size: 22),
                onPressed: () async {
                  setState(() {
                    if (_localNotifications != null) {
                      for (final n in _localNotifications!) {
                        _locallyReadIds.add(n.id);
                      }
                    }
                  });
                  await _notificationService.markAllAsRead(_currentUid);
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('all_marked_read_msg'.tr()),
                        backgroundColor: const Color(0xFF00FF88),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  }
                },
              ),
              IconButton(
                tooltip: 'clear_all_tooltip'.tr(),
                icon: Icon(Icons.delete_outline_rounded, color: ThemeService.textSecondary, size: 22),
                onPressed: _confirmClearAll,
              ),
            ],
          ),
          body: StreamBuilder<List<InAppNotification>>(
            key: _streamKey,
            stream: _notificationService.notificationsStream(_currentUid),
            builder: (context, snapshot) {
              if (snapshot.hasData) {
                _localNotifications = snapshot.data;
              }

              final allNotifs = _localNotifications ?? snapshot.data ?? [];
              final int payoutCount =
                  allNotifs.where(_isPayoutOrRewardNotification).length;
              final int unreadCount = allNotifs
                  .where((n) => !n.isRead && !_locallyReadIds.contains(n.id))
                  .length;
              final filtered = _filterNotifications(allNotifs);

              return Column(
                children: [
                  _buildFilterTabs(
                    payoutCount: payoutCount,
                    unreadCount: unreadCount,
                  ),
                  Expanded(
                    child: (snapshot.connectionState ==
                                ConnectionState.waiting &&
                            !snapshot.hasData &&
                            _localNotifications == null)
                        ? const Center(
                            child: CircularProgressIndicator(
                              color: Color(0xFF1877F2),
                            ),
                          )
                        : filtered.isEmpty
                            ? SingleChildScrollView(
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  6,
                                  14,
                                  24,
                                ),
                                child: Column(
                                  children: [
                                    const TournamentPayoutBanner(
                                      margin: EdgeInsets.only(bottom: 12),
                                    ),
                                    _buildEmptyState(),
                                  ],
                                ),
                              )
                            : ListView.builder(
                                padding:
                                    const EdgeInsets.fromLTRB(14, 6, 14, 24),
                                itemCount: filtered.length + 1,
                                itemBuilder: (context, index) {
                                  if (index == 0) {
                                    return const TournamentPayoutBanner(
                                      margin: EdgeInsets.only(bottom: 8),
                                    );
                                  }
                                  final notif = filtered[index - 1];
                                  return Padding(
                                    padding: EdgeInsets.only(
                                      bottom:
                                          index < filtered.length ? 8 : 0,
                                    ),
                                    child: _buildNotificationCard(notif),
                                  );
                                },
                              ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildFilterTabs({
    required int payoutCount,
    required int unreadCount,
  }) {
    final tabs = [
      {
        'key': 'filter_tab_all'.tr(),
        'icon': Icons.all_inbox_rounded,
        'accent': const Color(0xFF1877F2),
        'count': 0,
        'isPayoutTab': false,
      },
      {
        'key': 'Payouts',
        'icon': Icons.payments_rounded,
        'accent': const Color(0xFF10B981),
        'count': payoutCount,
        'isPayoutTab': true,
      },
      {
        'key': 'filter_tab_unread'.tr(),
        'icon': Icons.mark_email_unread_rounded,
        'accent': const Color(0xFF1877F2),
        'count': unreadCount,
        'isPayoutTab': false,
      },
      {
        'key': 'filter_tab_social'.tr(),
        'icon': Icons.people_rounded,
        'accent': const Color(0xFF1877F2),
        'count': 0,
        'isPayoutTab': false,
      },
      {
        'key': 'filter_tab_matches'.tr(),
        'icon': Icons.sports_esports_rounded,
        'accent': const Color(0xFF1877F2),
        'count': 0,
        'isPayoutTab': false,
      },
      {
        'key': 'filter_tab_coins'.tr(),
        'icon': Icons.monetization_on_rounded,
        'accent': const Color(0xFF1877F2),
        'count': 0,
        'isPayoutTab': false,
      },
    ];

    return Container(
      height: 44,
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        scrollDirection: Axis.horizontal,
        itemCount: tabs.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, idx) {
          final isSelected = _selectedFilterIndex == idx;
          final tab = tabs[idx];
          final Color accent = tab['accent'] as Color;
          final int badgeCount = tab['count'] as int;
          final bool isPayoutTab = tab['isPayoutTab'] == true;
          final bool showBadge = isPayoutTab || badgeCount > 0;

          final Color bgColor = isSelected
              ? accent.withOpacity(0.20)
              : (isPayoutTab && badgeCount > 0
                  ? accent.withOpacity(0.09)
                  : ThemeService.cardSecondary);
          final Color borderColor = isSelected
              ? accent
              : (isPayoutTab && badgeCount > 0
                  ? accent.withOpacity(0.55)
                  : ThemeService.border);
          final Color fgColor = isSelected
              ? accent
              : (isPayoutTab && badgeCount > 0
                  ? accent
                  : ThemeService.textSecondary);

          return GestureDetector(
            onTap: () => setState(() => _selectedFilterIndex = idx),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
              decoration: BoxDecoration(
                color: bgColor,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: borderColor,
                  width: isSelected ? 1.6 : (isPayoutTab ? 1.2 : 1.0),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    tab['icon'] as IconData,
                    size: 14.5,
                    color: fgColor,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    tab['key'] as String,
                    style: TextStyle(
                      color: fgColor,
                      fontSize: 12,
                      fontWeight: (isSelected || isPayoutTab)
                          ? FontWeight.w800
                          : FontWeight.w500,
                    ),
                  ),
                  if (showBadge) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? accent
                            : accent.withOpacity(
                                badgeCount > 0 ? 0.22 : 0.12,
                              ),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        '$badgeCount',
                        style: TextStyle(
                          color: isSelected
                              ? Colors.white
                              : (badgeCount > 0
                                  ? accent
                                  : ThemeService.textSecondary),
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildNotificationAvatar(
    InAppNotification notif,
    String senderPhoto,
    String senderName,
    String senderId, {
    bool isRewardDelivered = false,
  }) {
    final bool isUserEvent = !isRewardDelivered &&
        senderId.isNotEmpty &&
        senderId != 'admin' &&
        senderId != 'system' &&
        senderId != _currentUid &&
        !senderName.toLowerCase().contains('system') &&
        (notif.type == 'follow' ||
            notif.type.contains('like') ||
            notif.type.contains('comment') ||
            notif.type.contains('challenge') ||
            notif.type.contains('team'));

    if (isUserEvent) {
      return Stack(
        children: [
          GamerAvatar(
            photoUrl: senderPhoto,
            displayName: senderName,
            radius: 20,
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => GamerProfileScreen(userId: senderId)),
              );
            },
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: ThemeService.card,
                shape: BoxShape.circle,
              ),
              child: Icon(notif.iconData, color: notif.iconColor, size: 12),
            ),
          ),
        ],
      );
    }

    final detectedCurrency = RewardCurrencyIcon.detectType(
      '${notif.title} ${notif.body}',
    );

    if (isRewardDelivered) {
      final bool isDark = ThemeService.isDarkMode;
      return SizedBox(
        width: 44,
        height: 44,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              width: 44,
              height: 44,
              padding: const EdgeInsets.all(2.3),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color(0xFFFFD54F),
                    Color(0xFFF59E0B),
                    Color(0xFF10B981),
                  ],
                ),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFFF59E0B).withOpacity(isDark ? 0.42 : 0.32),
                    blurRadius: 10,
                    spreadRadius: 0.5,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: isDark
                        ? const [Color(0xFF2B2210), Color(0xFF182420)]
                        : const [Color(0xFFFFFBEB), Color(0xFFFEF3C7)],
                  ),
                ),
                child: Center(
                  child: detectedCurrency != null
                      ? RewardCurrencyIcon(type: detectedCurrency, size: 22)
                      : Icon(
                          Icons.emoji_events_rounded,
                          color: isDark ? const Color(0xFFFFD54F) : const Color(0xFFD97706),
                          size: 22,
                        ),
                ),
              ),
            ),
            PositionedDirectional(
              end: -2,
              bottom: -2,
              child: Container(
                padding: const EdgeInsets.all(1.5),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF1C170C) : Colors.white,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.check_circle_rounded,
                  color: Color(0xFF10B981),
                  size: 14,
                ),
              ),
            ),
          ],
        ),
      );
    }

    Color bgColor;
    Color iconColor;
    IconData icon;

    if (notif.type.toLowerCase().contains('payout') ||
        notif.type.toLowerCase().contains('payment')) {
      final payoutMeta = _resolvePayoutHighlightMeta(notif);
      bgColor = payoutMeta.color.withOpacity(0.18);
      iconColor = payoutMeta.color;
      icon = payoutMeta.label == 'PAID'
          ? Icons.verified_rounded
          : Icons.payments_rounded;
    } else if (notif.type == 'proof_rejected' || notif.type.contains('reject')) {
      bgColor = const Color(0xFFFF4655).withOpacity(0.16);
      iconColor = const Color(0xFFFF4655);
      icon = Icons.cancel_rounded;
    } else if (notif.type == 'proof_accepted' || notif.type.contains('accept') || notif.type.contains('win')) {
      bgColor = const Color(0xFFFFD700).withOpacity(0.20);
      iconColor = const Color(0xFFFFA000);
      icon = Icons.emoji_events_rounded;
    } else if (notif.type.contains('coin') || notif.type.contains('bonus') || notif.type.contains('reward')) {
      bgColor = const Color(0xFFFFD700).withOpacity(0.20);
      iconColor = const Color(0xFFFFA000);
      icon = Icons.monetization_on_rounded;
    } else if (notif.type.contains('store') || notif.type.contains('perk')) {
      bgColor = const Color(0xFF00E5FF).withOpacity(0.18);
      iconColor = const Color(0xFF0091EA);
      icon = Icons.shopping_bag_rounded;
    } else if (notif.type.contains('dispute') || notif.type.contains('report')) {
      bgColor = Colors.deepOrange.withOpacity(0.16);
      iconColor = Colors.deepOrange;
      icon = Icons.gavel_rounded;
    } else if (notif.type.contains('match') || notif.type.contains('tournament') || notif.type.contains('room')) {
      bgColor = const Color(0xFF1877F2).withOpacity(0.16);
      iconColor = const Color(0xFF1877F2);
      icon = Icons.sports_esports_rounded;
    } else {
      bgColor = notif.iconColor.withOpacity(0.16);
      iconColor = notif.iconColor;
      icon = notif.iconData;
    }

    if (detectedCurrency != null &&
        (notif.type.contains('reward') ||
            notif.type.contains('coin') ||
            notif.type.contains('bonus') ||
            notif.title.toLowerCase().contains('reward'))) {
      final bool isUc = detectedCurrency == RewardCurrencyType.uc;
      final Color currencyBorder =
          isUc ? const Color(0xFFFFB800) : const Color(0xFF00E5FF);
      return Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: currencyBorder.withOpacity(0.16),
          shape: BoxShape.circle,
          border: Border.all(color: currencyBorder.withOpacity(0.45), width: 1.5),
        ),
        child: Center(
          child: RewardCurrencyIcon(type: detectedCurrency, size: 22),
        ),
      );
    }

    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: bgColor,
        shape: BoxShape.circle,
        border: Border.all(color: iconColor.withOpacity(0.35), width: 1.5),
      ),
      child: Center(
        child: Icon(icon, color: iconColor, size: 21),
      ),
    );
  }

  Widget _buildNotificationCard(InAppNotification notif) {
    final bool isRead = notif.isRead || _locallyReadIds.contains(notif.id);
    final bool isDark = ThemeService.isDarkMode;
    final bool isRewardDelivered = _isRewardSentNotification(notif);
    final bool isPayoutOrReward = _isPayoutOrRewardNotification(notif);
    final payoutMeta =
        isPayoutOrReward ? _resolvePayoutHighlightMeta(notif) : null;
    final senderName = notif.senderName ?? 'system_notification_label'.tr();
    final senderPhoto = notif.senderAvatar ?? '';
    final senderId = notif.senderId ?? '';
    final detectedCurrency = RewardCurrencyIcon.detectType(
      '${notif.title} ${notif.body}',
    );
    final String rewardSummary =
        isRewardDelivered ? _extractRewardHighlightSummary(notif) : '';
    final String claimCode =
        isRewardDelivered ? _extractRewardClaimCode(notif) : '';

    final BoxDecoration cardDecoration = isRewardDelivered
        ? BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: isDark
                  ? (isRead
                      ? const [
                          Color(0xFF211A0E),
                          Color(0xFF181920),
                        ]
                      : const [
                          Color(0xFF2E220C),
                          Color(0xFF221B0E),
                          Color(0xFF151E26),
                        ])
                  : (isRead
                      ? const [
                          Color(0xFFFFFBEB),
                          Color(0xFFFFF7D6),
                        ]
                      : const [
                          Color(0xFFFFF6D1),
                          Color(0xFFFFFBEB),
                          Color(0xFFECFDF5),
                        ]),
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isDark
                  ? const Color(0xFFFFC107).withOpacity(isRead ? 0.55 : 0.85)
                  : const Color(0xFFF59E0B).withOpacity(isRead ? 0.65 : 0.95),
              width: 1.5,
            ),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFF59E0B).withOpacity(
                  isRead
                      ? (isDark ? 0.14 : 0.10)
                      : (isDark ? 0.30 : 0.24),
                ),
                blurRadius: isRead ? 8 : 15,
                spreadRadius: isRead ? 0 : 0.5,
                offset: Offset(0, isRead ? 2 : 4),
              ),
            ],
          )
        : (isPayoutOrReward && payoutMeta != null
            ? BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: isDark
                      ? [
                          payoutMeta.color.withOpacity(isRead ? 0.12 : 0.20),
                          const Color(0xFF111827),
                        ]
                      : [
                          payoutMeta.color.withOpacity(isRead ? 0.08 : 0.14),
                          Colors.white,
                        ],
                ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: payoutMeta.color.withOpacity(isRead ? 0.45 : 0.78),
                  width: 1.45,
                ),
                boxShadow: [
                  BoxShadow(
                    color: payoutMeta.color
                        .withOpacity(isRead ? 0.08 : (isDark ? 0.20 : 0.14)),
                    blurRadius: isRead ? 6 : 12,
                    offset: Offset(0, isRead ? 2 : 3),
                  ),
                ],
              )
            : BoxDecoration(
                color: isRead
                    ? (isDark ? const Color(0xFF101726) : ThemeService.card)
                    : (isDark
                        ? const Color(0xFF141F33)
                        : const Color(0xFFE7F3FF)),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: isRead
                      ? ThemeService.border
                      : const Color(0xFF1877F2).withOpacity(0.35),
                  width: isRead ? 1.0 : 1.4,
                ),
              ));

    return Dismissible(
      key: Key(notif.id.isNotEmpty ? notif.id : UniqueKey().toString()),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: AlignmentDirectional.centerEnd,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        decoration: BoxDecoration(
          color: const Color(0xFFFF4655).withOpacity(0.2),
          borderRadius: BorderRadius.circular(14),
        ),
        child: const Icon(Icons.delete_rounded, color: Color(0xFFFF4655), size: 24),
      ),
      onDismissed: (_) {
        setState(() {
          _localNotifications?.removeWhere((item) => item.id == notif.id);
        });
        _notificationService.deleteNotification(notif.id);
      },
      child: Container(
        decoration: cardDecoration,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(13),
          child: Stack(
            children: [
              if (isRewardDelivered)
                PositionedDirectional(
                  start: 0,
                  top: 0,
                  bottom: 0,
                  width: 4.5,
                  child: Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color(0xFFFFD54F),
                          Color(0xFFF59E0B),
                          Color(0xFF10B981),
                        ],
                      ),
                    ),
                  ),
                )
              else if (isPayoutOrReward && payoutMeta != null)
                PositionedDirectional(
                  start: 0,
                  top: 0,
                  bottom: 0,
                  width: 4.0,
                  child: Container(color: payoutMeta.color),
                ),
              Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(14),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => _handleNotificationTap(notif),
                  child: Padding(
                    padding: EdgeInsetsDirectional.fromSTEB(
                      (isRewardDelivered || isPayoutOrReward) ? 15 : 12,
                      12,
                      12,
                      12,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _buildNotificationAvatar(
                              notif,
                              senderPhoto,
                              senderName,
                              senderId,
                              isRewardDelivered: isRewardDelivered,
                            ),
                            const SizedBox(width: 12),

                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      if (detectedCurrency != null) ...[
                                        RewardCurrencyIcon(
                                          type: detectedCurrency,
                                          size: 15,
                                        ),
                                        const SizedBox(width: 6),
                                      ],
                                      Expanded(
                                        child: Text(
                                          _formatNotifText(notif.title),
                                          style: TextStyle(
                                            color: isRewardDelivered
                                                ? (isDark
                                                    ? const Color(0xFFFFE082)
                                                    : const Color(0xFF78350F))
                                                : (isRead
                                                    ? ThemeService.textSecondary
                                                    : ThemeService.textPrimary),
                                            fontSize: isRewardDelivered ? 14 : 13.5,
                                            fontWeight: isRewardDelivered
                                                ? FontWeight.w800
                                                : (isRead ? FontWeight.w600 : FontWeight.bold),
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                        if (isRewardDelivered)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              gradient: const LinearGradient(
                                                colors: [
                                                  Color(0xFFF59E0B),
                                                  Color(0xFF059669),
                                                ],
                                              ),
                                              borderRadius: BorderRadius.circular(20),
                                              boxShadow: [
                                                BoxShadow(
                                                  color: const Color(0xFFF59E0B).withOpacity(0.28),
                                                  blurRadius: 4,
                                                  offset: const Offset(0, 1),
                                                ),
                                              ],
                                            ),
                                            child: const Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.verified_rounded,
                                                  color: Colors.white,
                                                  size: 10.5,
                                                ),
                                                SizedBox(width: 3),
                                                Text(
                                                  'PAID',
                                                  style: TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 9.5,
                                                    fontWeight: FontWeight.w900,
                                                    letterSpacing: 0.3,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          )
                                        else if (isPayoutOrReward && payoutMeta != null)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 7.5,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: payoutMeta.color.withOpacity(0.18),
                                              borderRadius: BorderRadius.circular(20),
                                              border: Border.all(
                                                color: payoutMeta.color.withOpacity(0.6),
                                              ),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  payoutMeta.icon,
                                                  color: payoutMeta.color,
                                                  size: 10.5,
                                                ),
                                                const SizedBox(width: 3),
                                                Text(
                                                  payoutMeta.label,
                                                  style: TextStyle(
                                                    color: payoutMeta.color,
                                                    fontSize: 9,
                                                    fontWeight: FontWeight.w900,
                                                    letterSpacing: 0.3,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          )
                                        else
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: notif.iconColor.withOpacity(0.12),
                                              borderRadius: BorderRadius.circular(4),
                                            ),
                                            child: Text(
                                              notif.categoryTag,
                                              style: TextStyle(
                                              color: notif.iconColor,
                                              fontSize: 9.5,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                  if (isRewardDelivered && rewardSummary.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 9,
                                        vertical: 5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isDark
                                            ? const Color(0xFFFFC107).withOpacity(0.14)
                                            : const Color(0xFFFFF3C4),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: isDark
                                              ? const Color(0xFFFFC107).withOpacity(0.45)
                                              : const Color(0xFFF59E0B).withOpacity(0.55),
                                          width: 1,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (detectedCurrency != null)
                                            RewardCurrencyIcon(
                                              type: detectedCurrency,
                                              size: 14,
                                            )
                                          else
                                            Icon(
                                              Icons.card_giftcard_rounded,
                                              size: 14,
                                              color: isDark
                                                  ? const Color(0xFFFFD54F)
                                                  : const Color(0xFFB45309),
                                            ),
                                          const SizedBox(width: 6),
                                          Flexible(
                                            child: Text(
                                              claimCode.isNotEmpty &&
                                                      !rewardSummary.contains(claimCode)
                                                  ? '$rewardSummary • $claimCode'
                                                  : rewardSummary,
                                              style: TextStyle(
                                                color: isDark
                                                    ? const Color(0xFFFFE082)
                                                    : const Color(0xFF92400E),
                                                fontSize: 12,
                                                fontWeight: FontWeight.w800,
                                                height: 1.2,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 5),
                                  Text(
                                    _formatNotifText(notif.body),
                                    style: TextStyle(
                                      color: isRewardDelivered
                                          ? (isDark
                                              ? const Color(0xFFE5E7EB)
                                              : const Color(0xFF374151))
                                          : (isRead
                                              ? ThemeService.textSecondary
                                              : ThemeService.textPrimary),
                                      fontSize: 12.5,
                                      fontWeight: isRewardDelivered
                                          ? FontWeight.w500
                                          : FontWeight.normal,
                                      height: 1.32,
                                    ),
                                  ),
                                  const SizedBox(height: 7),
                                  Row(
                                    children: [
                                      Text(
                                        notif.timeAgo,
                                        style: TextStyle(
                                          color: isRewardDelivered
                                              ? (isDark
                                                  ? const Color(0xFFD6B97A)
                                                  : const Color(0xFF92400E).withOpacity(0.75))
                                              : ThemeService.textSecondary,
                                          fontSize: 10.5,
                                          fontWeight: isRewardDelivered
                                              ? FontWeight.w600
                                              : FontWeight.normal,
                                        ),
                                      ),
                                      if (isRewardDelivered) ...[
                                        const SizedBox(width: 8),
                                        Flexible(
                                          child: Align(
                                            alignment: AlignmentDirectional.centerEnd,
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 7,
                                                vertical: 2.5,
                                              ),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF10B981).withOpacity(
                                                  isDark ? 0.18 : 0.12,
                                                ),
                                                borderRadius: BorderRadius.circular(6),
                                                border: Border.all(
                                                  color: const Color(0xFF10B981).withOpacity(0.4),
                                                  width: 0.8,
                                                ),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(
                                                    Icons.star_rounded,
                                                    size: 11,
                                                    color: isDark
                                                        ? const Color(0xFF34D399)
                                                        : const Color(0xFF047857),
                                                  ),
                                                  const SizedBox(width: 3),
                                                  Flexible(
                                                    child: Text(
                                                      'Important • Tap for details',
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        color: isDark
                                                            ? const Color(0xFF34D399)
                                                            : const Color(0xFF047857),
                                                        fontSize: 9.5,
                                                        fontWeight: FontWeight.w700,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ],
                              ),
                            ),

                            if (!isRead)
                              Padding(
                                padding: const EdgeInsetsDirectional.only(start: 6, top: 4),
                                child: Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: isRewardDelivered
                                        ? const Color(0xFFF59E0B)
                                        : const Color(0xFF1877F2),
                                    shape: BoxShape.circle,
                                    boxShadow: isRewardDelivered
                                        ? [
                                            BoxShadow(
                                              color: const Color(0xFFF59E0B).withOpacity(0.6),
                                              blurRadius: 5,
                                            ),
                                          ]
                                        : null,
                                  ),
                                ),
                              ),
                          ],
                        ),

                        _buildInteractiveActions(notif),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openPayoutFormFromNotification(InAppNotification notif) async {
    final data = notif.data ?? {};
    final String tId =
        (data['tournament_id'] ?? data['tournamentId'] ?? '').toString().trim();
    if (tId.isEmpty) {
      if (mounted) {
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => const CoinWalletScreen(initialPage: 1),
          ),
        );
      }
      return;
    }

    TournamentPayoutRequest? req =
        await TournamentPayoutService.fetchMyPayoutForTournament(
      tournamentId: tId,
      fallbackTitle:
          (data['tournament_title'] ?? data['tournamentTitle'] ?? 'Tournament Victory')
              .toString(),
      fallbackGameName:
          (data['game_name'] ?? data['gameName'] ?? 'Free Fire').toString(),
      fallbackTeamId: (data['team_id'] ?? data['teamId'] ?? '').toString(),
      fallbackTeamName:
          (data['team_name'] ?? data['teamName'] ?? 'Winning Team').toString(),
      fallbackPrizePoolPkr:
          (data['total_prize_pool_pkr'] as num?)?.toInt() ?? 0,
      fallbackMemberCount:
          (data['team_member_count'] as num?)?.toInt() ?? 1,
      allowProvisionFallback: true,
    );
    if (!mounted) return;
    if (req != null) {
      final String? notifReceiptUrl = _resolvePayoutReceiptUrl(notif);
      final String notifRefNote =
          (data['reference_note'] ?? '').toString().trim();
      if ((!req.hasProofImage && notifReceiptUrl != null) ||
          ((req.referenceNote ?? '').trim().isEmpty && notifRefNote.isNotEmpty)) {
        req = req.copyWith(
          proofImageUrl: req.hasProofImage ? req.proofImageUrl : notifReceiptUrl,
          referenceNote: (req.referenceNote ?? '').trim().isNotEmpty
              ? req.referenceNote
              : (notifRefNote.isNotEmpty ? notifRefNote : null),
        );
      }
      await TournamentPayoutFormSheet.show(context, request: req);
      await _syncUserPayoutRequests(forceRefresh: true);
    }
  }

  Future<void> _openReceiptFromNotification(
    InAppNotification notif, {
    TournamentPayoutRequest? synced,
  }) async {
    final data = notif.data ?? const <String, dynamic>{};
    TournamentPayoutRequest? resolved = synced;
    String? receiptUrl = _resolvePayoutReceiptUrl(notif, synced: resolved);

    if (receiptUrl == null) {
      final tId =
          (data['tournament_id'] ?? data['tournamentId'] ?? '').toString().trim();
      if (tId.isNotEmpty) {
        resolved = await TournamentPayoutService.fetchMyPayoutForTournament(
          tournamentId: tId,
          allowProvisionFallback: false,
        );
        receiptUrl = _resolvePayoutReceiptUrl(notif, synced: resolved);
      }
    }

    if (!mounted) return;
    if (receiptUrl == null) {
      await _openPayoutFormFromNotification(notif);
      return;
    }

    final String subtitle = [
      (resolved?.tournamentTitle ??
              data['tournament_title'] ??
              data['tournamentTitle'] ??
              '')
          .toString()
          .trim(),
      (resolved?.teamName ?? data['team_name'] ?? data['teamName'] ?? '')
          .toString()
          .trim(),
    ].where((s) => s.isNotEmpty).join(' • ');

    final String? refNote = (resolved?.referenceNote ?? '').trim().isNotEmpty
        ? resolved!.referenceNote
        : ((data['reference_note'] ?? '').toString().trim().isNotEmpty
            ? data['reference_note'].toString().trim()
            : null);

    await PayoutReceiptPreviewDialog.show(
      context,
      imageUrl: receiptUrl,
      title: 'Payment Receipt',
      subtitle: subtitle.isNotEmpty ? subtitle : null,
      referenceNote: refNote,
      paidAt: resolved?.paidAt,
      methodLabel: resolved?.displayMethodLabel,
    );
    await _syncUserPayoutRequests(forceRefresh: true);
  }

  Widget _buildInteractiveActions(InAppNotification notif) {
    final data = notif.data ?? {};
    final challengeId = data['challenge_id'] ?? data['challengeId'];
    final matchId = data['match_id'] ?? data['matchId'];
    final tournamentId = data['tournament_id'] ?? data['tournamentId'];
    final lowerType = notif.type.trim().toLowerCase();

    if (lowerType.startsWith('tournament_payout')) {
      final synced = _findSyncedPayoutForNotif(notif);
      final receiptUrl = _resolvePayoutReceiptUrl(notif, synced: synced);
      final bool isPaid =
          (synced?.isPaid ?? false) || lowerType == 'tournament_payout_paid';
      final bool isRejected =
          (synced?.isRejected ?? false) || lowerType == 'tournament_payout_rejected';
      final bool isSubmitted =
          (synced?.isSubmitted ?? false) || lowerType == 'tournament_payout_submitted';

      final String syncedMethod =
          (synced != null && synced.hasSubmittedDetails)
              ? synced.displayMethodLabel
              : '';
      final String syncedRef =
          ((synced?.referenceNote ?? data['reference_note']) ?? '')
              .toString()
              .trim();

      final Color btnColor = isPaid
          ? const Color(0xFF10B981)
          : (isRejected
              ? const Color(0xFFFF4655)
              : (isSubmitted
                  ? const Color(0xFF38BDF8)
                  : const Color(0xFFF59E0B)));

      return Padding(
        padding: const EdgeInsetsDirectional.only(top: 10, start: 52),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isPaid && (syncedMethod.isNotEmpty || syncedRef.isNotEmpty)) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                decoration: BoxDecoration(
                  color: const Color(0xFF10B981).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: const Color(0xFF10B981).withOpacity(0.38),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.verified_rounded,
                      size: 13,
                      color: Color(0xFF10B981),
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        [
                          if (syncedMethod.isNotEmpty) syncedMethod,
                          if (syncedRef.isNotEmpty) 'Ref: $syncedRef',
                        ].join(' • '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF10B981),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: btnColor,
                foregroundColor:
                    (isPaid || isRejected || isSubmitted)
                        ? Colors.white
                        : Colors.black,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                minimumSize: Size.zero,
                elevation: 0,
              ),
              icon: Icon(
                isPaid
                    ? Icons.receipt_long_rounded
                    : (isSubmitted
                        ? Icons.visibility_rounded
                        : Icons.payments_rounded),
                size: 14,
              ),
              label: Text(
                isPaid
                    ? (receiptUrl != null
                        ? 'View Payment Receipt'
                        : 'View Paid Details')
                    : (isRejected
                        ? 'Re-submit Payout Details'
                        : (isSubmitted
                            ? 'View Submitted Details'
                            : 'Submit Payout Details')),
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w900,
                ),
              ),
              onPressed: () async {
                setState(() {
                  _locallyReadIds.add(notif.id);
                });
                await _notificationService.markAsRead(notif.id);
                if (isPaid && receiptUrl != null) {
                  await _openReceiptFromNotification(
                    notif,
                    synced: synced,
                  );
                } else {
                  await _openPayoutFormFromNotification(notif);
                }
              },
            ),
          ],
        ),
      );
    }

    if (notif.type == 'challenge_received' && challengeId != null) {
      return Padding(
        padding: const EdgeInsetsDirectional.only(top: 10, start: 52),
        child: Row(
          children: [
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFFF2D55),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                minimumSize: Size.zero,
              ),
              onPressed: () async {
                setState(() {
                  _locallyReadIds.add(notif.id);
                });
                await ChallengeService().acceptChallenge(
                  challengeId.toString(),
                  challengerUid: notif.senderId ?? '',
                  responderName: GamerAuthService().currentGamer?.displayName ?? 'default_mate_label'.tr(),
                );
                await _notificationService.markAsRead(notif.id);
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('challenge_accepted_msg'.tr()),
                      backgroundColor: const Color(0xFF00FF88),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                }
              },
              child: Text(
                'btn_accept'.tr(),
                style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 11),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: ThemeService.border),
                foregroundColor: ThemeService.textSecondary,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                minimumSize: Size.zero,
              ),
              onPressed: () async {
                setState(() {
                  _locallyReadIds.add(notif.id);
                });
                await ChallengeService().declineChallenge(challengeId.toString());
                await _notificationService.markAsRead(notif.id);
              },
              child: Text(
                'btn_reject'.tr(),
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 11),
              ),
            ),
          ],
        ),
      );
    }

    if (_isRewardSentNotification(notif)) {
      return const SizedBox.shrink();
    }

    if (notif.type.contains('tournament') || tournamentId != null) {
      return _buildTournamentAction(notif);
    }

    final teamId = (data['team_id'] ?? data['teamId'])?.toString().trim();
    if (notif.type.contains('team') || (teamId != null && teamId.isNotEmpty)) {
      return Padding(
        padding: const EdgeInsetsDirectional.only(top: 8, start: 52),
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            side: const BorderSide(color: Color(0xFFFF8A00)),
            foregroundColor: const Color(0xFFFF8A00),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            minimumSize: Size.zero,
          ),
          icon: const Icon(Icons.shield_rounded, size: 12),
          label: const Text(
            'View Team',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
          ),
          onPressed: () {
            setState(() {
              _locallyReadIds.add(notif.id);
            });
            _notificationService.markAsRead(notif.id);
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => TeamsScreen(
                  highlightTeamId:
                      (teamId != null && teamId.isNotEmpty) ? teamId : null,
                ),
              ),
            );
          },
        ),
      );
    }

    if (notif.type.contains('dispute') ||
        notif.type.contains('room') ||
        notif.type.contains('proof')) {
      return Padding(
        padding: const EdgeInsetsDirectional.only(top: 8, start: 52),
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            side: BorderSide(color: notif.iconColor),
            foregroundColor: notif.iconColor,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            minimumSize: Size.zero,
          ),
          icon: const Icon(Icons.meeting_room_rounded, size: 12),
          label: Text('btn_open_rooms'.tr(), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
          onPressed: () {
            setState(() {
              _locallyReadIds.add(notif.id);
            });
            _notificationService.markAsRead(notif.id);
            Navigator.push(context, MaterialPageRoute(builder: (_) => const GamerRoomsScreen()));
          },
        ),
      );
    }

    if (matchId != null && matchId.toString().isNotEmpty) {
      return Padding(
        padding: const EdgeInsetsDirectional.only(top: 8, start: 52),
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            side: BorderSide(color: notif.iconColor),
            foregroundColor: notif.iconColor,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            minimumSize: Size.zero,
          ),
          icon: const Icon(Icons.open_in_new_rounded, size: 12),
          label: Text('btn_open_match_room'.tr(), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
          onPressed: () {
            setState(() {
              _locallyReadIds.add(notif.id);
            });
            _notificationService.markAsRead(notif.id);
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => TeamMatchRoomScreen(matchId: matchId.toString())),
            );
          },
        ),
      );
    }

    if (notif.type.contains('coin') || notif.type.contains('proof_accepted')) {
      return Padding(
        padding: const EdgeInsetsDirectional.only(top: 8, start: 52),
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            side: const BorderSide(color: Color(0xFFFFD700)),
            foregroundColor: const Color(0xFFFFD700),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            minimumSize: Size.zero,
          ),
          icon: const Text('🪙', style: TextStyle(fontSize: 12)),
          label: Text('btn_view_wallet'.tr(), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
          onPressed: () {
            setState(() {
              _locallyReadIds.add(notif.id);
            });
            _notificationService.markAsRead(notif.id);
            Navigator.push(context, MaterialPageRoute(builder: (_) => const CoinWalletScreen()));
          },
        ),
      );
    }

    if (notif.type == 'store_purchase' || notif.type == 'perk_expiry') {
      return Padding(
        padding: const EdgeInsetsDirectional.only(top: 8, start: 52),
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            side: const BorderSide(color: Color(0xFF00E5FF)),
            foregroundColor: const Color(0xFF00E5FF),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            minimumSize: Size.zero,
          ),
          icon: const Icon(Icons.storefront_rounded, size: 12),
          label: Text('btn_open_store'.tr(), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
          onPressed: () {
            setState(() {
              _locallyReadIds.add(notif.id);
            });
            _notificationService.markAsRead(notif.id);
            Navigator.push(context, MaterialPageRoute(builder: (_) => const CoinStoreScreen()));
          },
        ),
      );
    }

    return const SizedBox.shrink();
  }

  DateTime? _parseMatchTimeUtc(dynamic rawMatchTime) {
    final str = rawMatchTime?.toString().trim();
    if (str == null || str.isEmpty) return null;
    return DateTime.tryParse(str)?.toUtc();
  }

  void _showTournamentUnavailableMessage([String? title]) {
    if (!mounted) return;
    final cleanTitle = (title ?? '').trim();
    final hasValidTitle = cleanTitle.isNotEmpty &&
        !cleanTitle.toLowerCase().contains('tournament registered') &&
        !cleanTitle.toLowerCase().contains('tournament champion') &&
        cleanTitle.toLowerCase() != 'tournament';
    final message = hasValidTitle
        ? 'This tournament ("$cleanTitle") has already ended or is no longer available.'
        : 'This tournament has already ended or is no longer available.';

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(
                Icons.event_busy_rounded,
                color: Colors.white,
                size: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  message,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
          backgroundColor: const Color(0xFFFF4655),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          duration: const Duration(seconds: 4),
        ),
      );
  }

  bool _isLeaderboardPointsWinNotification(InAppNotification notif) {
    final lowerType = notif.type.trim().toLowerCase();
    final lowerTitle = notif.title.trim().toLowerCase();
    final lowerBody = notif.body.toLowerCase();
    final data = notif.data ?? {};
    final bool hasPointsAwardData =
        ((data['points_awarded'] as num?)?.toInt() ??
                (data['leaderboard_points'] as num?)?.toInt() ??
                0) >
            0;
    return hasPointsAwardData ||
        lowerTitle.contains('tournament champion') ||
        lowerTitle.contains('leaderboard pts') ||
        lowerTitle.contains('+25') ||
        lowerBody.contains('leaderboard points') ||
        lowerBody.contains('leaderboard pts') ||
        lowerBody.contains('+25 leaderboard') ||
        lowerType.contains('tournament_win') ||
        lowerType.contains('tournament_champion') ||
        lowerType == 'leaderboard_points';
  }

  void _openLeaderboardForWinNotification(
    InAppNotification notif, {
    String? gameName,
  }) {
    if (!mounted) return;
    final data = notif.data ?? {};
    final resolvedGame = (gameName ??
            data['game_name'] ??
            data['game'] ??
            '')
        .toString()
        .trim();
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => LeaderboardScreen(
          initialMode: 1,
          initialGame: resolvedGame.isNotEmpty ? resolvedGame : null,
        ),
      ),
    );
  }

  Future<void> _navigateToTournament(InAppNotification notif) async {
    final data = notif.data ?? {};
    final bool isLeaderboardWinNotif =
        _isLeaderboardPointsWinNotification(notif);
    String? tId = (data['tournament_id'] ?? data['tournamentId'] ?? data['id'])
        ?.toString()
        .trim();
    String? tTitle = (data['tournament_title'] ??
            data['tournamentTitle'] ??
            data['title'])
        ?.toString()
        .trim();

    final winTournMatch = RegExp(
      r'(?:won|tournament|for)\s+["“]([^"”]+)["”]',
      caseSensitive: false,
    ).firstMatch(notif.body);
    final String? parsedBodyTitle =
        (winTournMatch?.group(1))?.toString().trim();

    if (tTitle == null ||
        tTitle.isEmpty ||
        tTitle.toLowerCase().contains('tournament champion') ||
        tTitle.toLowerCase().contains('tournament registered')) {
      if (parsedBodyTitle != null && parsedBodyTitle.isNotEmpty) {
        tTitle = parsedBodyTitle;
      }
    }

    Map<String, dynamic>? tournamentMap;

    // 1. If tournament_id is present, query Supabase by exact ID
    if (tId != null && tId.isNotEmpty) {
      try {
        final row = await SupabaseService.client
            .from('tournaments')
            .select()
            .eq('id', tId)
            .maybeSingle();
        if (row != null) {
          tournamentMap = Map<String, dynamic>.from(row);
          tTitle = tournamentMap['title']?.toString() ?? tTitle;
        }
      } catch (_) {}
    }

    // 2. Only search by title if notification carried no tournament_id at all
    if (tournamentMap == null &&
        (tId == null || tId.isEmpty) &&
        tTitle != null &&
        tTitle.isNotEmpty) {
      try {
        final row = await SupabaseService.client
            .from('tournaments')
            .select()
            .ilike('title', tTitle)
            .order('created_at', ascending: false)
            .limit(1)
            .maybeSingle();
        if (row != null) {
          tournamentMap = Map<String, dynamic>.from(row);
          tId = tournamentMap['id']?.toString() ?? tId;
        }
      } catch (_) {}
    }

    if (!mounted) return;

    // 3. Verify that the tournament record exists in Supabase and has not already ended/expired/been deleted
    if (tournamentMap == null) {
      if (isLeaderboardWinNotif) {
        _openLeaderboardForWinNotification(notif);
        return;
      }
      _showTournamentUnavailableMessage(tTitle);
      return;
    }

    final rawStatus =
        (tournamentMap['status'] ?? '').toString().trim().toLowerCase();
    final rawProofStatus =
        (tournamentMap['proof_status'] ?? '').toString().trim().toLowerCase();
    final matchTimeUtc = _parseMatchTimeUtc(tournamentMap['match_time']);
    final nowUtc = DateTime.now().toUtc();
    final currentTeams = int.tryParse(
          (tournamentMap['current_teams'] ??
                  tournamentMap['joined_teams_count'] ??
                  0)
              .toString(),
        ) ??
        0;

    final roomIdStr = (tournamentMap['room_id'] ?? '').toString().trim();
    final bool hasEntryLockPassed = matchTimeUtc != null &&
        (nowUtc.isAfter(matchTimeUtc.subtract(const Duration(minutes: 3))) ||
            nowUtc.isAtSameMomentAs(
                matchTimeUtc.subtract(const Duration(minutes: 3))));

    final bool isEndedOrExpired = rawStatus == 'completed' ||
        (rawStatus == 'cancelled' && currentTeams < 2 && roomIdStr.isEmpty) ||
        rawStatus == 'ended' ||
        rawStatus == 'expired' ||
        rawProofStatus == 'approved' ||
        rawProofStatus == 'accepted' ||
        (hasEntryLockPassed && currentTeams < 2 && roomIdStr.isEmpty) ||
        (matchTimeUtc != null &&
            nowUtc.isAfter(matchTimeUtc.add(const Duration(hours: 24)))) ||
        (matchTimeUtc == null &&
            nowUtc.difference(notif.createdAt.toUtc()).inDays >= 2);

    if (isEndedOrExpired) {
      if (isLeaderboardWinNotif) {
        _openLeaderboardForWinNotification(
          notif,
          gameName: (tournamentMap['game_name'] ?? tournamentMap['game'])
              ?.toString(),
        );
        return;
      }
      _showTournamentUnavailableMessage(
          tournamentMap['title']?.toString() ?? tTitle);
      return;
    }

    final String notifLowerTitle = notif.title.toLowerCase();
    final String notifLowerBody = notif.body.toLowerCase();
    final Map<String, dynamic> notifMeta = notif.data ?? const {};
    final bool isEntryApprovedNotif = notifMeta['entry_approved'] == true ||
        notifMeta['is_registered'] == true ||
        notifLowerTitle.contains('entry approved') ||
        notifLowerTitle.contains('you are registered') ||
        notifLowerTitle.contains('registration confirmed') ||
        notifLowerBody.contains('entry payment') &&
            notifLowerBody.contains('confirmed') ||
        notifLowerBody.contains('slot is now confirmed');
    final String notifTeamId =
        (notifMeta['team_id'] ?? '').toString().trim();
    final String resolvedFormat =
        TeamService.resolveTournamentFormat(tournamentMap);
    final bool isSinglePlayerSlot =
        TeamService.isSinglePlayerSlotFormat(resolvedFormat);
    final String currentUid =
        SupabaseService.client.auth.currentUser?.id.trim() ?? '';

    final String resolvedTId =
        (tId ?? tournamentMap['id']?.toString() ?? '').trim();

    bool resolvedIsRegistered = isEntryApprovedNotif;
    if (!resolvedIsRegistered && currentUid.isNotEmpty && resolvedTId.isNotEmpty) {
      resolvedIsRegistered = TournamentDetailScreen.hasOptimisticRegistration(
            tournamentId: resolvedTId,
            userId: currentUid,
            teamIds: notifTeamId.isNotEmpty ? [notifTeamId] : const [],
            isSinglePlayerSlot: isSinglePlayerSlot,
          ) ||
          TournamentEntryPaymentService.instance.isEntryApprovedForTournament(
            tournamentId: resolvedTId,
            userId: currentUid,
            teamIds: notifTeamId.isNotEmpty ? [notifTeamId] : const [],
            isSinglePlayerSlot: isSinglePlayerSlot,
          );
      if (!resolvedIsRegistered) {
        resolvedIsRegistered = await TournamentEntryPaymentService.instance
            .checkApprovedEntryOnServer(
          tournamentId: resolvedTId,
          userId: currentUid,
          teamIds: notifTeamId.isNotEmpty ? [notifTeamId] : const [],
          isSinglePlayerSlot: isSinglePlayerSlot,
        );
      }
      if (!resolvedIsRegistered) {
        try {
          final uidUuid = SupabaseService.toUuid(currentUid);
          final regRows = await SupabaseService.client
              .from('tournament_registrations')
              .select('id')
              .eq('tournament_id', resolvedTId)
              .or('leader_id.eq.$currentUid,leader_id.eq.$uidUuid,user_id.eq.$currentUid,user_id.eq.$uidUuid')
              .limit(1);
          if (regRows is List && regRows.isNotEmpty) {
            resolvedIsRegistered = true;
          }
        } catch (_) {}
      }
    }

    if (resolvedIsRegistered && currentUid.isNotEmpty && resolvedTId.isNotEmpty) {
      TournamentDetailScreen.recordOptimisticRegistration(
        tournamentId: resolvedTId,
        userId: currentUid,
        teamId: notifTeamId.isNotEmpty ? notifTeamId : null,
        isSinglePlayerSlot: isSinglePlayerSlot,
      );
      TournamentEntryPaymentService.instance
          .markOptimisticApprovedForTournament(
        tournamentId: resolvedTId,
        userId: currentUid,
        teamIds: notifTeamId.isNotEmpty ? [notifTeamId] : const [],
        isSinglePlayerSlot: isSinglePlayerSlot,
      );
    }

    if (!mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TournamentDetailScreen(
          tournamentId: resolvedTId.isNotEmpty ? resolvedTId : tId,
          tournament: tournamentMap,
          initialData: tournamentMap,
          isRegistered: resolvedIsRegistered,
        ),
      ),
    );
  }

  Widget _buildTournamentAction(InAppNotification notif) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(top: 8, start: 52),
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          side: BorderSide(color: notif.iconColor),
          foregroundColor: notif.iconColor,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          minimumSize: Size.zero,
        ),
        icon: const Icon(Icons.emoji_events_rounded, size: 12),
        label: const Text(
          'View Tournament',
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
        ),
        onPressed: () {
          setState(() {
            _locallyReadIds.add(notif.id);
          });
          _notificationService.markAsRead(notif.id);
          _navigateToTournament(notif);
        },
      ),
    );
  }

  Widget _buildEmptyState() {
    final bool isPayoutsTab = _selectedFilterIndex == 1;
    final bool isUnreadTab = _selectedFilterIndex == 2;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: isPayoutsTab
                    ? const Color(0xFF10B981).withOpacity(0.12)
                    : ThemeService.cardSecondary,
                shape: BoxShape.circle,
                border: Border.all(
                  color: isPayoutsTab
                      ? const Color(0xFF10B981).withOpacity(0.45)
                      : ThemeService.border,
                ),
              ),
              child: Icon(
                isPayoutsTab
                    ? Icons.payments_outlined
                    : Icons.notifications_none_rounded,
                color: isPayoutsTab
                    ? const Color(0xFF10B981)
                    : ThemeService.textSecondary,
                size: 48,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              isPayoutsTab
                  ? 'No Payout or Reward Updates Yet'
                  : (isUnreadTab
                      ? 'no_unread_notifications'.tr()
                      : 'no_notifications_yet'.tr()),
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              isPayoutsTab
                  ? 'Direct tournament payouts, submitted details, payment receipts, and weekly or milestone rewards will appear here.'
                  : 'notifications_empty_sub'.tr(),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: ThemeService.textSecondary,
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
