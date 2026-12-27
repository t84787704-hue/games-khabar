import 'dart:async';
import 'package:flutter/material.dart';
import '../services/ad_free_service.dart';
import '../services/theme_service.dart';
import '../services/tournament_ad_gate_service.dart';

/// Compact live ad-gate progress indicator rendered on tournament cards and
/// tournament detail screens for Free tournaments with `required_ads_to_join > 0`.
class TournamentAdGateCardProgress extends StatelessWidget {
  final String tournamentId;
  final int requiredAds;
  final bool compact;
  final VoidCallback? onTapWatch;

  const TournamentAdGateCardProgress({
    super.key,
    required this.tournamentId,
    required this.requiredAds,
    this.compact = true,
    this.onTapWatch,
  });

  @override
  Widget build(BuildContext context) {
    if (requiredAds <= 0 || tournamentId.trim().isEmpty) {
      return const SizedBox.shrink();
    }

    return ValueListenableBuilder<int>(
      valueListenable: TournamentAdGateService.revisionNotifier,
      builder: (context, _, __) {
        final progress = TournamentAdGateService.getCachedProgress(
          tournamentId: tournamentId,
          requiredAds: requiredAds,
        );
        final bool isDark = ThemeService.isDarkMode;
        final bool unlocked = progress.isUnlocked;
        final Color accent = unlocked
            ? (isDark ? const Color(0xFF00FF88) : const Color(0xFF047857))
            : (isDark ? const Color(0xFF38BDF8) : const Color(0xFF0369A1));

        final Widget content = Container(
          width: double.infinity,
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 10 : 12,
            vertical: compact ? 8 : 10,
          ),
          decoration: BoxDecoration(
            color: accent.withOpacity(isDark ? 0.11 : 0.09),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: accent.withOpacity(unlocked ? 0.50 : 0.38),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    unlocked
                        ? Icons.verified_rounded
                        : Icons.ondemand_video_rounded,
                    size: compact ? 15 : 17,
                    color: accent,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      unlocked
                          ? 'Ad-Gate Unlocked — Ready to Join'
                          : 'Free Entry Ad-Gate (${progress.remainingAds} ${progress.remainingAds == 1 ? 'ad' : 'ads'} left)',
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: compact ? 11.2 : 12.2,
                        fontWeight: FontWeight.w800,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2.5,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withOpacity(0.18),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      '${progress.clampedWatched}/${progress.requiredAds} Ads',
                      style: TextStyle(
                        color: accent,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(5),
                child: LinearProgressIndicator(
                  value: progress.progressFraction,
                  minHeight: compact ? 5 : 6,
                  backgroundColor: ThemeService.border.withOpacity(0.45),
                  valueColor: AlwaysStoppedAnimation<Color>(accent),
                ),
              ),
              if (!compact) ...[
                const SizedBox(height: 5),
                Text(
                  unlocked
                      ? 'All required ads completed (${progress.clampedWatched}/${progress.requiredAds}). Tap Join below to register.'
                      : 'Complete ${progress.requiredAds} short rewarded ${progress.requiredAds == 1 ? 'ad' : 'ads'} to unlock Free tournament registration.',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                  ),
                ),
              ],
            ],
          ),
        );

        if (onTapWatch == null || unlocked) {
          return content;
        }
        return Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(11),
            onTap: onTapWatch,
            child: content,
          ),
        );
      },
    );
  }
}

/// Modal bottom sheet that displays ad-gate progress, lets the player watch
/// required rewarded ads one by one (with retry support on load/playback
/// failure), and unlocks joining ONLY once all required completions are
/// recorded server/app-side.
class TournamentAdGateJoinSheet extends StatefulWidget {
  final String tournamentId;
  final String tournamentTitle;
  final int requiredAds;
  final bool isSoloMatch;

  const TournamentAdGateJoinSheet({
    super.key,
    required this.tournamentId,
    required this.tournamentTitle,
    required this.requiredAds,
    required this.isSoloMatch,
  });

  /// Opens the join ad-gate modal.
  /// Returns `true` ONLY when all required ads have been verified and recorded
  /// and the user confirms joining the tournament.
  static Future<bool> show({
    required BuildContext context,
    required String tournamentId,
    required String tournamentTitle,
    required int requiredAds,
    required bool isSoloMatch,
  }) async {
    if (requiredAds <= 0) return true;
    final bool? result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: ThemeService.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => TournamentAdGateJoinSheet(
        tournamentId: tournamentId,
        tournamentTitle: tournamentTitle,
        requiredAds: requiredAds,
        isSoloMatch: isSoloMatch,
      ),
    );
    return result == true;
  }

  @override
  State<TournamentAdGateJoinSheet> createState() =>
      _TournamentAdGateJoinSheetState();
}

class _TournamentAdGateJoinSheetState extends State<TournamentAdGateJoinSheet> {
  late TournamentAdGateProgress _progress;
  bool _isSyncing = true;
  bool _isWatchingAd = false;
  bool _hadLoadOrPlaybackFailure = false;
  String? _statusError;
  String? _statusSuccess;

