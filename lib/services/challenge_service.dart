import 'package:flutter/foundation.dart';
import '../models/challenge_model.dart';
import 'supabase_service.dart';
import 'notification_service.dart';
import 'package:easy_localization/easy_localization.dart';

class ChallengeService {
  static final ChallengeService _instance = ChallengeService._internal();
  factory ChallengeService() => _instance;
  ChallengeService._internal();

  bool _parseAllowChallenges(dynamic val) {
    if (val == null) return true;
    if (val is bool) return val;
    if (val is num) return val != 0;
    if (val is String) {
      final s = val.trim().toLowerCase();
      if (s == 'false' || s == '0' || s == 'f' || s == 'no') return false;
      if (s == 'true' || s == '1' || s == 't' || s == 'yes') return true;
    }
    return true;
  }

  /// Checks `profiles.allow_challenges` (and `users.allow_challenges` fallback)
  /// for [targetUserId]. Returns `false` if the target user has disabled challenges.
  Future<bool> canUserReceiveChallenges(String targetUserId) async {
    final cleanId = targetUserId.trim();
    if (cleanId.isEmpty) return true;
    final targetUuid = SupabaseService.toUuid(cleanId);

    try {
      Map<String, dynamic>? profRow;
      try {
        profRow = await SupabaseService.client
            .from('profiles')
            .select('allow_challenges')
            .eq('id', targetUuid)
            .maybeSingle();
      } catch (_) {
        profRow = await SupabaseService.client
            .from('profiles')
            .select()
            .eq('id', targetUuid)
            .maybeSingle();
      }

      if (profRow != null && profRow.containsKey('allow_challenges')) {
        return _parseAllowChallenges(profRow['allow_challenges']);
      }
    } catch (e) {
      debugPrint('[ChallengeService] profiles allow_challenges check note: $e');
    }

    try {
      final userRow = await SupabaseService.client
          .from('users')
          .select()
          .or('id.eq.$targetUuid,uid.eq.$cleanId')
          .maybeSingle();
      if (userRow != null) {
        if (userRow.containsKey('allow_challenges')) {
          return _parseAllowChallenges(userRow['allow_challenges']);
        }
        if (userRow['privacy_settings'] is Map) {
          final priv = Map<String, dynamic>.from(userRow['privacy_settings']);
          if (priv.containsKey('allow_challenges')) {
            return _parseAllowChallenges(priv['allow_challenges']);
          }
        }
      }
    } catch (e) {
      debugPrint('[ChallengeService] users allow_challenges check note: $e');
    }

    return true;
  }

  /// Send a 1v1 player challenge using the `player_challenges` table.
  Future<void> sendChallenge(GamerChallenge challenge) async {
    try {
      final challengerUuid = SupabaseService.toUuid(challenge.challengerId);
      final challengedUuid = SupabaseService.toUuid(challenge.challengedId);

      final allowed = await canUserReceiveChallenges(challenge.challengedId);
      if (!allowed) {
        throw Exception(
          'This player has disabled challenge requests in their privacy settings.',
        );
      }

      final inserted = await SupabaseService.client
          .from('player_challenges')
          .insert({
        'challenger_id': challengerUuid,
        'challenger_name': challenge.challengerName,
        'challenger_avatar': challenge.challengerAvatar,
        'challenged_id': challengedUuid,
        'challenged_name': challenge.challengedName,
        'challenged_avatar': challenge.challengedAvatar,
        'game': challenge.game,
        'mode': challenge.mode,
        'weapon_rule': challenge.weaponRule,
        'status': 'pending',
        'created_at': DateTime.now().toIso8601String(),
      }).select().single();

      try {
        await NotificationService().sendChallengeNotification(
          targetUserId: challenge.challengedId,
          challengerId: challenge.challengerId,
          challengerName: challenge.challengerName,
          challengeId: inserted['id'].toString(),
          gameName: challenge.game,
          challengerAvatar: challenge.challengerAvatar,
        );
      } catch (e) {
        debugPrint('[ChallengeService] Notification error: $e');
      }

      debugPrint('[ChallengeService] Challenge sent: ${inserted['id']}');
    } catch (e) {
      debugPrint('[ChallengeService] sendChallenge error: $e');
      rethrow;
    }
  }

  Future<void> acceptChallenge(
    String challengeId, {
    String? challengerUid,
    String? responderName,
  }) async {
    try {
      await SupabaseService.client
          .from('player_challenges')
          .update({'status': 'accepted'})
          .eq('id', challengeId);

      if (challengerUid != null && challengerUid.isNotEmpty) {
        try {
          final opponentName = responderName ?? 'default_opponent'.tr();
          await SupabaseService.sendNotification({
            'userId': SupabaseService.toUuid(challengerUid),
            'title': 'challenge_accepted_title'.tr(),
            'message': 'challenge_accepted_message'.tr(args: [opponentName]),
            'type': 'challenge_accepted',
          });
        } catch (e) {
          debugPrint('[ChallengeService] Notification error: $e');
        }
      }
    } catch (e) {
      debugPrint('[ChallengeService] acceptChallenge error: $e');
    }
  }

  Future<void> declineChallenge(String challengeId) async {
    try {
      await SupabaseService.client
          .from('player_challenges')
          .update({'status': 'declined'})
          .eq('id', challengeId);
    } catch (e) {
      debugPrint('[ChallengeService] declineChallenge error: $e');
    }
  }

  Future<void> setWinner(String challengeId, String winnerId) async {
    try {
      await SupabaseService.client.from('player_challenges').update({
        'status': 'completed',
        'winner_id': SupabaseService.toUuid(winnerId),
      }).eq('id', challengeId);
    } catch (e) {
      debugPrint('[ChallengeService] setWinner error: $e');
    }
  }

  Stream<List<GamerChallenge>> getUserChallengesStream(String userId) {
    if (userId.isEmpty) return Stream.value([]);
    final uuid = SupabaseService.toUuid(userId);
    return SupabaseService.client
        .from('player_challenges')
        .stream(primaryKey: ['id'])
        .order('created_at', ascending: false)
        .map((rows) {
      return rows
          .where((r) =>
              r['challenger_id']?.toString() == uuid ||
              r['challenged_id']?.toString() == uuid)
          .map((r) => GamerChallenge.fromSupabase(r))
          .toList();
    });
  }

  Stream<List<GamerChallenge>> getPendingIncomingChallenges(String userId) {
    if (userId.isEmpty) return Stream.value([]);
    final uuid = SupabaseService.toUuid(userId);
    return SupabaseService.client
        .from('player_challenges')
        .stream(primaryKey: ['id'])
        .map((rows) {
      return rows
          .where((r) =>
              r['challenged_id']?.toString() == uuid &&
              r['status']?.toString() == 'pending')
          .map((r) => GamerChallenge.fromSupabase(r))
          .toList();
    });
  }
}
