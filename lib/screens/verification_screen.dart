// ===============================================================================
// VERIFICATION SCREEN — Official Blue Tick Eligibility & Progress Tracker
// File: lib/screens/verification_screen.dart
//
// Mandatory Eligibility Criteria (All 5 required to qualify & apply):
//   1. At least 50 Squads (followers in the app)
//   2. At least 100 total posts
//   3. At least 2,000 total likes across posts
//   4. At least 500 comments received from other users on the user's posts
//   5. At least 2 successful referrals
// ===============================================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:easy_localization/easy_localization.dart';
import '../models/gamer_user_model.dart';
import '../services/coin_wallet_service.dart';
import '../services/gamer_auth_service.dart';
import '../services/verification_service.dart';
import '../services/theme_service.dart';
import 'create_gamer_id_screen.dart';
import 'create_post_screen.dart';

class VerificationScreen extends StatefulWidget {
  final GamerUser? user;
  const VerificationScreen({super.key, this.user});

  @override
  State<VerificationScreen> createState() => _VerificationScreenState();
}

class _VerificationScreenState extends State<VerificationScreen> {
  final GamerAuthService _authService = GamerAuthService();
  bool _isLoading = true;
  bool _isSubmitting = false;
  VerificationStats? _liveStats;
  GamerUser? _currentUser;

  @override
  void initState() {
    super.initState();
    _currentUser = widget.user ?? _authService.currentGamer;
    _refreshData();
  }

  Future<void> _refreshData() async {
    setState(() => _isLoading = true);
    try {
      final uid = _currentUser?.uid ?? _authService.currentUid ?? '';
      if (uid.isNotEmpty) {
        final stats = await VerificationService.fetchLiveStats(uid);
        final freshestUser = await _authService.fetchUserProfile(uid);

        if (mounted) {
          setState(() {
            _liveStats = stats;
            if (freshestUser != null) _currentUser = freshestUser;
          });
        }
      }
    } catch (e) {
      debugPrint('Error refreshing verification data: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _handleApply(GamerUser user) async {
    final bool canApply = VerificationService.canApplyForVerification(
      user,
      squadsCount: _liveStats?.squadsCount,
      clipsCount: _liveStats?.clipsCount,
      likesReceived: _liveStats?.likesReceived,
      commentsFromOthersCount: _liveStats?.commentsFromOthersCount,
      referralsCount: _liveStats?.referralsCount,
    );

    if (!canApply) {
      final reqs = VerificationService.getRequirements(
        user,
        squadsCount: _liveStats?.squadsCount,
        clipsCount: _liveStats?.clipsCount,
        likesReceived: _liveStats?.likesReceived,
        commentsFromOthersCount: _liveStats?.commentsFromOthersCount,
        referralsCount: _liveStats?.referralsCount,
      );
      final remaining = reqs
          .where((r) => !r.isMet)
          .map((r) => r.missingReason ?? r.title)
          .toList();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFFFF4655),
          content: Text(
            remaining.isNotEmpty
                ? 'Complete remaining criteria to apply: ${remaining.first}'
                : 'Complete all 5 Blue Tick requirements before applying.',
          ),
        ),
      );
      return;
    }

    setState(() => _isSubmitting = true);

