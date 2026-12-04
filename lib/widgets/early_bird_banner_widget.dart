import 'package:flutter/material.dart';
import '../models/gamer_user_model.dart';
import '../services/gamer_auth_service.dart';
import '../services/supabase_service.dart';
import '../services/verification_service.dart';
import '../screens/verification_screen.dart';

class EarlyBirdBannerWidget extends StatefulWidget {
  final String userId;

  const EarlyBirdBannerWidget({super.key, required this.userId});

  @override
  State<EarlyBirdBannerWidget> createState() => _EarlyBirdBannerWidgetState();
}

class _EarlyBirdBannerWidgetState extends State<EarlyBirdBannerWidget> {
  bool _isVisible = false;
  int _completedCount = 0;
  int _totalCount = 5;

  @override
  void initState() {
    super.initState();
    _checkEligibility();
  }

  Future<void> _checkEligibility() async {
    if (widget.userId.isEmpty) return;

    try {
      final userRes = await SupabaseService.client
          .from('users')
          .select('id, uid, username, display_name, followers_count, posts_count, likes_received, is_verified, blue_tick_status, verification_status')
          .or('id.eq.${widget.userId},uid.eq.${widget.userId}')
          .maybeSingle();

      if (userRes == null) return;

      final bool isAlreadyVerified = userRes['is_verified'] == true ||
          (userRes['blue_tick_status']?.toString().toLowerCase() == 'approved') ||
          (userRes['verification_status']?.toString().toLowerCase() == 'verified');

      if (isAlreadyVerified) {
        if (mounted) setState(() => _isVisible = false);
        return;
      }

      final stats = await VerificationService.fetchLiveStats(widget.userId);
      final gamer = GamerAuthService().currentGamer ??
          GamerUser.fromMap(Map<String, dynamic>.from(userRes), widget.userId);
      final reqs = VerificationService.getRequirements(
        gamer,
        squadsCount: stats.squadsCount,
        clipsCount: stats.clipsCount,
        likesReceived: stats.likesReceived,
        commentsFromOthersCount: stats.commentsFromOthersCount,
        referralsCount: stats.referralsCount,
      );

      if (mounted) {
        setState(() {
          _completedCount = reqs.where((r) => r.isMet).length;
          _totalCount = reqs.length;
          _isVisible = true;
        });
      }
    } catch (e) {
      debugPrint('[BlueTickBanner] Error: $e');
    }
  }

  void _dismissBanner() {
    if (mounted) {
      setState(() => _isVisible = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_isVisible) return const SizedBox.shrink();

    final bool isAllDone = _completedCount >= _totalCount && _totalCount > 0;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF0D1B2A), Color(0xFF1B263B), Color(0xFF0F3443)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: (isAllDone ? const Color(0xFF00FF88) : const Color(0xFF1877F2))
              .withOpacity(0.6),
          width: 1.2,
        ),
        boxShadow: [
          BoxShadow(
            color: (isAllDone ? const Color(0xFF00FF88) : const Color(0xFF1877F2))
                .withOpacity(0.14),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: (isAllDone ? const Color(0xFF00FF88) : const Color(0xFF1877F2))
                  .withOpacity(0.18),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.verified_rounded,
              color: isAllDone ? const Color(0xFF00FF88) : const Color(0xFF38BDF8),
              size: 24,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: InkWell(
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const VerificationScreen()),
                ).then((_) => _checkEligibility());
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        'Blue Tick Verification ',
                        style: TextStyle(
                          color: isAllDone
                              ? const Color(0xFF00FF88)
                              : const Color(0xFF38BDF8),
                          fontWeight: FontWeight.w900,
                          fontSize: 13,
                        ),
                      ),
                      Text(
                        '($_completedCount/$_totalCount Completed)',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    isAllDone
                        ? 'All 5 requirements met! Tap to submit your Blue Tick Verification application.'
                        : 'Requires 50 Squads, 100 Posts, 2,000 Likes, 500 Comments from others & 2 Referrals. Tap to track progress →',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.3,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close_rounded, color: Colors.white60, size: 20),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            tooltip: 'Hide Banner',
            onPressed: _dismissBanner,
          ),
        ],
      ),
    );
  }
}