  @override
  void initState() {
    super.initState();
    _progress = TournamentAdGateService.getCachedProgress(
      tournamentId: widget.tournamentId,
      requiredAds: widget.requiredAds,
    );
    _refreshProgress();
  }

  Future<void> _refreshProgress() async {
    if (!mounted) return;
    setState(() => _isSyncing = true);
    try {
      final fresh = await TournamentAdGateService.fetchUserProgress(
        tournamentId: widget.tournamentId,
        requiredAds: widget.requiredAds,
        forceRefresh: true,
      );
      if (mounted) {
        setState(() {
          _progress = fresh;
          _isSyncing = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isSyncing = false);
      }
    }
  }

  Future<void> _watchNextAd() async {
    if (_isWatchingAd || _isSyncing || _progress.isUnlocked) return;

    setState(() {
      _isWatchingAd = true;
      _hadLoadOrPlaybackFailure = false;
      _statusError = null;
      _statusSuccess = null;
    });

    final int nextStep = (_progress.clampedWatched + 1)
        .clamp(1, widget.requiredAds);
    String? servedNetwork;
    bool earnedReward = false;
    final Completer<void> rewardSaveCompleter = Completer<void>();

    try {
      final result = await AdFreeService().showRewardedAdForAction(
        context: context,
        actionTitle: 'Unlock Free Tournament ($nextStep/${widget.requiredAds})',
        requireRewardEarned: true,
        onAdServed: (network, _) {
          servedNetwork = network;
        },
        onRewardEarned: () {
          earnedReward = true;
          () async {
            try {
              final updated = await TournamentAdGateService.recordCompletedAd(
                tournamentId: widget.tournamentId,
                requiredAds: widget.requiredAds,
                adNetwork: servedNetwork,
              );
              if (mounted) {
                setState(() {
                  _progress = updated;
                  _hadLoadOrPlaybackFailure = false;
                  _statusError = null;
                  _statusSuccess = updated.isUnlocked
                      ? 'All ${updated.requiredAds} required ads completed! You can now join.'
                      : 'Ad ${updated.clampedWatched}/${updated.requiredAds} verified and saved!';
                });
              }
            } catch (e) {
              if (mounted) {
                setState(() {
                  _hadLoadOrPlaybackFailure = true;
                  _statusError =
                      'Ad completed, but saving progress failed. Tap Retry to sync or try again.';
                });
              }
            } finally {
              if (!rewardSaveCompleter.isCompleted) {
                rewardSaveCompleter.complete();
              }
            }
          }();
        },
        onAdNotCompleted: () {
          if (!rewardSaveCompleter.isCompleted) {
            rewardSaveCompleter.complete();
          }
        },
      );

      if (earnedReward) {
        await rewardSaveCompleter.future.timeout(
          const Duration(seconds: 6),
          onTimeout: () {},
        );
      } else {
        final String errCode = (result.errorCode ?? '').trim().toUpperCase();
        final String friendlyMsg;
        if (errCode == 'BUSY') {
          friendlyMsg =
              'Another ad is still finishing. Wait a second and tap Retry.';
        } else if (!result.shown) {
          friendlyMsg =
              'Ad failed to load right now. Please check your connection and tap Retry Loading Ad.';
        } else {
          friendlyMsg =
              'Ad was closed before completion. Watch the full ad to count toward unlocking.';
        }
        if (mounted) {
          setState(() {
            _hadLoadOrPlaybackFailure = true;
            _statusError = friendlyMsg;
            _statusSuccess = null;
          });
        }
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _hadLoadOrPlaybackFailure = true;
          _statusError =
              'Unable to load a rewarded ad right now. Please tap Retry Loading Ad.';
          _statusSuccess = null;
        });
      }
    } finally {
      if (mounted) {
        setState(() => _isWatchingAd = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = ThemeService.isDarkMode;
    final bool unlocked = _progress.isUnlocked;
    final Color primaryAccent = unlocked
        ? (isDark ? const Color(0xFF00FF88) : const Color(0xFF047857))
        : (isDark ? const Color(0xFF38BDF8) : const Color(0xFF0369A1));
    final int nextAdNumber =
        (_progress.clampedWatched + 1).clamp(1, widget.requiredAds);

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          18,
          14,
          18,
          MediaQuery.of(context).viewInsets.bottom + 20,
        ),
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
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: primaryAccent.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    unlocked
                        ? Icons.lock_open_rounded
                        : Icons.ondemand_video_rounded,
                    color: primaryAccent,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        unlocked
                            ? 'Entry Unlocked ✓'
                            : 'Complete Ads to Join Free Match',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        widget.tournamentTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: ThemeService.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: _isWatchingAd
                      ? null
                      : () => Navigator.pop(context, false),
                  icon: Icon(
                    Icons.close_rounded,
                    color: ThemeService.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: ThemeService.cardSecondary,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: primaryAccent.withOpacity(0.42),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Ad-Gate Progress',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 3.5,
                        ),
                        decoration: BoxDecoration(
                          color: primaryAccent.withOpacity(0.18),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          '${_progress.clampedWatched} / ${_progress.requiredAds} Completed',
                          style: TextStyle(
                            color: primaryAccent,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: _isSyncing ? null : _progress.progressFraction,
                      minHeight: 8,
                      backgroundColor: ThemeService.border.withOpacity(0.45),
                      valueColor: AlwaysStoppedAnimation<Color>(primaryAccent),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (int i = 1; i <= _progress.requiredAds; i++)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: i <= _progress.clampedWatched
                                ? const Color(0xFF00FF88).withOpacity(0.16)
                                : ThemeService.card,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: i <= _progress.clampedWatched
                                  ? const Color(0xFF00FF88)
                                  : ThemeService.border,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                i <= _progress.clampedWatched
                                    ? Icons.check_circle_rounded
                                    : Icons.play_circle_outline_rounded,
                                size: 14,
                                color: i <= _progress.clampedWatched
                                    ? (isDark
                                        ? const Color(0xFF00FF88)
                                        : const Color(0xFF047857))
                                    : ThemeService.textSecondary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'Ad $i',
                                style: TextStyle(
                                  color: i <= _progress.clampedWatched
                                      ? (isDark
                                          ? const Color(0xFF00FF88)
                                          : const Color(0xFF047857))
                                      : ThemeService.textSecondary,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    unlocked
                        ? 'Your completions are verified and saved. Tap Join below to secure your slot!'
                        : 'Watch ${_progress.remainingAds} more completed rewarded ${_progress.remainingAds == 1 ? 'ad' : 'ads'} to unlock registration for this Free tournament. Your progress is saved automatically.',
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            if (_statusError != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: const Color(0xFFFF4655).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: const Color(0xFFFF4655).withOpacity(0.45),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.error_outline_rounded,
                      color: Color(0xFFFF4655),
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _statusError!,
                        style: TextStyle(
                          color: isDark
                              ? const Color(0xFFFF9AA2)
                              : const Color(0xFFB91C1C),
                          fontSize: 11.8,
                          fontWeight: FontWeight.w700,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (_statusSuccess != null) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: const Color(0xFF00FF88).withOpacity(0.12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: const Color(0xFF00FF88).withOpacity(0.45),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.check_circle_rounded,
                      color: isDark
                          ? const Color(0xFF00FF88)
                          : const Color(0xFF047857),
                      size: 18,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _statusSuccess!,
                        style: TextStyle(
                          color: isDark
                              ? const Color(0xFF00FF88)
                              : const Color(0xFF047857),
                          fontSize: 11.8,
                          fontWeight: FontWeight.w800,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),
            if (!unlocked) ...[
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 48),
                    backgroundColor: _hadLoadOrPlaybackFailure
                        ? const Color(0xFFFF8A00)
                        : const Color(0xFF38BDF8),
                    foregroundColor: Colors.black,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: (_isWatchingAd || _isSyncing) ? null : _watchNextAd,
                  icon: _isWatchingAd
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: Colors.black,
                          ),
                        )
                      : Icon(
                          _hadLoadOrPlaybackFailure
                              ? Icons.refresh_rounded
                              : Icons.play_arrow_rounded,
                          size: 20,
                        ),
                  label: Text(
                    _isWatchingAd
                        ? 'Loading Rewarded Ad ($nextAdNumber/${widget.requiredAds})...'
                        : (_hadLoadOrPlaybackFailure
                            ? 'Retry Loading Ad ($nextAdNumber/${widget.requiredAds})'
                            : 'Watch Ad $nextAdNumber of ${widget.requiredAds}'),
                    style: const TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 13.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ],
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 48),
                  backgroundColor: unlocked
                      ? const Color(0xFF00FF88)
                      : ThemeService.cardSecondary,
                  foregroundColor:
                      unlocked ? Colors.black : ThemeService.textSecondary,
                  disabledBackgroundColor: ThemeService.cardSecondary,
                  disabledForegroundColor: ThemeService.textSecondary,
                  elevation: unlocked ? 2 : 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: unlocked
                        ? BorderSide.none
                        : BorderSide(color: ThemeService.border),
                  ),
                ),
                onPressed: (unlocked && !_isWatchingAd && !_isSyncing)
                    ? () => Navigator.pop(context, true)
                    : null,
                icon: Icon(
                  unlocked
                      ? Icons.group_add_rounded
                      : Icons.lock_outline_rounded,
                  size: 19,
                ),
                label: Text(
                  unlocked
                      ? (widget.isSoloMatch
                          ? 'Join Tournament Now ✓'
                          : 'Join Squad Now ✓')
                      : 'Join Locked • Complete ${_progress.remainingAds} More ${_progress.remainingAds == 1 ? 'Ad' : 'Ads'}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
