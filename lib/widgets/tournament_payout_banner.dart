// ===============================================================================
// PROMINENT TOURNAMENT PAYOUT BANNER
// File: lib/widgets/tournament_payout_banner.dart
//
// Reusable prominent banner shown to winning team members after win-proof
// approval across:
// 1. Notifications screen
// 2. Tournament Details screen
// 3. G-Coins Wallet & Rewards screen
// Clicking opens TournamentPayoutFormSheet.
// ===============================================================================

import 'package:flutter/material.dart';
import '../services/gamer_auth_service.dart';
import '../services/supabase_service.dart';
import '../services/theme_service.dart';
import '../services/tournament_payout_service.dart';
import 'payout_receipt_preview_dialog.dart';
import 'tournament_payout_form_sheet.dart';

class TournamentPayoutBanner extends StatefulWidget {
  /// Optional tournament ID to scope the banner to a single tournament (used in Tournament Details).
  final String? tournamentId;

  /// Optional fallback details when rendered inside an already-approved Tournament Details screen
  /// for a winning team member whose payout row hasn't been synced yet.
  final bool showFallbackIfApprovedWinner;
  final String? fallbackTournamentTitle;
  final String? fallbackGameName;
  final String? fallbackTeamId;
  final String? fallbackTeamName;
  final int? fallbackPrizePoolPkr;
  final int? fallbackMemberCount;

  /// Optional padding around the banner container.
  final EdgeInsetsGeometry margin;

  /// Maximum cards to display when showing all user payouts (Notifications / Wallet).
  final int maxItems;

  const TournamentPayoutBanner({
    super.key,
    this.tournamentId,
    this.showFallbackIfApprovedWinner = false,
    this.fallbackTournamentTitle,
    this.fallbackGameName,
    this.fallbackTeamId,
    this.fallbackTeamName,
    this.fallbackPrizePoolPkr,
    this.fallbackMemberCount,
    this.margin = EdgeInsets.zero,
    this.maxItems = 3,
  });

  @override
  State<TournamentPayoutBanner> createState() => _TournamentPayoutBannerState();
}

class _TournamentPayoutBannerState extends State<TournamentPayoutBanner> {
  List<TournamentPayoutRequest> _requests = const [];
  bool _loadedOnce = false;

  String get _currentUid =>
      SupabaseService.client.auth.currentUser?.id.trim() ??
      GamerAuthService().currentUid?.trim() ??
      '';

  @override
  void initState() {
    super.initState();
    TournamentPayoutService.revisionNotifier.addListener(_onRevisionChanged);
    _loadRequests(forceRefresh: false);
  }

