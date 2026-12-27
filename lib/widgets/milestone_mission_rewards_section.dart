// ===============================================================================
// MILESTONE & MISSION REWARDS SECTION
// File: lib/widgets/milestone_mission_rewards_section.dart
//
// Requirement-based UC / Diamonds reward milestones independent of direct
// tournament entry-fee payouts and clearly separated from Weekly #1 Team Rewards.
// ===============================================================================

import 'dart:async';
import 'package:flutter/material.dart';
import '../constants/gamer_theme.dart';
import '../models/team_model.dart';
import '../services/coin_earning_schedule_service.dart';
import '../services/milestone_rewards_service.dart';
import '../services/supabase_service.dart';
import '../services/theme_service.dart';
import 'reward_currency_icon.dart';

class MilestoneMissionRewardsSection extends StatefulWidget {
  final String userId;
  final List<TeamModel> activeTeams;
  final DailyCheckInStreakState dailyCheckInState;
  final RewardedAdScheduleState adScheduleState;
  final Stream<List<Map<String, dynamic>>>? allRewardClaimsStream;
  final String initialGame;
  final VoidCallback? onClaimSubmitted;

  const MilestoneMissionRewardsSection({
    super.key,
    required this.userId,
    required this.activeTeams,
    required this.dailyCheckInState,
    required this.adScheduleState,
    this.allRewardClaimsStream,
    this.initialGame = 'Free Fire',
    this.onClaimSubmitted,
  });

  @override
  State<MilestoneMissionRewardsSection> createState() =>
      _MilestoneMissionRewardsSectionState();
}