    try {
      final result = await VerificationService.applyForVerification(
        user,
        stats: _liveStats,
      );

      if (!mounted) return;
      if (result.success && result.isVerified) {
        final verifiedUser = await _authService.fetchUserProfile(user.uid);
        setState(() {
          _currentUser = verifiedUser ??
              user.copyWith(
                verificationStatus: 'verified',
                blueTickStatus: 'approved',
                isVerified: true,
                isBlueTickVerified: true,
              );
        });
        _showVerifiedCelebrationDialog();
      } else if (result.success) {
        final updatedUser = await _authService.fetchUserProfile(user.uid);
        setState(() {
          _currentUser = updatedUser ??
              user.copyWith(
                verificationStatus: 'pending',
                blueTickStatus: 'pending',
                isVerified: false,
              );
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: const Color(0xFF1877F2),
            content: Text(
              result.message,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            ),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: const Color(0xFFFF4655),
            content: Text(result.message),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: const Color(0xFFFF4655),
            content: Text('err_failed_with_msg'.tr(args: [e.toString()])),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  void _showVerifiedCelebrationDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: Color(0xFF1877F2), width: 2),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.verified_rounded, color: Color(0xFF1877F2), size: 64),
            const SizedBox(height: 16),
            Text(
              'dialog_verified_celebration_title'.tr(),
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 20,
                fontWeight: FontWeight.w900,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'dialog_verified_celebration_desc'.tr(),
              style: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              height: 44,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1877F2),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () => Navigator.pop(ctx),
                child: Text(
                  'btn_lets_flex'.tr(),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showLinkGameUidDialog(GamerUser user) {
    String selectedGame = user.selectedGame.isNotEmpty
        ? user.selectedGame
        : (user.favoriteGame.isNotEmpty ? user.favoriteGame : 'BGMI');
    final supportedGames = [
      'BGMI',
      'PUBG Mobile',
      'Free Fire',
      'COD Mobile',
      'Valorant',
      'Other'
    ];
    if (!supportedGames.contains(selectedGame)) selectedGame = 'Other';
    final controller = TextEditingController(text: user.gameId);

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          backgroundColor: ThemeService.card,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            'dialog_link_game_uid_title'.tr(),
            style: TextStyle(
              color: ThemeService.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.bold,
            ),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                value: selectedGame,
                dropdownColor: ThemeService.card,
                style: TextStyle(color: ThemeService.textPrimary),
                decoration: InputDecoration(
                  labelText: 'label_select_game'.tr(),
                  labelStyle: TextStyle(color: ThemeService.textSecondary),
                ),
                items: supportedGames
                    .map(
                      (g) => DropdownMenuItem(
                        value: g,
                        child: Text(g, style: TextStyle(color: ThemeService.textPrimary)),
                      ),
                    )
                    .toList(),
                onChanged: (v) {
                  if (v != null) setDlgState(() => selectedGame = v);
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                style: TextStyle(color: ThemeService.textPrimary),
                decoration: InputDecoration(
                  labelText: 'label_character_uid'.tr(),
                  labelStyle: TextStyle(color: ThemeService.textSecondary),
                  hintText: 'hint_character_uid'.tr(),
                  hintStyle: TextStyle(color: ThemeService.textSecondary.withOpacity(0.5)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(
                'cancel'.tr(),
                style: TextStyle(color: ThemeService.textSecondary),
              ),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF1877F2)),
              onPressed: () async {
                final val = controller.text.trim();
                if (val.isNotEmpty) {
                  Navigator.pop(ctx);
                  await VerificationService.linkGameId(
                    userId: user.uid,
                    gameId: val,
                    gameName: selectedGame,
                  );
                  _refreshData();
                }
              },
              child: Text(
                'save'.tr(),
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return StreamBuilder<GamerUser?>(
          stream: _authService.userProfileStream(
            _currentUser?.uid ?? _authService.currentUid ?? '',
          ),
          builder: (context, snapshot) {
            final user = snapshot.data ?? _currentUser;

            return Scaffold(
              backgroundColor: ThemeService.bg,
              appBar: AppBar(
                backgroundColor: ThemeService.appBarBg,
                elevation: ThemeService.isDarkMode ? 0 : 1,
                leading: IconButton(
                  icon: Icon(
                    Icons.arrow_back_ios_new_rounded,
                    color: ThemeService.textPrimary,
                    size: 20,
                  ),
                  onPressed: () => Navigator.pop(context),
                ),
                title: Row(
                  children: [
                    const Icon(Icons.verified_rounded, color: Color(0xFF1877F2), size: 22),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'title_blue_tick_verification'.tr(),
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 17,
                          color: ThemeService.textPrimary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                actions: [
                  IconButton(
                    icon: const Icon(Icons.refresh_rounded, color: Color(0xFF1877F2)),
                    tooltip: 'tooltip_refresh'.tr(),
                    onPressed: _refreshData,
                  ),
                ],
              ),
              body: user == null
                  ? const Center(child: CircularProgressIndicator(color: Color(0xFF1877F2)))
                  : _isLoading
                      ? const Center(child: CircularProgressIndicator(color: Color(0xFF1877F2)))
                      : _buildBody(user),
            );
          },
        );
      },
    );
  }

  Widget _buildBody(GamerUser user) {
    final reqs = VerificationService.getRequirements(
      user,
      squadsCount: _liveStats?.squadsCount,
      clipsCount: _liveStats?.clipsCount,
      likesReceived: _liveStats?.likesReceived,
      commentsFromOthersCount: _liveStats?.commentsFromOthersCount,
      referralsCount: _liveStats?.referralsCount,
    );

    final bool isVerified = user.isVerified ||
        user.verificationStatus == 'verified' ||
        user.blueTickStatus == 'approved' ||
        user.hasBlueTick;
    final bool isPending =
        (user.verificationStatus == 'pending' || user.blueTickStatus == 'pending') &&
            !isVerified;

    final int metCount = reqs.where((r) => r.isMet).length;
    final int totalCount = reqs.length;
    final int remainingCount = (totalCount - metCount).clamp(0, totalCount);
    final bool allMet = user.isOwnerUser || (metCount == totalCount && totalCount > 0);

    return RefreshIndicator(
      onRefresh: _refreshData,
      color: const Color(0xFF1877F2),
      backgroundColor: ThemeService.card,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildStatusHeaderCard(
              user,
              isVerified: isVerified,
              isPending: isPending,
              metCount: metCount,
              totalCount: totalCount,
              remainingCount: remainingCount,
            ),
            const SizedBox(height: 18),

            // Section Header: 5 Mandatory Requirements
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    'BLUE TICK ELIGIBILITY REQUIREMENTS (ALL 5 REQUIRED)',
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: allMet
                        ? const Color(0xFF00FF88).withOpacity(0.15)
                        : ThemeService.cardSecondary,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: allMet ? const Color(0xFF00FF88) : ThemeService.border,
                    ),
                  ),
                  child: Text(
                    '$metCount / $totalCount Completed',
                    style: TextStyle(
                      color: allMet ? const Color(0xFF00FF88) : ThemeService.textPrimary,
                      fontWeight: FontWeight.w900,
                      fontSize: 11.5,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            ...reqs.map((item) => _buildRequirementCard(item, user)),

            const SizedBox(height: 20),

            _buildBottomAction(
              user,
              allMet: allMet,
              isVerified: isVerified,
              isPending: isPending,
              remainingCount: remainingCount,
            ),

            const SizedBox(height: 16),

            if (!isVerified) _buildQuickActionShortcuts(user),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusHeaderCard(
    GamerUser user, {
    required bool isVerified,
    required bool isPending,
    required int metCount,
    required int totalCount,
    required int remainingCount,
  }) {
    if (user.isOwnerUser) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: ThemeService.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFFFD700), width: 1.5),
        ),
        child: Column(
          children: [
            const Icon(Icons.workspace_premium_rounded, color: Color(0xFFFFD700), size: 40),
            const SizedBox(height: 8),
            Text(
              'owner_creator_badge'.tr(),
              style: const TextStyle(
                color: Color(0xFFFFD700),
                fontSize: 18,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'owner_creator_desc'.tr(),
              style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
            ),
          ],
        ),
      );
    }

    if (isVerified) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: ThemeService.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFF1877F2), width: 1.5),
        ),
        child: Column(
          children: [
            const Icon(Icons.verified_rounded, color: Color(0xFF1877F2), size: 44),
            const SizedBox(height: 8),
            Text(
              'status_verified_blue_tick'.tr(),
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'status_verified_gamer_desc'.tr(args: [user.username]),
              style: TextStyle(color: ThemeService.textSecondary, fontSize: 12.5),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    if (isPending) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: ThemeService.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFFF8A00), width: 1.5),
        ),
        child: Column(
          children: [
            const Icon(Icons.hourglass_top_rounded, color: Color(0xFFFF8A00), size: 40),
            const SizedBox(height: 8),
            Text(
              'status_under_review_24h'.tr(),
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'status_under_review_note'.tr(),
              style: TextStyle(color: ThemeService.textSecondary, fontSize: 12),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    final double overallProgress =
        totalCount > 0 ? (metCount / totalCount.toDouble()).clamp(0.0, 1.0) : 0.0;
    final bool allCompleted = metCount == totalCount && totalCount > 0;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: allCompleted
              ? const Color(0xFF00FF88).withOpacity(0.6)
              : const Color(0xFF1877F2).withOpacity(0.45),
          width: 1.3,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.verified, color: Color(0xFF1877F2), size: 28),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'get_official_blue_tick_title'.tr(),
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      allCompleted
                          ? 'All 5 requirements completed! You now qualify to apply for Blue Tick verification.'
                          : 'Qualify by completing all 5 milestones: 50 Squads, 100 Posts, 2,000 Likes, 500 Comments from others, and 2 Referrals.',
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11.5,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: overallProgress,
              minHeight: 7,
              backgroundColor: ThemeService.cardSecondary,
              valueColor: AlwaysStoppedAnimation<Color>(
                allCompleted ? const Color(0xFF00FF88) : const Color(0xFF1877F2),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF00FF88).withOpacity(0.1),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: const Color(0xFF00FF88).withOpacity(0.35),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        Icons.check_circle_rounded,
                        color: Color(0xFF00FF88),
                        size: 15,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Completed: $metCount / $totalCount',
                        style: const TextStyle(
                          color: Color(0xFF00FF88),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                  decoration: BoxDecoration(
                    color: remainingCount == 0
                        ? const Color(0xFF00FF88).withOpacity(0.1)
                        : const Color(0xFFFF6B00).withOpacity(0.12),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: remainingCount == 0
                          ? const Color(0xFF00FF88).withOpacity(0.35)
                          : const Color(0xFFFF6B00).withOpacity(0.4),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        remainingCount == 0
                            ? Icons.verified_rounded
                            : Icons.pending_actions_rounded,
                        color: remainingCount == 0
                            ? const Color(0xFF00FF88)
                            : const Color(0xFFFF8A00),
                        size: 15,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        remainingCount == 0
                            ? 'Ready to Apply'
                            : 'Remaining: $remainingCount',
                        style: TextStyle(
                          color: remainingCount == 0
                              ? const Color(0xFF00FF88)
                              : const Color(0xFFFF8A00),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRequirementCard(VerificationRequirementItem item, GamerUser user) {
    final int percent = (item.progress * 100).round().clamp(0, 100);
    final bool isReferralCard = item.id == 5;
    final String myReferralCode = CoinWalletService().getReferralCode(user.uid);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: item.isMet
              ? const Color(0xFF00FF88).withOpacity(0.55)
              : const Color(0xFFFF4655).withOpacity(0.4),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: item.isMet
                      ? const Color(0xFF00FF88).withOpacity(0.14)
                      : const Color(0xFFFF4655).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  item.icon,
                  color: item.isMet ? const Color(0xFF00FF88) : const Color(0xFFFF4655),
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 13.8,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      item.description,
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 11.2,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: item.isMet
                      ? const Color(0xFF00FF88).withOpacity(0.16)
                      : const Color(0xFFFF4655).withOpacity(0.14),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: item.isMet
                        ? const Color(0xFF00FF88).withOpacity(0.55)
                        : const Color(0xFFFF4655).withOpacity(0.45),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      item.isMet ? Icons.check_circle_rounded : Icons.schedule_rounded,
                      color: item.isMet ? const Color(0xFF00FF88) : const Color(0xFFFF4655),
                      size: 13,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      item.isMet ? 'COMPLETED' : 'REMAINING',
                      style: TextStyle(
                        color: item.isMet ? const Color(0xFF00FF88) : const Color(0xFFFF4655),
                        fontSize: 9.8,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(5),
            child: LinearProgressIndicator(
              value: item.progress,
              minHeight: 6,
              backgroundColor: ThemeService.cardSecondary,
              valueColor: AlwaysStoppedAnimation<Color>(
                item.isMet ? const Color(0xFF00FF88) : const Color(0xFFFF6B00),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                item.currentFormatted,
                style: TextStyle(
                  color: item.isMet ? const Color(0xFF00FF88) : ThemeService.textPrimary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Text(
                '$percent% • Target: ${item.targetFormatted}',
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 10.8,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          if (!item.isMet && item.missingReason != null) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                const Icon(
                  Icons.info_outline_rounded,
                  size: 13,
                  color: Color(0xFFFF8A00),
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    'Remaining: ${item.missingReason}',
                    style: const TextStyle(
                      color: Color(0xFFFF8A00),
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (isReferralCard && myReferralCode.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: ThemeService.cardSecondary,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: ThemeService.border),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.card_giftcard_rounded,
                    size: 16,
                    color: Color(0xFF38BDF8),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Your Referral Code: $myReferralCode',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: myReferralCode));
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          backgroundColor: const Color(0xFF1877F2),
                          content: Text(
                            'Referral Code copied: $myReferralCode',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      );
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1877F2).withOpacity(0.16),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: const Color(0xFF1877F2).withOpacity(0.5),
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.copy_rounded, size: 13, color: Color(0xFF1877F2)),
                          SizedBox(width: 4),
                          Text(
                            'Copy Code',
                            style: TextStyle(
                              color: Color(0xFF1877F2),
                              fontSize: 11,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBottomAction(
    GamerUser user, {
    required bool allMet,
    required bool isVerified,
    required bool isPending,
    required int remainingCount,
  }) {
    if (isVerified) {
      return Container(
        width: double.infinity,
        height: 48,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: const Color(0xFF1877F2).withOpacity(0.15),
          border: Border.all(color: const Color(0xFF1877F2), width: 1.5),
        ),
        child: Center(
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.verified_rounded, color: Color(0xFF1877F2), size: 20),
              const SizedBox(width: 8),
              Text(
                'official_verified_gamer_label'.tr(),
                style: const TextStyle(
                  color: Color(0xFF1877F2),
                  fontWeight: FontWeight.w900,
                  fontSize: 14,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (isPending) {
      return SizedBox(
        width: double.infinity,
        height: 48,
        child: ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFFFF8A00),
            foregroundColor: Colors.white,
            disabledBackgroundColor: const Color(0xFFFF8A00).withOpacity(0.85),
            disabledForegroundColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          icon: _isSubmitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                )
              : const Icon(Icons.hourglass_bottom_rounded, size: 18),
          label: Text(
            'btn_under_review_24h'.tr(),
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
          ),
          onPressed: null,
        ),
      );
    }

    return SizedBox(
      width: double.infinity,
      height: 50,
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: allMet ? const Color(0xFF1877F2) : ThemeService.cardSecondary,
          foregroundColor: allMet ? Colors.white : ThemeService.textSecondary,
          disabledBackgroundColor: ThemeService.cardSecondary,
          disabledForegroundColor: ThemeService.textSecondary,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: allMet ? const Color(0xFF1877F2) : ThemeService.border,
            ),
          ),
          elevation: 0,
        ),
        icon: _isSubmitting
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
              )
            : Icon(
                allMet ? Icons.verified_rounded : Icons.lock_outline_rounded,
                size: 18,
              ),
        label: Text(
          allMet
              ? 'Apply for Blue Tick Verification'
              : 'Complete $remainingCount Remaining Criteria to Apply',
          style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13.5),
        ),
        onPressed: allMet && !_isSubmitting ? () => _handleApply(user) : null,
      ),
    );
  }

  Widget _buildQuickActionShortcuts(GamerUser user) {
    final String myReferralCode = CoinWalletService().getReferralCode(user.uid);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: ThemeService.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'quick_shortcuts_title'.tr(),
            style: TextStyle(
              color: ThemeService.textSecondary,
              fontSize: 10.5,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Color(0xFF1877F2)),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                  ),
                  icon: const Icon(
                    Icons.add_photo_alternate_rounded,
                    color: Color(0xFF1877F2),
                    size: 15,
                  ),
                  label: Text(
                    'btn_post_picture'.tr(),
                    style: const TextStyle(
                      color: Color(0xFF1877F2),
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const CreatePostScreen()),
                    ).then((_) => _refreshData());
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Color(0xFF00FF88)),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                  ),
                  icon: const Icon(
                    Icons.person_add_alt_1_rounded,
                    color: Color(0xFF00FF88),
                    size: 15,
                  ),
                  label: const Text(
                    'Copy Referral Code',
                    style: TextStyle(
                      color: Color(0xFF00FF88),
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: myReferralCode));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        backgroundColor: const Color(0xFF1877F2),
                        content: Text(
                          'Referral Code copied: $myReferralCode',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: ThemeService.border),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                  ),
                  icon: Icon(
                    Icons.edit_note_rounded,
                    color: ThemeService.textPrimary,
                    size: 15,
                  ),
                  label: Text(
                    'btn_shortcut_edit_bio'.tr(),
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => CreateGamerIdScreen(
                          isEditing: true,
                          existingUser: user,
                        ),
                      ),
                    ).then((_) => _refreshData());
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(color: ThemeService.border),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                  ),
                  icon: const Icon(
                    Icons.sports_esports_rounded,
                    color: Color(0xFFFF6B00),
                    size: 15,
                  ),
                  label: Text(
                    'btn_shortcut_link_uid'.tr(),
                    style: const TextStyle(
                      color: Color(0xFFFF6B00),
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  onPressed: () => _showLinkGameUidDialog(user),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