  @override
  void didUpdateWidget(covariant TournamentPayoutBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tournamentId != widget.tournamentId ||
        oldWidget.showFallbackIfApprovedWinner !=
            widget.showFallbackIfApprovedWinner) {
      _loadRequests(forceRefresh: false);
    }
  }

  @override
  void dispose() {
    TournamentPayoutService.revisionNotifier.removeListener(_onRevisionChanged);
    super.dispose();
  }

  void _onRevisionChanged() {
    if (!mounted) return;
    _loadRequests(forceRefresh: true);
  }

  Future<void> _loadRequests({bool forceRefresh = false}) async {
    final uid = _currentUid;
    if (uid.isEmpty) {
      if (mounted) {
        setState(() {
          _requests = const [];
          _loadedOnce = true;
        });
      }
      return;
    }

    // Immediate cached display to avoid flicker
    final cached = TournamentPayoutService.getCachedRequestsForUser(uid);
    if (cached.isNotEmpty && !_loadedOnce && mounted) {
      setState(() {
        _requests = _filterRequests(cached);
      });
    }

    try {
      final fetched = await TournamentPayoutService.fetchMyPayoutRequests(
        userId: uid,
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() {
        _requests = _filterRequests(fetched);
        _loadedOnce = true;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _loadedOnce = true);
      }
    }
  }

  List<TournamentPayoutRequest> _filterRequests(
    List<TournamentPayoutRequest> source,
  ) {
    final targetTourn = (widget.tournamentId ?? '').trim();
    if (targetTourn.isNotEmpty) {
      final cleanTarget =
          SupabaseService.extractTournamentIdFromKey(targetTourn)
              .trim()
              .toLowerCase();
      final matched = source
          .where((r) => r.tournamentId.trim().toLowerCase() == cleanTarget)
          .toList();
      if (matched.isNotEmpty) return matched;

      if (widget.showFallbackIfApprovedWinner) {
        final int pool = widget.fallbackPrizePoolPkr ?? 0;
        final int count = (widget.fallbackMemberCount ?? 1).clamp(1, 20);
        final int share = pool > 0 ? (pool / count).floor() : 0;
        return [
          TournamentPayoutRequest(
            id: '',
            tournamentId: cleanTarget,
            tournamentTitle:
                (widget.fallbackTournamentTitle ?? 'Tournament Victory').trim(),
            gameName: (widget.fallbackGameName ?? 'Free Fire').trim(),
            teamId: (widget.fallbackTeamId ?? '').trim(),
            teamName: (widget.fallbackTeamName ?? 'Winning Team').trim(),
            userId: _currentUid,
            memberName: '',
            totalPrizePoolPkr: pool,
            teamMemberCount: count,
            calculatedSharePkr: share,
            status: 'pending_details',
          ),
        ];
      }
      return const [];
    }

    // Global banner (Notifications / Wallet): show pending_details, rejected, submitted, and recently paid
    final now = DateTime.now().toUtc();
    final visible = source.where((r) {
      if (r.isPendingDetails || r.isRejected || r.isSubmitted) return true;
      if (r.isPaid) {
        final refDate = r.paidAt ?? r.updatedAt ?? r.createdAt;
        if (refDate == null) return true;
        return now.difference(refDate.toUtc()).inDays <= 14;
      }
      return false;
    }).toList();

    return visible.take(widget.maxItems).toList();
  }

  Future<void> _openForm(TournamentPayoutRequest req) async {
    final updated = await TournamentPayoutFormSheet.show(
      context,
      request: req,
    );
    if (updated != null && mounted) {
      _loadRequests(forceRefresh: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_requests.isEmpty) return const SizedBox.shrink();

    final bool isDark = ThemeService.isDarkMode;
    return Padding(
      padding: widget.margin,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: _requests.map((req) {
          final bool needsAction = req.canSubmitDetails;
          final Color accent = req.isPaid
              ? const Color(0xFF10B981)
              : (req.isSubmitted
                  ? const Color(0xFF38BDF8)
                  : (req.isRejected
                      ? const Color(0xFFFF4655)
                      : const Color(0xFFF59E0B)));

          final String ctaLabel = req.isPendingDetails
              ? 'Submit Payout Details'
              : (req.isRejected
                  ? 'Re-submit Details'
                  : (req.isSubmitted
                      ? 'View Submitted'
                      : (req.hasProofImage
                          ? 'View Payment Receipt'
                          : 'View Paid Info')));

          final String headline = req.isPendingDetails
              ? 'Win Approved! Claim Your Direct Payout'
              : (req.isRejected
                  ? 'Payout Details Rejected — Re-submit Needed'
                  : (req.isSubmitted
                      ? 'Direct Payout Submitted — In Admin Queue'
                      : 'Direct Payout Paid ✓'));

          final String shareSummary =
              'Approved Winning Team Payout • ${req.gameName}';

          return Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: isDark
                    ? [
                        accent.withOpacity(0.22),
                        const Color(0xFF141B29),
                      ]
                    : [
                        accent.withOpacity(0.14),
                        Colors.white,
                      ],
              ),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: accent.withOpacity(needsAction ? 0.75 : 0.45),
                width: needsAction ? 1.5 : 1.1,
              ),
              boxShadow: [
                BoxShadow(
                  color: accent.withOpacity(isDark ? 0.16 : 0.10),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => _openForm(req),
                borderRadius: BorderRadius.circular(16),
                child: Padding(
                  padding: const EdgeInsets.all(13),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(9),
                            decoration: BoxDecoration(
                              color: accent.withOpacity(0.18),
                              borderRadius: BorderRadius.circular(11),
                              border: Border.all(color: accent.withOpacity(0.45)),
                            ),
                            child: Icon(
                              req.isPaid
                                  ? Icons.verified_rounded
                                  : (req.isRejected
                                      ? Icons.error_outline_rounded
                                      : Icons.payments_rounded),
                              color: accent,
                              size: 20,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  headline,
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '${req.tournamentTitle} • ${req.teamName}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: ThemeService.textSecondary,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3.5,
                            ),
                            decoration: BoxDecoration(
                              color: accent.withOpacity(0.18),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: accent.withOpacity(0.5)),
                            ),
                            child: Text(
                              req.displayStatusLabel,
                              style: TextStyle(
                                color: accent,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  shareSummary,
                                  style: TextStyle(
                                    color: isDark
                                        ? const Color(0xFF34D399)
                                        : const Color(0xFF047857),
                                    fontSize: 13,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                  Text(
                                    req.isPendingDetails
                                        ? 'EasyPaisa • JazzCash • Bank / IBAN'
                                        : (req.hasSubmittedDetails
                                            ? '${req.displayMethodLabel} • ${req.accountNumber}'
                                            : 'Tap to review payout status'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: ThemeService.textSecondary,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  if (req.isPaid &&
                                      (req.referenceNote ?? '')
                                          .trim()
                                          .isNotEmpty) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      'Ref: ${req.referenceNote!.trim()}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: isDark
                                            ? const Color(0xFF6EE7B7)
                                            : const Color(0xFF047857),
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (req.isPaid && req.hasProofImage) ...[
                              IconButton(
                                tooltip: 'Open Receipt in Chrome',
                                onPressed: () async {
                                  final launched = await TournamentPayoutService
                                      .openReceiptUrlInChrome(
                                    req.proofImageUrl,
                                  );
                                  if (!launched && context.mounted) {
                                    await PayoutReceiptPreviewDialog.show(
                                      context,
                                      imageUrl: req.proofImageUrl,
                                      title: 'Payment Receipt',
                                      subtitle:
                                          '${req.tournamentTitle} • ${req.teamName}',
                                      referenceNote: req.referenceNote,
                                      paidAt: req.paidAt,
                                      methodLabel: req.displayMethodLabel,
                                    );
                                  }
                                },
                                icon: const Icon(
                                  Icons.open_in_browser_rounded,
                                  color: Color(0xFF38BDF8),
                                  size: 20,
                                ),
                              ),
                            ],
                            ElevatedButton.icon(
                              onPressed: () {
                                if (req.isPaid && req.hasProofImage) {
                                  PayoutReceiptPreviewDialog.show(
                                    context,
                                    imageUrl: req.proofImageUrl,
                                    title: 'Payment Receipt',
                                    subtitle:
                                        '${req.tournamentTitle} • ${req.teamName}',
                                    referenceNote: req.referenceNote,
                                    paidAt: req.paidAt,
                                    methodLabel: req.displayMethodLabel,
                                  );
                                } else {
                                  _openForm(req);
                                }
                              },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: accent,
                                foregroundColor: req.isPendingDetails
                                    ? Colors.black
                                    : Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 9,
                                ),
                                minimumSize: const Size(0, 38),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                elevation: 0,
                              ),
                              icon: Icon(
                                needsAction
                                    ? Icons.arrow_forward_rounded
                                    : (req.isPaid && req.hasProofImage
                                        ? Icons.receipt_long_rounded
                                        : Icons.visibility_rounded),
                                size: 15,
                              ),
                              label: Text(
                                ctaLabel,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}