class _MilestoneMissionRewardsSectionState
    extends State<MilestoneMissionRewardsSection> {
  static const List<String> _games = ['Free Fire', 'PUBG Mobile'];

  late String _selectedGame;
  MilestoneUserProgress _progress = MilestoneUserProgress.empty;
  bool _isLoadingProgress = true;
  bool _isRefreshing = false;

  @override
  void initState() {
    super.initState();
    _selectedGame = widget.initialGame.toLowerCase().contains('pubg')
        ? 'PUBG Mobile'
        : 'Free Fire';
    final cached = MilestoneRewardsService.getCachedProgress(widget.userId);
    if (cached != null) {
      _progress = cached;
      _isLoadingProgress = false;
    }
    MilestoneRewardsService.revisionNotifier.addListener(_onRevisionChanged);
    unawaited(_loadProgress(forceRefresh: cached == null));
  }

  @override
  void didUpdateWidget(covariant MilestoneMissionRewardsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userId != widget.userId ||
        oldWidget.activeTeams.length != widget.activeTeams.length ||
        oldWidget.dailyCheckInState.completedDaysInCycle !=
            widget.dailyCheckInState.completedDaysInCycle ||
        oldWidget.adScheduleState.adsWatchedToday !=
            widget.adScheduleState.adsWatchedToday) {
      unawaited(_loadProgress(forceRefresh: false));
    }
  }

  @override
  void dispose() {
    MilestoneRewardsService.revisionNotifier.removeListener(_onRevisionChanged);
    super.dispose();
  }

  void _onRevisionChanged() {
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _loadProgress({required bool forceRefresh}) async {
    if (widget.userId.trim().isEmpty) {
      if (mounted) {
        setState(() => _isLoadingProgress = false);
      }
      return;
    }
    if (forceRefresh && mounted) {
      setState(() => _isRefreshing = true);
    }
    try {
      final fetched = await MilestoneRewardsService.fetchUserProgress(
        widget.userId,
        activeTeams: widget.activeTeams,
        localCheckInState: widget.dailyCheckInState,
        localAdState: widget.adScheduleState,
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() {
        _progress = fetched;
        _isLoadingProgress = false;
        _isRefreshing = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoadingProgress = false;
        _isRefreshing = false;
      });
    }
  }

  Future<void> _openClaimDialog(MilestoneRewardTier tier) async {
    if (!tier.isFullyUnlocked(_progress)) return;

    final uidCtrl = TextEditingController();
    final ignCtrl = TextEditingController();
    final String rewardText = tier.rewardLabelForGame(_selectedGame);
    final bool isPubg = _selectedGame == 'PUBG Mobile';
    bool isSubmitting = false;
    String? inlineError;

    // Pre-fill Game ID / IGN from cached user row if available
    try {
      final cleanUid = widget.userId.trim();
      for (final u in SupabaseService.cachedUsers) {
        final rId = (u['id'] ?? '').toString().trim();
        final rUid = (u['uid'] ?? '').toString().trim();
        if (rId == cleanUid || rUid == cleanUid) {
          final existingGameId =
              (u['game_id'] ?? u['game_uid'] ?? '').toString().trim();
          final existingIgn =
              (u['display_name'] ?? u['username'] ?? '').toString().trim();
          if (existingGameId.isNotEmpty) uidCtrl.text = existingGameId;
          if (existingIgn.isNotEmpty) ignCtrl.text = existingIgn;
          break;
        }
      }
    } catch (_) {}

    await showDialog<void>(
      context: context,
      barrierDismissible: !isSubmitting,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              backgroundColor: ThemeService.card,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide(
                  color: tier.accentColor.withOpacity(0.55),
                  width: 1.3,
                ),
              ),
              title: Row(
                children: [
                  RewardCurrencyIcon.fromGameOrText(_selectedGame, size: 22),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Claim $rewardText',
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontWeight: FontWeight.w900,
                            fontSize: 15.5,
                          ),
                        ),
                        Text(
                          '${tier.title} • $_selectedGame',
                          style: TextStyle(
                            color: ThemeService.textSecondary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF10B981).withOpacity(0.10),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: const Color(0xFF10B981).withOpacity(0.4),
                        ),
                      ),
                      child: Text(
                        'All 5 milestone conditions are met. Your claim will be queued for admin verification (Pending → Approved → Sent).',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          height: 1.35,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      isPubg ? 'PUBG Mobile Player UID' : 'Free Fire Player UID',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 5),
                    TextField(
                      controller: uidCtrl,
                      enabled: !isSubmitting,
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                      decoration: InputDecoration(
                        hintText: isPubg ? 'e.g. 5123456789' : 'e.g. 2468101214',
                        hintStyle: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 12.5,
                        ),
                        filled: true,
                        fillColor: ThemeService.cardSecondary,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: ThemeService.border),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'In-Game Name (IGN)',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 5),
                    TextField(
                      controller: ignCtrl,
                      enabled: !isSubmitting,
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                      decoration: InputDecoration(
                        hintText: 'Your exact in-game name',
                        hintStyle: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 12.5,
                        ),
                        filled: true,
                        fillColor: ThemeService.cardSecondary,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide(color: ThemeService.border),
                        ),
                      ),
                    ),
                    if (inlineError != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        inlineError!,
                        style: const TextStyle(
                          color: Color(0xFFFF4655),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: isSubmitting ? null : () => Navigator.pop(dialogCtx),
                  child: Text(
                    'Cancel',
                    style: TextStyle(color: ThemeService.textSecondary),
                  ),
                ),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF10B981),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: isSubmitting
                      ? null
                      : () async {
                          setDialogState(() {
                            isSubmitting = true;
                            inlineError = null;
                          });
                          final res =
                              await MilestoneRewardsService.submitMilestoneClaim(
                            tier: tier,
                            gameName: _selectedGame,
                            playerGameUid: uidCtrl.text,
                            playerGameIgn: ignCtrl.text,
                            activeTeams: widget.activeTeams,
                            localCheckInState: widget.dailyCheckInState,
                            localAdState: widget.adScheduleState,
                          );
                          if (!ctx.mounted) return;
                          if (res.success) {
                            Navigator.pop(dialogCtx);
                            widget.onClaimSubmitted?.call();
                            if (mounted) {
                              setState(() {});
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'Milestone claim ${res.claimCode ?? ''} submitted for admin verification!',
                                  ),
                                  backgroundColor: const Color(0xFF10B981),
                                  behavior: SnackBarBehavior.floating,
                                ),
                              );
                            }
                          } else {
                            setDialogState(() {
                              isSubmitting = false;
                              inlineError = res.errorMessage ??
                                  'Unable to submit claim right now.';
                            });
                          }
                        },
                  icon: isSubmitting
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.send_rounded, size: 15),
                  label: Text(
                    isSubmitting ? 'Verifying...' : 'Submit Claim',
                    style: const TextStyle(fontWeight: FontWeight.w900),
                  ),
                ),
              ],
            );
          },
        );
      },
    );

    uidCtrl.dispose();
    ignCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = ThemeService.isDarkMode;
    final Color primaryAccent =
        _selectedGame == 'PUBG Mobile'
            ? const Color(0xFFFFB800)
            : const Color(0xFF0EA5E9);

    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: widget.allRewardClaimsStream ??
          SupabaseService.getRealtimeRewardClaims(),
      builder: (context, claimsSnap) {
        final List<Map<String, dynamic>> allClaims = [
          ...SupabaseService.cachedRewardClaims,
          ...(claimsSnap.data ?? const <Map<String, dynamic>>[]),
        ];

        int unlockedOrClaimedCount = 0;
        for (final tier in MilestoneRewardsService.tiers) {
          final existing = MilestoneRewardsService.findUserClaimForTier(
            userId: widget.userId,
            tier: tier,
            gameName: _selectedGame,
            allClaims: allClaims,
          );
          final st = MilestoneRewardsService.resolveTierStatus(
            tier: tier,
            progress: _progress,
            existingClaim: existing,
          );
          if (st != MilestoneClaimStatus.locked &&
              st != MilestoneClaimStatus.rejected) {
            unlockedOrClaimedCount++;
          }
        }

        final String cycleLabel = MilestoneRewardsService.currentCycleKey();

        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: ThemeService.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: ThemeService.border,
              width: 1.2,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Section Header
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: primaryAccent.withOpacity(0.14),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: primaryAccent.withOpacity(0.45),
                      ),
                    ),
                    child: Icon(
                      Icons.military_tech_rounded,
                      color: primaryAccent,
                      size: 19,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Milestone & Mission Rewards',
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontWeight: FontWeight.w900,
                            fontSize: 15.5,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Activity-Based UC & Diamonds • Cycle $cycleLabel',
                          style: TextStyle(
                            color: ThemeService.textSecondary,
                            fontWeight: FontWeight.w700,
                            fontSize: 11.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: _isRefreshing
                        ? null
                        : () => _loadProgress(forceRefresh: true),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: primaryAccent.withOpacity(0.14),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: primaryAccent.withOpacity(0.55),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_isRefreshing)
                            SizedBox(
                              width: 11,
                              height: 11,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: primaryAccent,
                              ),
                            )
                          else
                            Icon(
                              Icons.refresh_rounded,
                              size: 12,
                              color: primaryAccent,
                            ),
                          const SizedBox(width: 4),
                          Text(
                            '$unlockedOrClaimedCount / ${MilestoneRewardsService.tiers.length} READY',
                            style: TextStyle(
                              color: isDark
                                  ? primaryAccent
                                  : const Color(0xFF0369A1),
                              fontWeight: FontWeight.w900,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // Clear Independence Notice
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: ThemeService.border),
                ),
                child: Text(
                  'Complete all activity milestones below (matches, squad attendance, check-in/ad consistency & verified referrals) to unlock UC or Diamonds claims. Submitted claims are reviewed by admins (Pending → Approved → Sent) and are separate from Weekly #1 Team Rewards and tournament matches.',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 11.2,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ),
              const SizedBox(height: 10),

              // Live Progress Summary Pills
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _miniStatChip(
                    icon: Icons.sports_esports_rounded,
                    label: 'Matches: ${_progress.completedMatches}',
                    color: const Color(0xFF38BDF8),
                    isDark: isDark,
                  ),
                  _miniStatChip(
                    icon: Icons.groups_rounded,
                    label: 'Squad: ${_progress.squadAttendance}',
                    color: const Color(0xFF8B5CF6),
                    isDark: isDark,
                  ),
                  _miniStatChip(
                    icon: Icons.local_fire_department_rounded,
                    label: 'Check-ins: ${_progress.checkInDays}',
                    color: const Color(0xFFF59E0B),
                    isDark: isDark,
                  ),
                  _miniStatChip(
                    icon: Icons.play_circle_fill_rounded,
                    label: 'Ads: ${_progress.adsWatched}',
                    color: const Color(0xFFFB923C),
                    isDark: isDark,
                  ),
                  _miniStatChip(
                    icon: Icons.person_add_alt_1_rounded,
                    label: 'Referrals: ${_progress.verifiedReferrals}',
                    color: const Color(0xFF10B981),
                    isDark: isDark,
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Game Selector Tabs (Free Fire Diamonds | PUBG Mobile UC)
              Row(
                children: _games.map((game) {
                  final bool isSelected = game == _selectedGame;
                  final bool isPubgTab = game == 'PUBG Mobile';
                  final Color tabAccent = isPubgTab
                      ? const Color(0xFFFFB800)
                      : const Color(0xFF38BDF8);
                  return Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        right: game == _games.first ? 5 : 0,
                        left: game == _games.last ? 5 : 0,
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(11),
                        onTap: () => setState(() => _selectedGame = game),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? tabAccent.withOpacity(0.16)
                                : ThemeService.cardSecondary,
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(
                              color: isSelected
                                  ? tabAccent.withOpacity(0.75)
                                  : ThemeService.border,
                              width: 1.15,
                            ),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              RewardCurrencyIcon.fromGameOrText(game, size: 15),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  isPubgTab
                                      ? 'PUBG Mobile (UC)'
                                      : 'Free Fire (Diamonds)',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: isSelected
                                        ? (isDark
                                            ? Colors.white
                                            : ThemeService.textPrimary)
                                        : ThemeService.textSecondary,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),

              if (_isLoadingProgress)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(
                    child: CircularProgressIndicator(
                      color: GamerTheme.neonGreen,
                      strokeWidth: 2.5,
                    ),
                  ),
                )
              else
                Column(
                  children: MilestoneRewardsService.tiers.map((tier) {
                    final existingClaim =
                        MilestoneRewardsService.findUserClaimForTier(
                      userId: widget.userId,
                      tier: tier,
                      gameName: _selectedGame,
                      allClaims: allClaims,
                    );
                    final status = MilestoneRewardsService.resolveTierStatus(
                      tier: tier,
                      progress: _progress,
                      existingClaim: existingClaim,
                    );
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _buildTierCard(
                        tier: tier,
                        status: status,
                        existingClaim: existingClaim,
                        isDark: isDark,
                      ),
                    );
                  }).toList(),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _miniStatChip({
    required IconData icon,
    required String label,
    required Color color,
    required bool isDark,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(isDark ? 0.14 : 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              color: isDark ? Colors.white : ThemeService.textPrimary,
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTierCard({
    required MilestoneRewardTier tier,
    required MilestoneClaimStatus status,
    required Map<String, dynamic>? existingClaim,
    required bool isDark,
  }) {
    final reqs = tier.buildRequirements(_progress);
    final int metCount = tier.metCount(_progress);
    final double overallPct = tier.overallProgress(_progress);
    final String rewardTitle = tier.rewardLabelForGame(_selectedGame);
    final String claimCode =
        (existingClaim?['claim_code'] ?? '').toString().trim();

    final bool isUnlocked = status == MilestoneClaimStatus.unlocked ||
        (status == MilestoneClaimStatus.rejected &&
            tier.isFullyUnlocked(_progress));

    Color statusColor;
    String statusBadgeText;
    switch (status) {
      case MilestoneClaimStatus.sent:
        statusColor = const Color(0xFF10B981);
        statusBadgeText = 'SENT ✓';
        break;
      case MilestoneClaimStatus.approved:
        statusColor = const Color(0xFF38BDF8);
        statusBadgeText = 'APPROVED';
        break;
      case MilestoneClaimStatus.pending:
        statusColor = const Color(0xFFF59E0B);
        statusBadgeText = 'PENDING';
        break;
      case MilestoneClaimStatus.rejected:
        statusColor = const Color(0xFFFF4655);
        statusBadgeText = 'REJECTED';
        break;
      case MilestoneClaimStatus.unlocked:
        statusColor = const Color(0xFF10B981);
        statusBadgeText = 'UNLOCKED';
        break;
      case MilestoneClaimStatus.locked:
        statusColor = ThemeService.textSecondary;
        statusBadgeText = '$metCount / ${reqs.length} MET';
        break;
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isDark
            ? ThemeService.cardSecondary
            : tier.accentColor.withOpacity(0.04),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isUnlocked || status == MilestoneClaimStatus.sent
              ? const Color(0xFF10B981).withOpacity(0.65)
              : tier.accentColor.withOpacity(0.35),
          width: isUnlocked ? 1.5 : 1.1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top Row: Reward + Tier Name + Status Pill
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: tier.accentColor.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: RewardCurrencyIcon.fromGameOrText(
                  _selectedGame,
                  size: 18,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      rewardTitle,
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontWeight: FontWeight.w900,
                        fontSize: 14.5,
                      ),
                    ),
                    Text(
                      '${tier.badgeLabel} • ${tier.title}',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontWeight: FontWeight.w700,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: statusColor.withOpacity(0.55)),
                ),
                child: Text(
                  statusBadgeText,
                  style: TextStyle(
                    color: statusColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 9.8,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          // Overall Progress Bar
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: status == MilestoneClaimStatus.sent ||
                      status == MilestoneClaimStatus.approved ||
                      status == MilestoneClaimStatus.pending
                  ? 1.0
                  : overallPct,
              minHeight: 6,
              backgroundColor: ThemeService.border.withOpacity(0.45),
              valueColor: AlwaysStoppedAnimation<Color>(
                isUnlocked || status == MilestoneClaimStatus.sent
                    ? const Color(0xFF10B981)
                    : tier.accentColor,
              ),
            ),
          ),
          const SizedBox(height: 9),

          // Requirement Checklist Rows
          ...reqs.map((req) {
            final Color rowColor =
                req.isMet ? const Color(0xFF10B981) : ThemeService.textSecondary;
            return Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Row(
                children: [
                  Icon(
                    req.isMet
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 14,
                    color: req.isMet
                        ? const Color(0xFF10B981)
                        : ThemeService.textSecondary.withOpacity(0.75),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      req.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: req.isMet
                            ? ThemeService.textPrimary
                            : ThemeService.textSecondary,
                        fontSize: 11.5,
                        fontWeight:
                            req.isMet ? FontWeight.w800 : FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '${req.currentValue} / ${req.targetValue}',
                    style: TextStyle(
                      color: rowColor,
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ],
              ),
            );
          }),
          const SizedBox(height: 8),

          // Claim Action / Queue Status Footer Button
          _buildActionFooter(
            tier: tier,
            status: status,
            rewardTitle: rewardTitle,
            claimCode: claimCode,
            metCount: metCount,
            totalCount: reqs.length,
            isUnlocked: isUnlocked,
          ),
        ],
      ),
    );
  }

  Widget _buildActionFooter({
    required MilestoneRewardTier tier,
    required MilestoneClaimStatus status,
    required String rewardTitle,
    required String claimCode,
    required int metCount,
    required int totalCount,
    required bool isUnlocked,
  }) {
    if (status == MilestoneClaimStatus.pending) {
      return _statusBanner(
        icon: Icons.hourglass_top_rounded,
        text:
            'Submitted to Admin Queue (Pending)${claimCode.isNotEmpty ? ' • $claimCode' : ''}',
        color: const Color(0xFFF59E0B),
      );
    }
    if (status == MilestoneClaimStatus.approved) {
      return _statusBanner(
        icon: Icons.verified_rounded,
        text:
            'Approved by Admin • Preparing Top-Up${claimCode.isNotEmpty ? ' • $claimCode' : ''}',
        color: const Color(0xFF38BDF8),
      );
    }
    if (status == MilestoneClaimStatus.sent) {
      return _statusBanner(
        icon: Icons.check_circle_rounded,
        text:
            'Reward Sent ✓${claimCode.isNotEmpty ? ' • $claimCode' : ''}',
        color: const Color(0xFF10B981),
      );
    }

    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        onPressed: isUnlocked ? () => _openClaimDialog(tier) : null,
        style: ElevatedButton.styleFrom(
          backgroundColor:
              isUnlocked ? const Color(0xFF10B981) : ThemeService.border,
          disabledBackgroundColor: ThemeService.border.withOpacity(0.55),
          foregroundColor: Colors.white,
          disabledForegroundColor: ThemeService.textSecondary,
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          elevation: 0,
        ),
        icon: Icon(
          isUnlocked ? Icons.redeem_rounded : Icons.lock_outline_rounded,
          size: 16,
        ),
        label: Text(
          isUnlocked
              ? (status == MilestoneClaimStatus.rejected
                  ? 'Re-Submit Claim • $rewardTitle'
                  : 'Claim $rewardTitle')
              : 'Locked • Complete All Conditions ($metCount/$totalCount)',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 12,
          ),
        ),
      ),
    );
  }

  Widget _statusBanner({
    required IconData icon,
    required String text,
    required Color color,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: color.withOpacity(0.13),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withOpacity(0.5)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.w900,
                fontSize: 11.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
