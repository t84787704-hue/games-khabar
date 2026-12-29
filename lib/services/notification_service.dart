import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/chat_model.dart';
import '../models/news_model.dart';
import '../models/notification_model.dart';
import 'direct_message_service.dart';
import 'dm_group_chat_service.dart';
import 'live_stream_service.dart';
import 'supabase_store_service.dart';
import 'supabase_service.dart';
import 'gamer_auth_service.dart';
import 'team_service.dart';
import 'tournament_entry_payment_service.dart';
import '../screens/news_detail_screen.dart';
import '../screens/notifications_screen.dart';
import '../screens/coin_wallet_screen.dart';
import '../screens/coin_store_screen.dart';
import '../screens/gamer_chat_screen.dart';
import '../screens/gamer_main_navigation_screen.dart';
import '../screens/gamer_profile_screen.dart';
import '../screens/gamer_rooms_screen.dart';
import '../screens/leaderboard_screen.dart';
import '../screens/live_stream_room_screen.dart';
import '../screens/live_streams_discovery_screen.dart';
import '../screens/team_match_room_screen.dart';
import '../screens/team_profile_screen.dart';
import '../screens/tournament_detail_screen.dart';

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;

  NotificationService._internal() {
    final curUser = SupabaseService.client.auth.currentUser;
    if (curUser != null) {
      refreshUnreadCount(curUser.id);
    }
  }

  static final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  final FlutterLocalNotificationsPlugin _localNotifications = FlutterLocalNotificationsPlugin();

  static const String topicName = 'all_news';
  static const String channelId = 'high_importance_channel';
  static const String chatChannelId = 'chat_messages_channel';
  static const String legacyChannelId = 'gamers_id_loud_alerts_v3';
  static const String channelName = 'High Importance Notifications';
  static const String chatChannelName = 'Chat & Group Messages';
  static const String channelDescription =
      'Instant match challenges, tournaments, squad alerts, chats and rewards';
  static const String chatChannelDescription =
      'Instant WhatsApp-style alerts for Direct and Group chat messages';
  static const String _kLastSavedFcmTokenPrefKey = 'last_saved_fcm_token_v1';

  /// Fixed notification ID for general gaming news alerts so updates replace
  /// a single notification rather than stacking duplicate alerts.
  static const int _kGamingNewsNotificationId = 90420;
  static const String _kGamingNewsAlertsPrefKey = 'gaming_news_alerts';
  static const String _kLastGamingNewsAlertMsKey = 'last_gaming_news_alert_ms_v2';
  static const String _kSeenGamingNewsIdsKey = 'seen_gaming_news_alert_ids_v2';
  static const Duration _kGamingNewsCooldown = Duration(hours: 6);

  final AndroidNotificationChannel _androidChannel = AndroidNotificationChannel(
    channelId,
    channelName,
    description: channelDescription,
    importance: Importance.max,
    playSound: true,
    enableVibration: true,
    vibrationPattern: Int64List.fromList([0, 500, 250, 500]),
    enableLights: true,
    ledColor: const Color(0xFF00FF88),
    showBadge: true,
  );

  final AndroidNotificationChannel _chatAndroidChannel =
      AndroidNotificationChannel(
    chatChannelId,
    chatChannelName,
    description: chatChannelDescription,
    importance: Importance.max,
    playSound: true,
    enableVibration: true,
    vibrationPattern: Int64List.fromList([0, 250, 120, 250]),
    enableLights: true,
    ledColor: const Color(0xFF00E5FF),
    showBadge: true,
  );

  final AndroidNotificationChannel _legacyAndroidChannel = AndroidNotificationChannel(
    legacyChannelId,
    'Gamers ID Alerts',
    description: channelDescription,
    importance: Importance.max,
    playSound: true,
    enableVibration: true,
    vibrationPattern: Int64List.fromList([0, 500, 250, 500]),
    enableLights: true,
    ledColor: const Color(0xFF00FF88),
    showBadge: true,
  );

  bool _isInitialized = false;
  bool _fcmListenersAttached = false;
  bool _initialFcmMessageChecked = false;
  bool _isAppInForeground = true;
  bool _isMainShellReady = false;
  String? _pendingRefreshedFcmToken;
  Map<String, dynamic>? _pendingTapPayload;
  String? _lastHandledTapSignature;
  DateTime? _lastHandledTapTime;

  /// Tracks the currently visible Direct or Group chat so alerts are suppressed
  /// ONLY while the user is actively viewing that exact conversation in foreground.
  String? _activeDirectPartnerId;
  String? _activeDirectPartnerUuid;
  final Set<String> _activeDirectPartnerAliases = <String>{};
  String? _activeGroupChatId;

  final ValueNotifier<int> unreadCountNotifier = ValueNotifier<int>(0);
  StreamSubscription? _realtimeNotifSub;
  RealtimeChannel? _incomingDirectMessagesChannel;
  String? _subscribedDirectMessagesUserId;
  StreamSubscription? _newsDocsSub;
  StreamSubscription? _inAppAuthSub;
  StreamSubscription? _squadAuthSub;
  StreamSubscription<String>? _tokenRefreshSub;
  StreamSubscription<RemoteMessage>? _onMessageSub;
  StreamSubscription<RemoteMessage>? _onMessageOpenedSub;
  Timer? _backgroundPollingTimer;
  String? _subscribedUserId;
  DateTime? _lastSavedFcmTokenAt;
  final Set<String> _seenNotificationIds = {};
  final Set<String> _seenNewsDocumentIds = {};
  final Set<String> _inFlightNotificationKeys = <String>{};
  final Set<String> _recentRewardNotificationKeys = <String>{};
  final Set<String> _shownLiveStreamAlertIds = <String>{};
  final Map<String, DateTime> _recentChatAlertKeys = <String, DateTime>{};
  final Map<String, String> _recentChatFingerprintMsgIds = <String, String>{};
  final Map<String, Map<String, String>> _senderProfileCache =
      <String, Map<String, String>>{};
  final Map<String, List<String>> _collapsedDuplicateIdsByPrimaryId =
      <String, List<String>>{};
  DateTime? _lastGamingNewsAlertTime;
  bool _isProcessingNewsAlert = false;

  /// Updates app foreground/background state so active-chat suppression only applies
  /// while the app is visible, and ensures FCM token syncs when returning to the app.
  void setAppForegroundState(bool isForeground) {
    _isAppInForeground = isForeground;
    if (isForeground) {
      unawaited(ensureFcmTokenSynced());
    }
  }

  /// Called by `GamerMainNavigationScreen` once the authenticated tab shell is
  /// mounted so any cold-start/terminated notification tap executes cleanly.
  void markMainShellReady(bool ready) {
    _isMainShellReady = ready;
    if (!ready) return;

    if (_pendingTapPayload != null) {
      final payload = _pendingTapPayload!;
      _pendingTapPayload = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _handleMessageTap(payload);
      });
      return;
    }

    // Fallback check in case getInitialMessage was not yet consumed during cold start
    if (!_initialFcmMessageChecked) {
      unawaited(_checkInitialFcmMessage());
    }
  }

  Future<void> _checkInitialFcmMessage() async {
    if (_initialFcmMessageChecked) return;
    _initialFcmMessageChecked = true;
    try {
      final RemoteMessage? initialMessage =
          await FirebaseMessaging.instance.getInitialMessage();
      if (initialMessage != null) {
        _queueOrHandleMessageTap(
          _buildTapPayloadFromRemoteMessage(initialMessage),
        );
      }
    } catch (e) {
      debugPrint('[NotificationService] getInitialMessage error: $e');
    }
  }

  void _queueOrHandleMessageTap(Map<String, dynamic> data) {
    if (data.isEmpty) return;
    final cleanMap = Map<String, dynamic>.from(data);

    // Deduplicate identical tap events fired across getInitialMessage + local launch details
    final tapSig = [
      (cleanMap['type'] ?? '').toString().trim().toLowerCase(),
      (cleanMap['message_id'] ?? cleanMap['notification_id'] ?? cleanMap['id'] ?? '')
          .toString()
          .trim()
          .toLowerCase(),
      (cleanMap['group_id'] ?? cleanMap['groupId'] ?? '').toString().trim().toLowerCase(),
      (cleanMap['sender_id'] ?? cleanMap['senderId'] ?? '').toString().trim().toLowerCase(),
      (cleanMap['stream_id'] ?? cleanMap['streamId'] ?? '').toString().trim().toLowerCase(),
    ].join('|');
    final now = DateTime.now();
    if (_lastHandledTapSignature == tapSig &&
        _lastHandledTapTime != null &&
        now.difference(_lastHandledTapTime!).inMilliseconds < 2500) {
      return;
    }
    _lastHandledTapSignature = tapSig;
    _lastHandledTapTime = now;

    if (!_isMainShellReady || navigatorKey.currentState == null) {
      _pendingTapPayload = cleanMap;
      return;
    }
    _handleMessageTap(cleanMap);
  }

  /// Registers the currently open Direct or Group chat screen and clears its
  /// existing Android status-bar notification (WhatsApp-style).
  void setActiveChat({
    String? partnerId,
    List<String> partnerAliases = const <String>[],
    String? groupId,
  }) {
    final cleanGroup = (groupId ?? '').trim();
    final cleanPartner = (partnerId ?? '').trim();
    if (cleanGroup.isNotEmpty) {
      _activeGroupChatId = cleanGroup;
      _activeDirectPartnerId = null;
      _activeDirectPartnerUuid = null;
      _activeDirectPartnerAliases.clear();
      unawaited(cancelChatNotification(groupId: cleanGroup));
    } else if (cleanPartner.isNotEmpty) {
      _activeDirectPartnerId = cleanPartner.toLowerCase();
      _activeDirectPartnerUuid =
          SupabaseService.toUuid(cleanPartner).toLowerCase();
      _activeDirectPartnerAliases
        ..clear()
        ..add(cleanPartner.toLowerCase())
        ..add(SupabaseService.toUuid(cleanPartner).toLowerCase());
      for (final alias in partnerAliases) {
        final a = alias.trim();
        if (a.isNotEmpty) {
          _activeDirectPartnerAliases.add(a.toLowerCase());
          _activeDirectPartnerAliases.add(SupabaseService.toUuid(a).toLowerCase());
        }
      }
      _activeGroupChatId = null;
      unawaited(
        cancelChatNotification(
          partnerId: cleanPartner,
          partnerAliases: _activeDirectPartnerAliases.toList(),
        ),
      );
    }
  }

  /// Clears active chat tracking when leaving `GamerChatScreen` or backgrounding the app.
  void clearActiveChat({String? partnerId, String? groupId}) {
    final cleanGroup = (groupId ?? '').trim();
    final cleanPartner = (partnerId ?? '').trim();
    if (cleanGroup.isNotEmpty) {
      if (_activeGroupChatId == cleanGroup) {
        _activeGroupChatId = null;
      }
      return;
    }
    if (cleanPartner.isNotEmpty) {
      final lower = cleanPartner.toLowerCase();
      final uuidLower = SupabaseService.toUuid(cleanPartner).toLowerCase();
      if (_activeDirectPartnerId == lower ||
          _activeDirectPartnerUuid == uuidLower ||
          _activeDirectPartnerAliases.contains(lower) ||
          _activeDirectPartnerAliases.contains(uuidLower)) {
        _activeDirectPartnerId = null;
        _activeDirectPartnerUuid = null;
        _activeDirectPartnerAliases.clear();
      }
      return;
    }
    _activeGroupChatId = null;
    _activeDirectPartnerId = null;
    _activeDirectPartnerUuid = null;
    _activeDirectPartnerAliases.clear();
  }

  /// Deterministic Android notification ID per conversation/group so repeated
  /// messages in the same chat update cleanly while distinct chats stack separately.
  static int chatNotificationIdFor({String? senderId, String? groupId}) {
    final cleanGroup = (groupId ?? '').trim().toLowerCase();
    final cleanSender = (senderId ?? '').trim().toLowerCase();
    final key = cleanGroup.isNotEmpty
        ? 'group:$cleanGroup'
        : (cleanSender.isNotEmpty
            ? 'dm:${SupabaseService.toUuid(cleanSender).toLowerCase()}'
            : 'chat:general');
    int hash = 2166136261;
    for (final unit in key.codeUnits) {
      hash ^= unit;
      hash = (hash * 16777619) & 0x7fffffff;
    }
    return 200000 + (hash % 90000);
  }

  static String? chatNotificationTagFor({String? senderId, String? groupId}) {
    final cleanGroup = (groupId ?? '').trim();
    if (cleanGroup.isNotEmpty) return 'group_$cleanGroup';
    final cleanSender = (senderId ?? '').trim();
    if (cleanSender.isNotEmpty) return 'dm_$cleanSender';
    return null;
  }

  Future<void> cancelChatNotification({
    String? partnerId,
    List<String> partnerAliases = const <String>[],
    String? groupId,
  }) async {
    try {
      final id = chatNotificationIdFor(senderId: partnerId, groupId: groupId);
      await _localNotifications.cancel(id);

      final cleanGroup = (groupId ?? '').trim();
      if (cleanGroup.isNotEmpty) {
        final groupTag = 'group_$cleanGroup';
        await _localNotifications.cancel(id, tag: groupTag);
        // OS-delivered FCM notifications with a `tag` use notification ID 0 on Android
        await _localNotifications.cancel(0, tag: groupTag);
        return;
      }

      final candidateSenderIds = <String>{};
      final cleanPartner = (partnerId ?? '').trim();
      if (cleanPartner.isNotEmpty) {
        candidateSenderIds.add(cleanPartner);
        candidateSenderIds.add(cleanPartner.toLowerCase());
        candidateSenderIds.add(SupabaseService.toUuid(cleanPartner));
      }
      for (final alias in partnerAliases) {
        final a = alias.trim();
        if (a.isNotEmpty) {
          candidateSenderIds.add(a);
          candidateSenderIds.add(a.toLowerCase());
          candidateSenderIds.add(SupabaseService.toUuid(a));
        }
      }

      for (final sid in candidateSenderIds) {
        final tag = 'dm_$sid';
        await _localNotifications.cancel(id, tag: tag);
        await _localNotifications.cancel(0, tag: tag);
      }
    } catch (_) {}
  }

  static bool _isChatNotificationType(
    String type,
    Map<String, dynamic>? data,
  ) {
    final lower = type.trim().toLowerCase();
    if (lower == 'direct_message' ||
        lower == 'group_message' ||
        lower == 'message_reaction' ||
        lower == 'group_message_reaction' ||
        lower == 'chat' ||
        lower == 'message' ||
        lower == 'dm') {
      return true;
    }
    // Any explicit non-chat notification type (tournament, reward, team, social,
    // news, system, etc.) must NEVER be misclassified as a chat notification even
    // if backend payloads include message_id/sender_id/receiver_id fields.
    if (lower.isNotEmpty) {
      return false;
    }
    if (data != null) {
      final gId = (data['group_id'] ?? data['groupId'] ?? '').toString().trim();
      final cId = (data['chat_id'] ?? data['chatId'] ?? '').toString().trim();
      if (gId.isNotEmpty || cId.isNotEmpty) {
        return true;
      }
    }
    return false;
  }

  bool _isMessageForActiveOpenChat({String? senderId, String? groupId}) {
    if (!_isAppInForeground) return false;
    final cleanGroup = (groupId ?? '').trim();
    if (cleanGroup.isNotEmpty) {
      return _activeGroupChatId != null &&
          _activeGroupChatId!.trim().toLowerCase() == cleanGroup.toLowerCase();
    }
    final cleanSender = (senderId ?? '').trim();
    if (cleanSender.isNotEmpty &&
        (_activeDirectPartnerId != null ||
            _activeDirectPartnerUuid != null ||
            _activeDirectPartnerAliases.isNotEmpty)) {
      final lower = cleanSender.toLowerCase();
      final uuidLower = SupabaseService.toUuid(cleanSender).toLowerCase();
      return _activeDirectPartnerId == lower ||
          _activeDirectPartnerUuid == lower ||
          _activeDirectPartnerId == uuidLower ||
          _activeDirectPartnerUuid == uuidLower ||
          _activeDirectPartnerAliases.contains(lower) ||
          _activeDirectPartnerAliases.contains(uuidLower);
    }
    return false;
  }

  /// Deduplicates incoming chat notifications between FCM pushes and Supabase
  /// Realtime `direct_messages` INSERT events (plus Group fan-out rows).
  bool _shouldSuppressDuplicateChatAlert({
    String? messageId,
    String? groupMessageId,
    String? senderId,
    String? groupId,
    String? preview,
  }) {
    final now = DateTime.now();
    _recentChatAlertKeys.removeWhere(
      (k, ts) {
        final expired = now.difference(ts).inSeconds > 120;
        if (expired) {
          _recentChatFingerprintMsgIds.remove(k);
        }
        return expired;
      },
    );

    final keys = <String>[];
    final cleanMsgId = (messageId ?? '').trim().toLowerCase();
    if (cleanMsgId.isNotEmpty) {
      keys.add('msg:$cleanMsgId');
    }
    final cleanGroupMsgId = (groupMessageId ?? '').trim().toLowerCase();
    if (cleanGroupMsgId.isNotEmpty) {
      keys.add('gmsg:$cleanGroupMsgId');
    }

    final cleanSender = (senderId ?? '').trim().isNotEmpty
        ? SupabaseService.toUuid(senderId!.trim()).toLowerCase()
        : '';
    final cleanGroup = (groupId ?? '').trim().toLowerCase();
    final cleanPreview = (preview ?? '').trim().toLowerCase();
    final fingerprintKey =
        'fp:${cleanGroup.isNotEmpty ? cleanGroup : 'dm'}|$cleanSender|$cleanPreview';

    for (final k in keys) {
      if (_recentChatAlertKeys.containsKey(k)) {
        return true;
      }
    }
    final prevFp = _recentChatAlertKeys[fingerprintKey];
    if (prevFp != null && now.difference(prevFp).inSeconds <= 8) {
      final prevMsgId = _recentChatFingerprintMsgIds[fingerprintKey] ?? '';
      final bool hasDistinctExplicitIds = cleanMsgId.isNotEmpty &&
          prevMsgId.isNotEmpty &&
          cleanMsgId != prevMsgId;
      if (!hasDistinctExplicitIds) {
        return true;
      }
    }

    for (final k in keys) {
      _recentChatAlertKeys[k] = now;
    }
    if (cleanSender.isNotEmpty || cleanGroup.isNotEmpty) {
      _recentChatAlertKeys[fingerprintKey] = now;
      if (cleanMsgId.isNotEmpty) {
        _recentChatFingerprintMsgIds[fingerprintKey] = cleanMsgId;
      } else {
        _recentChatFingerprintMsgIds.remove(fingerprintKey);
      }
    }
    return false;
  }

  /// Ensures the current user's FCM token is synced to Supabase (e.g. on launch,
  /// resume, token refresh, or right after permission grant).
  Future<void> ensureFcmTokenSynced({bool force = false}) async {
    final uid = (SupabaseService.client.auth.currentUser?.id ??
            GamerAuthService().currentUid ??
            '')
        .trim();
    if (uid.isEmpty) return;
    final hasPendingRefresh =
        _pendingRefreshedFcmToken != null && _pendingRefreshedFcmToken!.isNotEmpty;
    if (!force &&
        !hasPendingRefresh &&
        _lastSavedFcmTokenAt != null &&
        DateTime.now().difference(_lastSavedFcmTokenAt!).inMinutes < 15) {
      return;
    }
    await saveUserFcmToken(
      explicitUid: uid,
      explicitToken: hasPendingRefresh ? _pendingRefreshedFcmToken : null,
    );
  }

  static final RegExp _claimCodeRegex = RegExp(r'#RW-[0-9A-Za-z_-]+');
  static final RegExp _gameUidRegex = RegExp(r'Game UID:\s*([^\)\s•,]+)', caseSensitive: false);

  static String _extractClaimCode(String title, String body, Map<String, dynamic>? data) {
    final fromData = (data?['claim_code'] ?? data?['claimCode'] ?? '').toString().trim();
    if (fromData.isNotEmpty) return fromData.toUpperCase();
    final titleMatch = _claimCodeRegex.firstMatch(title);
    if (titleMatch != null) return (titleMatch.group(0) ?? '').toUpperCase();
    final bodyMatch = _claimCodeRegex.firstMatch(body);
    if (bodyMatch != null) return (bodyMatch.group(0) ?? '').toUpperCase();
    return '';
  }

  static String _extractGameUid(String body, Map<String, dynamic>? data) {
    final fromData = (data?['player_uid'] ?? data?['playerUid'] ?? data?['game_uid'] ?? '')
        .toString()
        .trim();
    if (fromData.isNotEmpty) return fromData.toLowerCase();
    final match = _gameUidRegex.firstMatch(body);
    if (match != null) {
      return (match.group(1) ?? '').trim().toLowerCase();
    }
    return '';
  }

  static bool _isRewardSentNotification({
    required String type,
    required String title,
    required String body,
  }) {
    final lowerType = type.trim().toLowerCase();
    final cleanTitle = title.trim();
    return lowerType == 'reward_claim_delivered' ||
        cleanTitle.startsWith('Reward Sent!') ||
        body.contains('آپ کا ریوارڈ بھیج دیا گیا ہے');
  }

  static String _utcDayKey(DateTime dt) {
    final utc = dt.toUtc();
    final m = utc.month.toString().padLeft(2, '0');
    final d = utc.day.toString().padLeft(2, '0');
    return '${utc.year}-$m-$d';
  }

  /// Deduplicates notifications so multiple near-identical "Reward Sent! 🎁 (#RW-...)"
  /// notifications for the same user, Game UID, and day/cycle collapse into a single item.
  List<InAppNotification> deduplicateNotifications(List<InAppNotification> list) {
    if (list.length <= 1) return list;

    final sorted = List<InAppNotification>.from(list)
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    final Map<String, InAppNotification> primaryByGroupKey = <String, InAppNotification>{};
    final List<InAppNotification> result = <InAppNotification>[];

    for (final notif in sorted) {
      final String dayKey = _utcDayKey(notif.createdAt);
      final String userKey = notif.userId.trim().toLowerCase();
      final bool isRewardSent = _isRewardSentNotification(
        type: notif.type,
        title: notif.title,
        body: notif.body,
      );

      String groupKey;
      if (isRewardSent) {
        final String gameUid = _extractGameUid(notif.body, notif.data);
        final String weekKey = (notif.data?['week_key'] ?? '').toString().trim().toLowerCase();
        final String cyclePart = weekKey.isNotEmpty ? weekKey : dayKey;
        groupKey = 'reward_sent|$userKey|${gameUid.isNotEmpty ? gameUid : 'default'}|$cyclePart';
      } else {
        final String claimCode = _extractClaimCode(notif.title, notif.body, notif.data);
        if (claimCode.isNotEmpty && notif.type.toLowerCase().startsWith('reward_claim_')) {
          groupKey = 'reward_claim|$userKey|${notif.type.toLowerCase()}|$claimCode';
        } else {
          groupKey =
              'exact|$userKey|${notif.type.toLowerCase()}|${notif.title.trim()}|${notif.body.trim()}|$dayKey';
        }
      }

      final existingPrimary = primaryByGroupKey[groupKey];
      if (existingPrimary == null) {
        primaryByGroupKey[groupKey] = notif;
        _collapsedDuplicateIdsByPrimaryId[notif.id] = <String>[];
        result.add(notif);
      } else {
        final siblings =
            _collapsedDuplicateIdsByPrimaryId.putIfAbsent(existingPrimary.id, () => <String>[]);
        if (notif.id.isNotEmpty &&
            notif.id != existingPrimary.id &&
            !siblings.contains(notif.id)) {
          siblings.add(notif.id);
        }
      }
    }

    return result;
  }

  String _trOr(String key, String fallback, {List<String>? args}) {
    try {
      final translated = args != null ? key.tr(args: args) : key.tr();
      if (translated.isEmpty || translated == key || translated.startsWith('notif_')) {
        return fallback;
      }
      return translated;
    } catch (_) {
      return fallback;
    }
  }

  Future<bool> isGamingNewsAlertsEnabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_kGamingNewsAlertsPrefKey) ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> setGamingNewsAlertsEnabled(bool enabled) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kGamingNewsAlertsPrefKey, enabled);
      if (!enabled) {
        await _localNotifications.cancel(_kGamingNewsNotificationId);
      }
    } catch (_) {}
  }

  Future<void> _loadGamingNewsAlertState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedIds = prefs.getStringList(_kSeenGamingNewsIdsKey) ?? const <String>[];
      _seenNewsDocumentIds.addAll(savedIds);
      final lastMs = prefs.getInt(_kLastGamingNewsAlertMsKey);
      if (lastMs != null && lastMs > 0) {
        _lastGamingNewsAlertTime = DateTime.fromMillisecondsSinceEpoch(lastMs);
      }
      final enabled = prefs.getBool(_kGamingNewsAlertsPrefKey) ?? true;
      if (!enabled) {
        await _localNotifications.cancel(_kGamingNewsNotificationId);
      }
    } catch (_) {}
  }

  Future<void> _persistSeenNewsIds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = _seenNewsDocumentIds.toList();
      final trimmed = list.length > 200 ? list.sublist(list.length - 200) : list;
      await prefs.setStringList(_kSeenGamingNewsIdsKey, trimmed);
    } catch (_) {}
  }

  bool _isGenericOrFallbackNewsText(String text) {
    final clean = text.trim();
    if (clean.isEmpty) return true;
    final lower = clean.toLowerCase();
    return clean.startsWith('notif_') ||
        lower.contains('notif_new_news_fallback_title') ||
        lower.contains('notif_gaming_fallback') ||
        lower.contains('notif_gaming_news_fallback') ||
        lower.contains('check out the latest gaming updates and news') ||
        lower == 'gaming news' ||
        lower == 'new gaming alert' ||
        lower.contains('weekly #1 team') ||
        clean.contains('ہفتہ وار #1 ٹیم');
  }

  Future<bool> _canFireGamingNewsAlert({bool ignoreCooldown = false}) async {
    if (!await isGamingNewsAlertsEnabled()) {
      return false;
    }
    if (ignoreCooldown) return true;

    final now = DateTime.now();
    if (_lastGamingNewsAlertTime != null &&
        now.difference(_lastGamingNewsAlertTime!) < _kGamingNewsCooldown) {
      return false;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final lastMs = prefs.getInt(_kLastGamingNewsAlertMsKey);
      if (lastMs != null && lastMs > 0) {
        final savedTime = DateTime.fromMillisecondsSinceEpoch(lastMs);
        _lastGamingNewsAlertTime = savedTime;
        if (now.difference(savedTime) < _kGamingNewsCooldown) {
          return false;
        }
      }
    } catch (_) {}
    return true;
  }

  Future<void> _recordGamingNewsAlertFired() async {
    final now = DateTime.now();
    _lastGamingNewsAlertTime = now;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_kLastGamingNewsAlertMsKey, now.millisecondsSinceEpoch);
    } catch (_) {}
  }

  /// Background isolate handler invoked by top-level `_firebaseMessagingBackgroundHandler`
  static Future<void> handleBackgroundFcmMessage(RemoteMessage message) async {
    try {
      final Map<String, dynamic> data = message.data;
      final String type = (data['type'] ?? '').toString().trim().toLowerCase();
      final bool isChat = _isChatNotificationType(type, data);
      final String targetChannelId = isChat ? chatChannelId : channelId;
      final String targetChannelName = isChat ? chatChannelName : channelName;
      final String targetChannelDesc =
          isChat ? chatChannelDescription : channelDescription;
      final Int64List vibration = isChat
          ? Int64List.fromList([0, 250, 120, 250])
          : Int64List.fromList([0, 500, 250, 500]);

      final FlutterLocalNotificationsPlugin bgPlugin =
          FlutterLocalNotificationsPlugin();
      const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
      const iosInit = DarwinInitializationSettings();
      await bgPlugin.initialize(
        const InitializationSettings(android: androidInit, iOS: iosInit),
      );

      final androidImpl = bgPlugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      final bgChannel = AndroidNotificationChannel(
        targetChannelId,
        targetChannelName,
        description: targetChannelDesc,
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
        vibrationPattern: vibration,
        enableLights: true,
        ledColor: isChat ? const Color(0xFF00E5FF) : const Color(0xFF00FF88),
        showBadge: true,
      );
      await androidImpl?.createNotificationChannel(bgChannel);

      // If the FCM payload already includes a standard `notification` block,
      // Android/iOS OS displays it automatically in the system tray using the
      // channel above. Return here so we do not render a duplicate alert.
      if (message.notification != null) {
        debugPrint(
          '[NotificationService] Background/terminated FCM notification handled by OS: '
          'type=$type sender_id=${data['sender_id']} message_id=${data['message_id']}',
        );
        return;
      }

      final String title = (data['title'] ?? 'Gamers ID').toString().trim();
      final String body =
          (data['body'] ?? data['message'] ?? '').toString().trim();
      if (title.isEmpty && body.isEmpty) return;
      if (body == '[[DM_GROUP_SYNC]]' || body.contains('[[DM_GROUP_SYNC]]')) {
        return;
      }

      final String groupId =
          (data['group_id'] ?? data['groupId'] ?? '').toString().trim();
      final String senderId =
          (data['sender_id'] ?? data['senderId'] ?? '').toString().trim();

      final String? bgChatTag = isChat
          ? chatNotificationTagFor(senderId: senderId, groupId: groupId)
          : null;

      final androidDetails = AndroidNotificationDetails(
        targetChannelId,
        targetChannelName,
        channelDescription: targetChannelDesc,
        importance: Importance.max,
        priority: Priority.max,
        playSound: true,
        enableVibration: true,
        vibrationPattern: vibration,
        icon: '@mipmap/ic_launcher',
        color: isChat ? const Color(0xFF00E5FF) : const Color(0xFF00FF88),
        category: AndroidNotificationCategory.message,
        visibility: NotificationVisibility.public,
        autoCancel: true,
        tag: bgChatTag,
        groupKey: isChat ? 'com.gameskhabar.gamers_id.CHAT_MESSAGES' : null,
        styleInformation: BigTextStyleInformation(
          body,
          contentTitle: title,
          summaryText: isChat
              ? (groupId.isNotEmpty ? 'Group Chat' : 'Direct Message')
              : null,
        ),
      );

      const iosDetails = DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      );

      final int notifId = isChat
          ? chatNotificationIdFor(senderId: senderId, groupId: groupId)
          : DateTime.now().millisecondsSinceEpoch.remainder(100000);
      await bgPlugin.show(
        notifId,
        title,
        body,
        NotificationDetails(android: androidDetails, iOS: iosDetails),
        payload: jsonEncode({
          ...data,
          'title': title,
          'body': body,
          'click_action': 'FLUTTER_NOTIFICATION_CLICK',
        }),
      );
    } catch (e) {
      debugPrint('[NotificationService] handleBackgroundFcmMessage error: $e');
    }
  }

  static Map<String, dynamic> _buildTapPayloadFromRemoteMessage(
      RemoteMessage message) {
    final Map<String, dynamic> payload = <String, dynamic>{
      ...message.data,
    };
    final notif = message.notification;
    if (notif != null) {
      payload.putIfAbsent('title', () => notif.title ?? '');
      payload.putIfAbsent('body', () => notif.body ?? '');
    }
    return payload;
  }

  Future<void> _setupFcmListeners() async {
    if (_fcmListenersAttached) return;
    _fcmListenersAttached = true;

    try {
      await FirebaseMessaging.instance
          .setForegroundNotificationPresentationOptions(
        alert: true,
        badge: true,
        sound: true,
      );
    } catch (e) {
      debugPrint('[NotificationService] setForegroundPresentation error: $e');
    }

    // 1. Token refresh listener (buffers token if auth isn't hydrated yet)
    try {
      _tokenRefreshSub?.cancel();
      _tokenRefreshSub =
          FirebaseMessaging.instance.onTokenRefresh.listen((newToken) {
        final cleanToken = newToken.trim();
        if (cleanToken.isNotEmpty) {
          _pendingRefreshedFcmToken = cleanToken;
          debugPrint('[NotificationService] FCM token refreshed, upserting to Supabase');
          unawaited(saveUserFcmToken(explicitToken: cleanToken));
        }
      });
    } catch (e) {
      debugPrint('[NotificationService] onTokenRefresh listen error: $e');
    }

    // 2. Foreground FCM message listener
    try {
      _onMessageSub?.cancel();
      _onMessageSub =
          FirebaseMessaging.onMessage.listen((RemoteMessage message) {
        final Map<String, dynamic> data = Map<String, dynamic>.from(message.data);
        final String notifId = (data['message_id'] ??
                data['notification_id'] ??
                data['id'] ??
                message.messageId ??
                '')
            .toString()
            .trim();

        final String title =
            (message.notification?.title ?? data['title'] ?? 'Gamers ID')
                .toString()
                .trim();
        final String body =
            (message.notification?.body ?? data['body'] ?? data['message'] ?? '')
                .toString()
                .trim();
        if (title.isEmpty && body.isEmpty) return;
        if (body == '[[DM_GROUP_SYNC]]' || body.contains('[[DM_GROUP_SYNC]]')) {
          return;
        }

        final String rawType = (data['type'] ?? '').toString().trim();
        final String currentUid =
            (SupabaseService.client.auth.currentUser?.id ??
                    GamerAuthService().currentUid ??
                    '')
                .trim();
        final String senderId =
            (data['sender_id'] ?? data['senderId'] ?? '').toString().trim();
        final String receiverId =
            (data['receiver_id'] ?? data['user_id'] ?? currentUid)
                .toString()
                .trim();
        final String groupId =
            (data['group_id'] ?? data['groupId'] ?? '').toString().trim();
        final String messageId =
            (data['message_id'] ?? data['messageId'] ?? notifId)
                .toString()
                .trim();
        final String groupMessageId =
            (data['group_message_id'] ?? data['groupMessageId'] ?? '')
                .toString()
                .trim();

        final bool isChatMsg = _isChatNotificationType(rawType, data);
        final String resolvedType = rawType.isNotEmpty
            ? rawType
            : (isChatMsg
                ? (groupId.isNotEmpty ? 'group_message' : 'direct_message')
                : 'general');

        if (isChatMsg) {
          // Never alert the sender themselves
          if (currentUid.isNotEmpty && senderId.isNotEmpty) {
            final curUuid = SupabaseService.toUuid(currentUid).toLowerCase();
            final sndUuid = SupabaseService.toUuid(senderId).toLowerCase();
            if (curUuid == sndUuid ||
                currentUid.toLowerCase() == senderId.toLowerCase()) {
              return;
            }
          }
          // Hydrate incoming chat message into local cache & active streams FIRST
          // and refresh unread counts BEFORE checking visual duplicate suppression.
          final hydratedIncoming = _buildChatMessageFromNotificationData(
            data,
            isGroup: groupId.isNotEmpty,
            fallbackBody: body,
          );
          if (hydratedIncoming != null) {
            if (groupId.isNotEmpty) {
              DmGroupChatService().hydrateGroupMessageFromNotification(
                groupId,
                hydratedIncoming,
              );
            } else {
              DirectMessageService().hydrateMessageFromNotification(
                hydratedIncoming,
              );
            }
          }

          // Refresh the Messages tab unread badge and list immediately
          unawaited(DirectMessageService().refreshUnreadCount(null, true));
          DirectMessageService.requestConversationsRefresh();
        } else {
          // Refresh general notification unread count before dedup-skipping banner
          if (currentUid.isNotEmpty) {
            unawaited(refreshUnreadCount(currentUid));
          }
        }

        if (notifId.isNotEmpty && _seenNotificationIds.contains(notifId)) {
          return;
        }
        if (notifId.isNotEmpty) {
          _seenNotificationIds.add(notifId);
        }

        if (isChatMsg) {
          // Suppress popup ONLY if the user is currently viewing this exact sender chat / group
          if (_isMessageForActiveOpenChat(
            senderId: senderId,
            groupId: groupId,
          )) {
            return;
          }
          // Deduplicate against our Realtime direct_messages listener
          if (_shouldSuppressDuplicateChatAlert(
            messageId: messageId.isNotEmpty ? messageId : notifId,
            groupMessageId: groupMessageId,
            senderId: senderId,
            groupId: groupId,
            preview: body,
          )) {
            return;
          }
        }

        final enrichedData = <String, dynamic>{
          ...data,
          'type': resolvedType,
          if (senderId.isNotEmpty) 'sender_id': senderId,
          if (receiverId.isNotEmpty) 'receiver_id': receiverId,
          if (messageId.isNotEmpty) 'message_id': messageId,
          'title': title,
          'body': body,
        };

        final inAppNotif = InAppNotification(
          id: notifId.isNotEmpty
              ? notifId
              : 'fcm_${DateTime.now().millisecondsSinceEpoch}',
          userId: receiverId.isNotEmpty ? receiverId : currentUid,
          senderId: senderId.isNotEmpty ? senderId : null,
          senderName: (data['sender_name'] ?? data['senderName'])?.toString(),
          senderAvatar:
              (data['sender_avatar'] ?? data['senderAvatar'])?.toString(),
          type: resolvedType,
          title: title,
          body: body,
          data: enrichedData,
          isRead: false,
          createdAt: DateTime.now(),
        );
        showInAppLocalNotification(inAppNotif);
      });
    } catch (e) {
      debugPrint('[NotificationService] onMessage listen error: $e');
    }

    // 3. Background notification tap listener (app in background -> opened via tap)
    try {
      _onMessageOpenedSub?.cancel();
      _onMessageOpenedSub =
          FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
        _queueOrHandleMessageTap(_buildTapPayloadFromRemoteMessage(message));
      });
    } catch (e) {
      debugPrint('[NotificationService] onMessageOpenedApp error: $e');
    }

    // 4. Terminated state notification tap listener (app launched from cold start via tap)
    await _checkInitialFcmMessage();
  }

  Future<void> initialize() async {
    if (_isInitialized) return;
    _isInitialized = true;

    await _setupLocalNotifications();
    await _loadGamingNewsAlertState();
    await requestPermissions();
    await _setupFcmListeners();

    final curUser = SupabaseService.client.auth.currentUser;
    if (curUser != null) {
      await refreshUnreadCount(curUser.id);
      unawaited(saveUserFcmToken(explicitUid: curUser.id));
    }

    _listenForNewNewsDocuments();
    _listenForUserInAppNotifications();
    _listenForSquadNotifications();
  }

  /// Real-time stream of notifications for user
  Stream<List<InAppNotification>> notificationsStream(String userId) {
    if (userId.isEmpty) return Stream.value([]);
    try {
      final userUuid = SupabaseService.toUuid(userId).toLowerCase();
      final rawUid = userId.toLowerCase();

      return SupabaseService.client
          .from('notifications')
          .stream(primaryKey: ['id'])
          .map((rows) {
        final filtered = rows.where((r) {
          final target = (r['user_id'] ?? r['userId'] ?? '').toString().toLowerCase();
          return target == userUuid || target == rawUid;
        });

        final rawList = filtered.map((r) => InAppNotification.fromMap(r)).toList();
        rawList.sort((a, b) => b.createdAt.compareTo(a.createdAt));
        final list = deduplicateNotifications(rawList);

        final unread = list.where((n) => !n.isRead).length;
        unreadCountNotifier.value = unread;

        return list;
      }).asBroadcastStream();
    } catch (_) {
      return Stream.value([]);
    }
  }

  /// Real-time unread notifications count using Supabase stream
  Stream<int> getUnreadCountStream([String? userId]) {
    final uid = (userId != null && userId.isNotEmpty)
        ? userId
        : (SupabaseService.client.auth.currentUser?.id ?? '');
    if (uid.isEmpty) return Stream.value(0);

    try {
      final userUuid = SupabaseService.toUuid(uid).toLowerCase();
      final rawUid = uid.toLowerCase();

      return SupabaseService.client
          .from('notifications')
          .stream(primaryKey: ['id'])
          .map((rows) {
        final userRows = rows.where((r) {
          final target = (r['user_id'] ?? r['userId'] ?? '').toString().toLowerCase();
          return target == userUuid || target == rawUid;
        });
        final deduped = deduplicateNotifications(
          userRows.map((r) => InAppNotification.fromMap(r)).toList(),
        );
        final unread = deduped.where((n) => !n.isRead).length;

        unreadCountNotifier.value = unread;
        return unread;
      }).asBroadcastStream();
    } catch (_) {
      return Stream.value(0);
    }
  }

  Stream<int> unreadCountStream(String userId) => getUnreadCountStream(userId);

  void _listenForUserInAppNotifications() {
    try {
      final initialUser = SupabaseService.client.auth.currentUser;
      if (initialUser != null) {
        _subscribeToUserNotifications(initialUser.id);
      }

      _inAppAuthSub?.cancel();
      _inAppAuthSub = SupabaseService.client.auth.onAuthStateChange.listen(
        (data) {
          final user = data.session?.user;
          if (user == null) {
            unreadCountNotifier.value = 0;
            _subscribedUserId = null;
            _realtimeNotifSub?.cancel();
            _realtimeNotifSub = null;
            _unsubscribeIncomingDirectMessages();
            _backgroundPollingTimer?.cancel();
            _backgroundPollingTimer = null;
            _seenNotificationIds.clear();
            _recentChatAlertKeys.clear();
            _recentChatFingerprintMsgIds.clear();
            return;
          }
          _subscribeToUserNotifications(user.id);
        },
        onError: (e) {
          debugPrint('[NotificationService] inAppAuthSub error: $e');
        },
      );

      // Also listen to GamerAuthService's user notifier
      GamerAuthService().authUserNotifier.addListener(() {
        final gamerUser = GamerAuthService().authUserNotifier.value;
        if (gamerUser != null) {
          _subscribeToUserNotifications(gamerUser.id);
        }
      });
    } catch (_) {}
  }

  /// Explicit subscription helper accessible from anywhere
  void subscribeToUser(String userId) {
    if (userId.isEmpty) return;
    _subscribeToUserNotifications(userId);
  }

  /// Show quick high-priority banner and ring/vibrate
  Future<void> showBannerNotification({
    required String title,
    required String body,
    String? type,
    Map<String, dynamic>? data,
  }) async {
    final notif = InAppNotification(
      id: 'local_${DateTime.now().millisecondsSinceEpoch}',
      userId: SupabaseService.client.auth.currentUser?.id ?? '',
      type: type ?? 'general',
      title: title,
      body: body,
      isRead: false,
      createdAt: DateTime.now(),
      data: data,
    );
    await showInAppLocalNotification(notif);
  }

  void _subscribeToUserNotifications(String userId) {
    if (userId.isEmpty) return;
    refreshUnreadCount(userId);
    unawaited(saveUserFcmToken(explicitUid: userId));
    _subscribeToIncomingDirectMessages(userId);

    // Avoid tearing down and resetting isFirst when already subscribed to the same user
    if (_subscribedUserId == userId && _realtimeNotifSub != null) {
      return;
    }
    _subscribedUserId = userId;

    _realtimeNotifSub?.cancel();
    _backgroundPollingTimer?.cancel();
    bool isFirst = true;

    try {
      _realtimeNotifSub = SupabaseService.client
          .from('notifications')
          .stream(primaryKey: ['id'])
          .listen((rows) {
        final userUuid = SupabaseService.toUuid(userId).toLowerCase();
        final rawUid = userId.toLowerCase();

        final userRows = rows.where((r) {
          final target = (r['user_id'] ?? r['userId'] ?? '').toString().toLowerCase();
          return target == userUuid || target == rawUid;
        }).toList();

        final dedupedList = deduplicateNotifications(
          userRows.map((r) => InAppNotification.fromMap(r)).toList(),
        );
        final unread = dedupedList.where((n) => !n.isRead).length;
        unreadCountNotifier.value = unread;

        if (isFirst) {
          isFirst = false;
          // Record all pre-existing notification IDs on initial open/resume without firing burst banners
          for (final r in userRows) {
            final id = r['id']?.toString() ?? '';
            if (id.isNotEmpty) {
              _seenNotificationIds.add(id);
            }
          }
          return;
        }

        for (final r in userRows) {
          final id = r['id']?.toString() ?? '';
          if (id.isNotEmpty && !_seenNotificationIds.contains(id)) {
            _seenNotificationIds.add(id);
            final notif = InAppNotification.fromMap(r);
            if (!notif.isRead) {
              showInAppLocalNotification(notif);
            }
          }
        }
      }, onError: (_) {});
    } catch (_) {}

    // Fallback periodic poll every 90 seconds to guarantee delivery while minimizing mobile data usage
    _backgroundPollingTimer = Timer.periodic(const Duration(seconds: 90), (_) async {
      try {
        final userUuid = SupabaseService.toUuid(userId);
        dynamic rows;
        try {
          rows = await SupabaseService.client
              .from('notifications')
              .select()
              .eq('user_id', userUuid)
              .eq('is_read', false)
              .order('created_at', ascending: false)
              .limit(10);
        } catch (_) {}

        if (rows is List) {
          unreadCountNotifier.value = rows.length;
          final now = DateTime.now();
          for (final r in rows) {
            final id = r['id']?.toString() ?? '';
            if (id.isNotEmpty && !_seenNotificationIds.contains(id)) {
              _seenNotificationIds.add(id);
              final createdAtStr = r['created_at']?.toString() ?? '';
              bool shouldAlert = false;
              if (createdAtStr.isNotEmpty) {
                try {
                  final dt = DateTime.parse(createdAtStr);
                  if (now.difference(dt).inMinutes <= 5) {
                    shouldAlert = true;
                  }
                } catch (_) {}
              }
              if (shouldAlert) {
                final notif = InAppNotification.fromMap(r);
                showInAppLocalNotification(notif);
              }
            }
          }
        }
      } catch (_) {}
    });
  }

  void _unsubscribeIncomingDirectMessages() {
    _subscribedDirectMessagesUserId = null;
    final ch = _incomingDirectMessagesChannel;
    _incomingDirectMessagesChannel = null;
    if (ch != null) {
      try {
        unawaited(SupabaseService.client.removeChannel(ch));
      } catch (_) {}
    }
  }

  /// Subscribes globally to `public.direct_messages` INSERT events for the
  /// signed-in user so incoming Direct and Group messages immediately trigger
  /// WhatsApp-style notifications and refresh the Messages tab unread badge.
  void _subscribeToIncomingDirectMessages(String userId) {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return;
    final userUuid = SupabaseService.toUuid(cleanUid).toLowerCase();
    if (_subscribedDirectMessagesUserId == userUuid &&
        _incomingDirectMessagesChannel != null) {
      return;
    }

    _unsubscribeIncomingDirectMessages();
    _subscribedDirectMessagesUserId = userUuid;

    try {
      final channelName =
          'global_incoming_dm_${userUuid}_${DateTime.now().microsecondsSinceEpoch}';
      _incomingDirectMessagesChannel = SupabaseService.client
          .channel(channelName)
          .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: 'direct_messages',
            callback: (PostgresChangePayload payload) {
              final raw = payload.newRecord;
              if (raw.isEmpty) return;
              unawaited(
                _handleRealtimeIncomingDirectMessage(
                  Map<String, dynamic>.from(raw),
                  currentUserId: cleanUid,
                ),
              );
            },
          )
          .subscribe();
    } catch (e) {
      debugPrint(
        '[NotificationService] _subscribeToIncomingDirectMessages error: $e',
      );
    }
  }

  Future<Map<String, String>> _resolveSenderProfileQuick(
    String senderId, {
    String? fallbackName,
    String? fallbackAvatar,
  }) async {
    final cleanSender = senderId.trim();
    final cleanFallbackName = (fallbackName ?? '').trim();
    final cleanFallbackAvatar = (fallbackAvatar ?? '').trim();
    if (cleanSender.isEmpty) {
      return {
        'name': cleanFallbackName.isNotEmpty ? cleanFallbackName : 'Gamer',
        'avatar': cleanFallbackAvatar,
      };
    }

    final cacheKey = SupabaseService.toUuid(cleanSender).toLowerCase();
    final cached = _senderProfileCache[cacheKey];
    if (cached != null && (cached['name'] ?? '').isNotEmpty) {
      return {
        'name': cleanFallbackName.isNotEmpty
            ? cleanFallbackName
            : (cached['name'] ?? 'Gamer'),
        'avatar': cleanFallbackAvatar.isNotEmpty
            ? cleanFallbackAvatar
            : (cached['avatar'] ?? ''),
      };
    }

    if (cleanFallbackName.isNotEmpty) {
      _senderProfileCache[cacheKey] = {
        'name': cleanFallbackName,
        'avatar': cleanFallbackAvatar,
      };
      return {'name': cleanFallbackName, 'avatar': cleanFallbackAvatar};
    }

    try {
      final row = await SupabaseService.client
          .from('users')
          .select('display_name, username, avatar_url')
          .or('id.eq.$cacheKey,uid.eq.$cleanSender')
          .maybeSingle()
          .timeout(const Duration(seconds: 3));
      if (row != null) {
        final dName = (row['display_name'] ?? '').toString().trim();
        final uName = (row['username'] ?? '').toString().trim();
        final resolvedName = dName.isNotEmpty
            ? dName
            : (uName.isNotEmpty ? uName : 'Gamer');
        final resolvedAvatar = (row['avatar_url'] ?? '').toString().trim();
        final result = {'name': resolvedName, 'avatar': resolvedAvatar};
        _senderProfileCache[cacheKey] = result;
        return result;
      }
    } catch (_) {}

    return {
      'name': 'Gamer',
      'avatar': cleanFallbackAvatar,
    };
  }

  static String _formatIncomingChatPreview(ChatMessage parsed) {
    if (parsed.hasAudio) {
      return '🎤 Voice message';
    }
    final cleanText = parsed.message.trim();
    if (parsed.hasImage) {
      if (cleanText.isEmpty ||
          cleanText == '📷 Photo' ||
          cleanText.startsWith('http://') ||
          cleanText.startsWith('https://')) {
        return '📷 Photo';
      }
      return '📷 $cleanText';
    }
    if (cleanText.isEmpty) {
      return 'Sent you a message';
    }
    return cleanText.length > 140
        ? '${cleanText.substring(0, 137)}...'
        : cleanText;
  }

  Future<void> _handleRealtimeIncomingDirectMessage(
    Map<String, dynamic> rawRow, {
    required String currentUserId,
  }) async {
    try {
      final authUid =
          (SupabaseService.client.auth.currentUser?.id ?? '').trim();
      final gamerUid = (GamerAuthService().currentGamer?.uid ?? '').trim();
      final myAliasesLower = <String>{
        currentUserId.trim().toLowerCase(),
        SupabaseService.toUuid(currentUserId.trim()).toLowerCase(),
        if (authUid.isNotEmpty) authUid.toLowerCase(),
        if (authUid.isNotEmpty) SupabaseService.toUuid(authUid).toLowerCase(),
        if (gamerUid.isNotEmpty) gamerUid.toLowerCase(),
        if (gamerUid.isNotEmpty) SupabaseService.toUuid(gamerUid).toLowerCase(),
      }..removeWhere((s) => s.isEmpty);

      final rawReceiver = (rawRow['receiver_id'] ?? '').toString().trim();
      final rawSender = (rawRow['sender_id'] ?? '').toString().trim();
      if (rawReceiver.isEmpty || rawSender.isEmpty) return;

      final receiverLower = rawReceiver.toLowerCase();
      final receiverUuidLower =
          SupabaseService.toUuid(rawReceiver).toLowerCase();
      final senderLower = rawSender.toLowerCase();
      final senderUuidLower = SupabaseService.toUuid(rawSender).toLowerCase();

      // Must be addressed to the logged-in user
      final isForMe = myAliasesLower.contains(receiverLower) ||
          myAliasesLower.contains(receiverUuidLower);
      if (!isForMe) return;

      // Never notify the sender themselves
      final isFromMe = myAliasesLower.contains(senderLower) ||
          myAliasesLower.contains(senderUuidLower);
      if (isFromMe) return;

      final parsed = ChatMessage.fromMap(rawRow);
      // Silent group sync metadata rows must NEVER trigger alerts
      if (parsed.isSilentGroupSync ||
          parsed.message.trim() == '[[DM_GROUP_SYNC]]') {
        return;
      }

      // Immediately refresh unread Messages badge and list across Direct + Group chats
      unawaited(DirectMessageService().refreshUnreadCount(null, true));
      DirectMessageService.requestConversationsRefresh();

      final bool isGroup = parsed.isGroupMessage &&
          (parsed.groupId ?? '').trim().isNotEmpty;
      final String groupId = isGroup ? parsed.groupId!.trim() : '';

      // Suppress popup when the user is already inside this exact chat/group
      if (_isMessageForActiveOpenChat(
        senderId: rawSender,
        groupId: groupId,
      )) {
        return;
      }

      final preview = _formatIncomingChatPreview(parsed);
      final senderInfo = await _resolveSenderProfileQuick(
        rawSender,
        fallbackName: parsed.senderName,
        fallbackAvatar: parsed.senderAvatar,
      );
      final senderName = senderInfo['name'] ?? 'Gamer';
      final senderAvatar = senderInfo['avatar'] ?? '';

      String title;
      String body;
      String groupName = '';

      if (isGroup) {
        final groupService = DmGroupChatService();
        DmGroupChat? group = groupService.getCachedGroup(groupId);
        if (group == null) {
          final syncName =
              (parsed.groupSyncPayload?['name'] ?? '').toString().trim();
          if (syncName.isNotEmpty) {
            groupName = syncName;
          } else {
            try {
              final allGroups = await groupService
                  .fetchAllGroupsForUser(currentUserId)
                  .timeout(const Duration(seconds: 3));
              for (final g in allGroups) {
                if (g.id == groupId) {
                  group = g;
                  break;
                }
              }
            } catch (_) {}
          }
        }
        if (group != null && group.name.trim().isNotEmpty) {
          groupName = group.name.trim();
        }
        if (groupName.isEmpty) {
          groupName = 'Group Chat';
        }
        title = groupName;
        body = parsed.isSystemMessage ? preview : '$senderName: $preview';
      } else {
        title = senderName;
        body = preview;
      }

      // Deduplicate against foreground FCM and group fan-out rows
      if (_shouldSuppressDuplicateChatAlert(
        messageId: parsed.id,
        groupMessageId: parsed.groupMessageId,
        senderId: rawSender,
        groupId: groupId,
        preview: body,
      )) {
        return;
      }

      final notif = InAppNotification(
        id: parsed.id.isNotEmpty
            ? 'chat_${parsed.id}'
            : 'chat_${DateTime.now().millisecondsSinceEpoch}',
        userId: currentUserId,
        senderId: rawSender,
        senderName: senderName,
        senderAvatar: senderAvatar.isNotEmpty ? senderAvatar : null,
        type: isGroup ? 'group_message' : 'direct_message',
        title: title,
        body: body,
        isRead: false,
        createdAt: DateTime.now(),
        data: {
          'type': isGroup ? 'group_message' : 'direct_message',
          'sender_id': SupabaseService.toUuid(rawSender),
          'sender_name': senderName,
          if (senderAvatar.isNotEmpty) 'sender_avatar': senderAvatar,
          if (parsed.id.isNotEmpty) 'message_id': parsed.id,
          if (isGroup) 'group_id': groupId,
          if (isGroup) 'group_name': groupName,
          if (isGroup &&
              parsed.groupMessageId != null &&
              parsed.groupMessageId!.isNotEmpty)
            'group_message_id': parsed.groupMessageId,
        },
      );

      await showInAppLocalNotification(notif);
    } catch (e) {
      debugPrint(
        '[NotificationService] _handleRealtimeIncomingDirectMessage error: $e',
      );
    }
  }

  /// Fresh exact unread count directly from database
  Future<int> refreshUnreadCount([String? userId]) async {
    final uid = (userId != null && userId.isNotEmpty)
        ? userId
        : (SupabaseService.client.auth.currentUser?.id ?? '');
    if (uid.isEmpty) {
      unreadCountNotifier.value = 0;
      return 0;
    }

    try {
      final userUuid = SupabaseService.toUuid(uid);
      dynamic res;
      try {
        res = await SupabaseService.client
            .from('notifications')
            .select()
            .eq('user_id', userUuid)
            .eq('is_read', false);
      } catch (_) {
        res = await SupabaseService.client
            .from('notifications')
            .select()
            .eq('user_id', uid)
            .eq('is_read', false);
      }

      if (res is List) {
        final deduped = deduplicateNotifications(
          res
              .whereType<Map>()
              .map((r) => InAppNotification.fromMap(Map<String, dynamic>.from(r)))
              .toList(),
        );
        unreadCountNotifier.value = deduped.length;
        return deduped.length;
      }
      return unreadCountNotifier.value;
    } catch (e) {
      debugPrint('[NotificationService] refreshUnreadCount error: $e');
      return unreadCountNotifier.value;
    }
  }

  Future<void> showLiveStreamStartedLocalAlert({
    required String streamId,
    required String roomName,
    required String hostId,
    required String hostName,
    required String hostAvatar,
    required String title,
    required String gameName,
  }) async {
    final cleanStreamId = streamId.trim();
    if (cleanStreamId.isEmpty) return;
    final currentUid = (SupabaseService.client.auth.currentUser?.id ??
            GamerAuthService().currentUid ??
            '')
        .trim();
    if (currentUid.isNotEmpty) {
      final currentUuid = SupabaseService.toUuid(currentUid).toLowerCase();
      final cleanHostUuid =
          hostId.trim().isNotEmpty ? SupabaseService.toUuid(hostId.trim()).toLowerCase() : '';
      if (currentUuid == cleanHostUuid ||
          currentUid.toLowerCase() == hostId.trim().toLowerCase()) {
        return;
      }
    }
    if (_shownLiveStreamAlertIds.contains(cleanStreamId)) {
      return;
    }

    final notifTitle = '🔴 $hostName is LIVE now!';
    final notifBody = '$title • Tap to watch $gameName live stream!';
    final notif = InAppNotification(
      id: 'live_$cleanStreamId',
      userId: currentUid,
      senderId: hostId,
      senderName: hostName,
      senderAvatar: hostAvatar,
      type: 'live_stream_started',
      title: notifTitle,
      body: notifBody,
      isRead: false,
      createdAt: DateTime.now(),
      data: {
        'type': 'live_stream_started',
        'stream_id': cleanStreamId,
        'room_name': roomName,
        'host_id': hostId,
        'host_name': hostName,
        'host_avatar': hostAvatar,
        'title': title,
        'game_name': gameName,
      },
    );
    await showInAppLocalNotification(notif);
  }

  Future<void> showInAppLocalNotification(InAppNotification notif) async {
    try {
      final lowerType = notif.type.trim().toLowerCase();
      final isLiveNotif = lowerType == 'live_stream_started' ||
          lowerType.startsWith('live_stream') ||
          (notif.data != null &&
              (notif.data!.containsKey('stream_id') ||
                  notif.data!.containsKey('streamId')));
      if (isLiveNotif) {
        final streamId = (notif.data?['stream_id'] ??
                notif.data?['streamId'] ??
                '')
            .toString()
            .trim();
        if (streamId.isNotEmpty && !_shownLiveStreamAlertIds.add(streamId)) {
          return;
        }
      }

      final isChatNotif = _isChatNotificationType(lowerType, notif.data);
      final String chatSenderId = (notif.senderId ??
              notif.data?['sender_id'] ??
              notif.data?['senderId'] ??
              '')
          .toString()
          .trim();
      final String chatGroupId =
          (notif.data?['group_id'] ?? notif.data?['groupId'] ?? '')
              .toString()
              .trim();
      final bool isReactionNotif = lowerType == 'message_reaction' ||
          lowerType == 'group_message_reaction' ||
          notif.data?['is_reaction'] == true ||
          notif.data?['is_reaction']?.toString() == 'true';
      final bool isGroupChatNotif = lowerType == 'group_message' ||
          lowerType == 'group_message_reaction' ||
          chatGroupId.isNotEmpty;

      if (isChatNotif) {
        if (notif.body.trim() == '[[DM_GROUP_SYNC]]' ||
            notif.body.contains('[[DM_GROUP_SYNC]]')) {
          return;
        }
        if (_isMessageForActiveOpenChat(
          senderId: chatSenderId,
          groupId: chatGroupId,
        )) {
          return;
        }
      }

      final isNewsNotif = lowerType == 'news' ||
          (notif.data != null && notif.data!.containsKey('newsId'));

      // Never show generic fallback news reminders (never apply news text filter to chat messages)
      if (!isChatNotif && _isGenericOrFallbackNewsText(notif.body)) {
        return;
      }

      if (isNewsNotif) {
        if (!await _canFireGamingNewsAlert()) {
          return;
        }
        await _recordGamingNewsAlertFired();
      }

      // 1. Trigger physical device haptic vibration
      try {
        HapticFeedback.vibrate();
        Future.delayed(const Duration(milliseconds: 220), () {
          HapticFeedback.heavyImpact();
        });
      } catch (_) {}

      final payloadData = <String, dynamic>{
        'id': notif.id,
        'type': notif.type,
        'title': notif.title,
        'body': notif.body,
        if (notif.senderId != null && notif.senderId!.isNotEmpty)
          'sender_id': notif.senderId,
        if (notif.senderName != null && notif.senderName!.isNotEmpty)
          'sender_name': notif.senderName,
        if (notif.senderAvatar != null && notif.senderAvatar!.isNotEmpty)
          'sender_avatar': notif.senderAvatar,
        if (notif.data != null) ...notif.data!,
        'click_action': 'FLUTTER_NOTIFICATION_CLICK',
      };

      final AndroidNotificationChannel targetChannel =
          isChatNotif ? _chatAndroidChannel : _androidChannel;

      final String? chatTrayTag = (isChatNotif && !isReactionNotif)
          ? chatNotificationTagFor(senderId: chatSenderId, groupId: chatGroupId)
          : null;

      final androidDetails = AndroidNotificationDetails(
        targetChannel.id,
        targetChannel.name,
        channelDescription: targetChannel.description,
        importance: Importance.max,
        priority: Priority.max,
        playSound: true,
        enableVibration: true,
        vibrationPattern: isChatNotif
            ? Int64List.fromList([0, 250, 120, 250])
            : Int64List.fromList([0, 500, 250, 500]),
        icon: '@mipmap/ic_launcher',
        color: isChatNotif ? const Color(0xFF00E5FF) : const Color(0xFF00FF88),
        category: AndroidNotificationCategory.message,
        visibility: NotificationVisibility.public,
        autoCancel: true,
        tag: chatTrayTag,
        groupKey:
            isChatNotif ? 'com.gameskhabar.gamers_id.CHAT_MESSAGES' : null,
        ticker: '${notif.title}: ${notif.body}',
        styleInformation: BigTextStyleInformation(
          notif.body,
          contentTitle: notif.title,
          summaryText: isChatNotif
              ? (isReactionNotif
                  ? (isGroupChatNotif ? 'Group Reaction' : 'Message Reaction')
                  : (isGroupChatNotif ? 'Group Chat' : 'Direct Message'))
              : notif.categoryTag,
        ),
      );

      const iosDetails = DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      );

      // Reaction alerts intentionally use a unique notification ID so Android
      // displays a separate new notification instead of overwriting the SMS alert.
      final notifId = isNewsNotif
          ? _kGamingNewsNotificationId
          : (isReactionNotif
              ? 600000 +
                  ((DateTime.now().millisecondsSinceEpoch ^
                          notif.id.hashCode)
                      .abs() %
                      300000)
              : (isChatNotif
                  ? chatNotificationIdFor(
                      senderId: chatSenderId,
                      groupId: chatGroupId,
                    )
                  : DateTime.now().millisecondsSinceEpoch.remainder(100000)));
      await _localNotifications.show(
        notifId,
        notif.title,
        notif.body,
        NotificationDetails(android: androidDetails, iOS: iosDetails),
        payload: jsonEncode(payloadData),
      );

      // 2. Tappable WhatsApp-style in-app floating popup banner when app is in foreground
      final context = navigatorKey.currentContext;
      if (context != null && context.mounted) {
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger != null) {
          final accentColor =
              isChatNotif ? const Color(0xFF00E5FF) : const Color(0xFF00FF88);
          final bannerIcon = isChatNotif
              ? (isGroupChatNotif
                  ? Icons.groups_rounded
                  : Icons.chat_bubble_rounded)
              : Icons.notifications_active;
          messenger.hideCurrentSnackBar();
          messenger.showSnackBar(
            SnackBar(
              behavior: SnackBarBehavior.floating,
              backgroundColor: const Color(0xFF1E293B),
              elevation: 10,
              margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
              padding: EdgeInsets.zero,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: accentColor, width: 1.5),
              ),
              duration: const Duration(seconds: 4),
              content: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () {
                    messenger.hideCurrentSnackBar();
                    _queueOrHandleMessageTap(payloadData);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(9),
                          decoration: BoxDecoration(
                            color: accentColor.withOpacity(0.18),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            bannerIcon,
                            color: accentColor,
                            size: 21,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                notif.title,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                notif.body,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12.5,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        if (isChatNotif) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: accentColor.withOpacity(0.2),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              'Open',
                              style: TextStyle(
                                color: accentColor,
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('showInAppLocalNotification error: $e');
    }
  }

  /// Mark single notification as read & decrement count immediately
  Future<void> markAsRead(String notificationId) async {
    if (notificationId.isEmpty) return;
    try {
      final List<String> idsToMark = <String>[
        notificationId,
        ...(_collapsedDuplicateIdsByPrimaryId[notificationId] ?? const <String>[]),
      ];
      final nowIso = DateTime.now().toUtc().toIso8601String();
      for (final targetId in idsToMark) {
        try {
          await SupabaseService.client.from('notifications').update({
            'is_read': true,
            'is_seen': true,
            'read_at': nowIso,
          }).eq('id', targetId);
        } catch (e) {
          try {
            await SupabaseService.client.from('notifications').update({
              'is_read': true,
              'is_seen': true,
              'read_at': nowIso,
            }).eq('id', SupabaseService.toUuid(targetId));
          } catch (_) {}
        }
      }

      if (unreadCountNotifier.value > 0) {
        unreadCountNotifier.value--;
      }

      await refreshUnreadCount();
    } catch (e) {
      debugPrint('Error marking notification read: $e');
    }
  }

  /// Mark all notifications as read for user
  Future<void> markAllAsRead([String? userId]) async {
    final uid = (userId != null && userId.isNotEmpty)
        ? userId
        : (SupabaseService.client.auth.currentUser?.id ?? '');
    if (uid.isEmpty) return;
    try {
      final userUuid = SupabaseService.toUuid(uid);
      final nowIso = DateTime.now().toUtc().toIso8601String();
      try {
        await SupabaseService.client.from('notifications').update({
          'is_read': true,
          'is_seen': true,
          'read_at': nowIso,
        }).eq('user_id', userUuid);
      } catch (_) {
        try {
          await SupabaseService.client.from('notifications').update({
            'is_read': true,
            'is_seen': true,
            'read_at': nowIso,
          }).eq('user_id', uid);
        } catch (_) {}
      }

      unreadCountNotifier.value = 0;
    } catch (e) {
      debugPrint('Error marking all notifications read: $e');
    }
  }

  Future<void> deleteNotification(String notificationId) async {
    if (notificationId.isEmpty) return;
    try {
      final List<String> idsToDelete = <String>[
        notificationId,
        ...(_collapsedDuplicateIdsByPrimaryId.remove(notificationId) ?? const <String>[]),
      ];
      for (final targetId in idsToDelete) {
        try {
          await SupabaseService.client.from('notifications').delete().eq('id', targetId);
        } catch (_) {}
      }
      await refreshUnreadCount();
    } catch (e) {
      debugPrint('Error deleting notification: $e');
    }
  }

  Future<void> clearAll(String userId) async {
    if (userId.isEmpty) return;
    try {
      try {
        await SupabaseService.client
            .from('notifications')
            .delete()
            .eq('user_id', userId);
      } catch (_) {}

      final userUuid = SupabaseService.toUuid(userId);
      if (userUuid.toLowerCase() != userId.toLowerCase()) {
        try {
          await SupabaseService.client
              .from('notifications')
              .delete()
              .eq('user_id', userUuid);
        } catch (_) {}
      }

      unreadCountNotifier.value = 0;
      _seenNotificationIds.clear();
    } catch (e) {
      debugPrint('Error clearing notifications: $e');
    }
  }

  Future<void> clearAllNotifications(String userId) async {
    await clearAll(userId);
  }

  Future<void> sendNotification({
    required String userId,
    String? senderId,
    String? senderName,
    String? senderAvatar,
    required String type,
    required String title,
    required String body,
    Map<String, dynamic>? data,
    String priority = 'normal',
  }) async {
    if (userId.isEmpty) return;
    final recipientUuid = SupabaseService.toUuid(userId);
    final String lowerRecipient = recipientUuid.toLowerCase();
    final String lowerType = type.trim().toLowerCase();
    final bool isRewardSent = _isRewardSentNotification(
      type: type,
      title: title,
      body: body,
    );
    final bool isRewardNotif = isRewardSent ||
        lowerType.startsWith('reward_claim_') ||
        lowerType == 'weekly_team_reward';

    final String claimCode = _extractClaimCode(title, body, data);
    final String gameUid = _extractGameUid(body, data);
    final String weekKey = (data?['week_key'] ?? '').toString().trim().toLowerCase();
    final String todayKey = _utcDayKey(DateTime.now());

    final String streamId =
        (data?['stream_id'] ?? data?['streamId'] ?? '').toString().trim();

    String? idempotencyKey;
    if (isRewardSent) {
      final String cycleOrDay = weekKey.isNotEmpty ? weekKey : todayKey;
      idempotencyKey =
          'reward_sent|$lowerRecipient|${gameUid.isNotEmpty ? gameUid : claimCode}|$cycleOrDay';
    } else if (isRewardNotif && claimCode.isNotEmpty) {
      idempotencyKey = 'reward_claim|$lowerRecipient|$lowerType|$claimCode';
    } else if (lowerType == 'weekly_team_reward') {
      idempotencyKey = 'weekly_team_reward|$lowerRecipient|${title.trim()}|$todayKey';
    } else if ((lowerType == 'live_stream_started' ||
            lowerType.startsWith('live_stream')) &&
        streamId.isNotEmpty) {
      idempotencyKey = 'live_stream|$lowerRecipient|$streamId';
    }

    if (idempotencyKey != null) {
      if (_inFlightNotificationKeys.contains(idempotencyKey) ||
          _recentRewardNotificationKeys.contains(idempotencyKey)) {
        return;
      }
      _inFlightNotificationKeys.add(idempotencyKey);
    }

    try {
      if (isRewardNotif) {
        try {
          final existingRows = await SupabaseService.client
              .from('notifications')
              .select('id, type, title, body, created_at')
              .eq('user_id', recipientUuid)
              .order('created_at', ascending: false)
              .limit(25);
          for (final raw in existingRows) {
            final row = Map<String, dynamic>.from(raw);
            final String rType = (row['type'] ?? '').toString().trim().toLowerCase();
            final String rTitle = (row['title'] ?? '').toString().trim();
            final String rBody = (row['body'] ?? '').toString().trim();
            final DateTime rCreated = DateTime.tryParse(
                  (row['created_at'] ?? '').toString(),
                ) ??
                DateTime.now();
            final String rDayKey = _utcDayKey(rCreated);

            if (claimCode.isNotEmpty) {
              final String rClaimCode = _extractClaimCode(rTitle, rBody, null);
              if (rClaimCode == claimCode && rType == lowerType) {
                if (idempotencyKey != null) {
                  _recentRewardNotificationKeys.add(idempotencyKey);
                }
                return;
              }
            }

            if (isRewardSent &&
                _isRewardSentNotification(type: rType, title: rTitle, body: rBody)) {
              final String rGameUid = _extractGameUid(rBody, null);
              final bool sameUid =
                  gameUid.isEmpty || rGameUid.isEmpty || rGameUid == gameUid;
              if (sameUid && rDayKey == todayKey) {
                if (idempotencyKey != null) {
                  _recentRewardNotificationKeys.add(idempotencyKey);
                }
                return;
              }
            }
          }
        } catch (_) {}
      }

      final now = DateTime.now().toIso8601String();
      final String preAssignedNotifId = const Uuid().v4();

      final Map<String, dynamic> payload = {
        'id': preAssignedNotifId,
        'user_id': recipientUuid,
        'type': type,
        'title': title,
        'body': body,
        'is_read': false,
        'priority': priority,
        'created_at': now,
      };

      if (senderId != null && senderId.isNotEmpty && senderId != 'admin' && senderId != 'system') {
        payload['sender_id'] = SupabaseService.toUuid(senderId);
      }
      if (senderName != null && senderName.isNotEmpty) {
        payload['sender_name'] = senderName;
      }
      if (senderAvatar != null && senderAvatar.isNotEmpty) {
        payload['sender_avatar'] = senderAvatar;
      }
      if (data != null && data.isNotEmpty) {
        payload['data'] = data;
      }

      Map<String, dynamic>? insertedRow;
      try {
        final res = await SupabaseService.client
            .from('notifications')
            .insert(payload)
            .select()
            .maybeSingle();
        if (res != null) {
          insertedRow = Map<String, dynamic>.from(res);
        }
      } catch (_) {
        await SupabaseService.client.from('notifications').insert(payload);
      }

      if (idempotencyKey != null) {
        _recentRewardNotificationKeys.add(idempotencyKey);
      }

      // Trigger background FCM Push Notification via Supabase Edge Function
      // (Works alongside the Postgres AFTER INSERT webhook trigger with aligned `id` dedup)
      final Map<String, dynamic> pushRecord = insertedRow ?? payload;
      unawaited(_triggerEdgePushNotification(pushRecord));
    } catch (e) {
      debugPrint('NotificationService sendNotification error: $e');
    } finally {
      if (idempotencyKey != null) {
        _inFlightNotificationKeys.remove(idempotencyKey);
      }
    }
  }

  /// Resolves a valid, non-expired Supabase Auth user JWT (refreshing proactively
  /// when missing, expired, within 90s of expiry, or after a 401/403 response).
  Future<String> _resolveFreshPushJwt({bool forceRefresh = false}) async {
    var session = SupabaseService.client.auth.currentSession;
    bool needsRefresh = forceRefresh || session == null || session.isExpired;
    if (!needsRefresh) {
      final expiresAtSec = session.expiresAt;
      if (expiresAtSec != null) {
        final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        if (expiresAtSec - nowSec <= 90) {
          needsRefresh = true;
        }
      }
    }
    if (needsRefresh) {
      try {
        final refreshed = await SupabaseService.client.auth
            .refreshSession()
            .timeout(const Duration(seconds: 6));
        if (refreshed.session != null &&
            refreshed.session!.accessToken.trim().isNotEmpty) {
          session = refreshed.session;
        }
      } catch (e) {
        debugPrint('[NotificationService] refreshSession before push note: $e');
      }
    }
    return session?.accessToken.trim() ?? '';
  }

  /// Invokes the `send-push-notification` Supabase Edge Function with a valid
  /// authenticated user JWT (never substituting `supabaseAnonKey` into
  /// `Authorization: Bearer`), automatically refreshing the session once on
  /// 401/403 and falling back to direct HTTPS with a single refresh retry if
  /// not already refreshed.
  Future<void> _invokePushEdgeFunction(Map<String, dynamic> bodyPayload) async {
    bool isValidBearerJwt(String token) {
      final t = token.trim();
      return t.isNotEmpty && !t.startsWith('sb_publishable_');
    }

    String accessToken = await _resolveFreshPushJwt();
    bool refreshedAfterAuthFailure = false;

    if (!isValidBearerJwt(accessToken)) {
      refreshedAfterAuthFailure = true;
      accessToken = await _resolveFreshPushJwt(forceRefresh: true);
    }

    if (!isValidBearerJwt(accessToken)) {
      debugPrint(
        '[NotificationService] Skipping send-push-notification: no authenticated user JWT available',
      );
      return;
    }

    Map<String, String> buildInvokeHeaders(String token) => {
          'apikey': SupabaseService.supabaseAnonKey,
          'Authorization': 'Bearer $token',
        };

    // 1. Primary path: Supabase SDK functions.invoke (retry once after forced JWT refresh on 401/403)
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final response = await SupabaseService.client.functions
            .invoke(
              'send-push-notification',
              body: bodyPayload,
              headers: buildInvokeHeaders(accessToken),
            )
            .timeout(const Duration(seconds: 12));
        if (response.status >= 200 && response.status < 300) {
          debugPrint(
            '[NotificationService] send-push-notification OK (${response.status}): ${response.data}',
          );
          return;
        }
        debugPrint(
          '[NotificationService] send-push-notification non-2xx (${response.status}): ${response.data}',
        );
        if ((response.status == 401 || response.status == 403) &&
            !refreshedAfterAuthFailure) {
          refreshedAfterAuthFailure = true;
          final refreshedToken = await _resolveFreshPushJwt(forceRefresh: true);
          if (isValidBearerJwt(refreshedToken)) {
            accessToken = refreshedToken;
            continue;
          }
        }
        break;
      } catch (e) {
        final bool isAuthError = (e is FunctionException &&
                (e.status == 401 || e.status == 403)) ||
            e.toString().contains('401') ||
            e.toString().toLowerCase().contains('invalid jwt');
        if (isAuthError && !refreshedAfterAuthFailure) {
          refreshedAfterAuthFailure = true;
          debugPrint(
            '[NotificationService] send-push-notification auth error, refreshing session JWT: $e',
          );
          final refreshedToken = await _resolveFreshPushJwt(forceRefresh: true);
          if (isValidBearerJwt(refreshedToken)) {
            accessToken = refreshedToken;
            continue;
          }
        }
        debugPrint(
          '[NotificationService] functions.invoke send-push-notification failed, trying direct HTTPS fallback: $e',
        );
        break;
      }
    }

    // 2. Direct HTTPS fallback using ONLY a valid authenticated user JWT
    //    (never substituting `supabaseAnonKey`), with a single 401/403 refresh
    //    retry if a refresh has not already been attempted.
    final endpoint = Uri.parse(
      '${SupabaseService.supabaseUrl}/functions/v1/send-push-notification',
    );
    final encodedBody = jsonEncode(bodyPayload);
    try {
      if (!isValidBearerJwt(accessToken)) {
        if (!refreshedAfterAuthFailure) {
          refreshedAfterAuthFailure = true;
          accessToken = await _resolveFreshPushJwt(forceRefresh: true);
        }
        if (!isValidBearerJwt(accessToken)) {
          debugPrint(
            '[NotificationService] Aborting Direct HTTPS send-push-notification: no valid user JWT',
          );
          return;
        }
      }
      var res = await http
          .post(
            endpoint,
            headers: {
              'apikey': SupabaseService.supabaseAnonKey,
              'Authorization': 'Bearer $accessToken',
              'Content-Type': 'application/json',
            },
            body: encodedBody,
          )
          .timeout(const Duration(seconds: 12));
      if ((res.statusCode == 401 || res.statusCode == 403) &&
          !refreshedAfterAuthFailure) {
        refreshedAfterAuthFailure = true;
        final refreshedToken = await _resolveFreshPushJwt(forceRefresh: true);
        if (isValidBearerJwt(refreshedToken)) {
          res = await http
              .post(
                endpoint,
                headers: {
                  'apikey': SupabaseService.supabaseAnonKey,
                  'Authorization': 'Bearer $refreshedToken',
                  'Content-Type': 'application/json',
                },
                body: encodedBody,
              )
              .timeout(const Duration(seconds: 12));
        }
      }
      debugPrint(
        '[NotificationService] Direct HTTPS send-push-notification status=${res.statusCode} body=${res.body}',
      );
    } catch (fallbackErr) {
      debugPrint(
        '[NotificationService] Direct HTTPS send-push-notification error: $fallbackErr',
      );
    }
  }

  /// Calls the `send-push-notification` Supabase Edge Function so background/terminated
  /// devices receive an instant FCM HTTP v1 push notification.
  Future<void> _triggerEdgePushNotification(Map<String, dynamic> record) async {
    final String rowId = (record['id'] ?? '').toString().trim();
    final String rowType = (record['type'] ?? '').toString().trim();
    await _invokePushEdgeFunction({
      'type': 'INSERT',
      if (rowType.isNotEmpty) 'notification_type': rowType,
      if (rowId.isNotEmpty) 'id': rowId,
      'table': 'notifications',
      'record': record,
    });
  }

  /// Sends a background FCM push notification when a Direct or Group chat/voice/image message is sent.
  Future<void> sendDirectMessagePushNotification({
    required String receiverId,
    required String senderId,
    required String senderName,
    String? senderAvatar,
    required String messagePreview,
    String? messageId,
    String? groupId,
    String? groupName,
    String? groupMessageId,
    bool isSystemMessage = false,
    List<String> recipientAliases = const <String>[],
  }) async {
    if (receiverId.trim().isEmpty ||
        senderId.trim().isEmpty ||
        receiverId.trim().toLowerCase() == senderId.trim().toLowerCase()) {
      return;
    }
    final recipientUuid = SupabaseService.toUuid(receiverId.trim());
    final cleanSenderUuid = SupabaseService.toUuid(senderId.trim());
    if (recipientUuid.toLowerCase() == cleanSenderUuid.toLowerCase()) {
      return;
    }

    // Strip any accidental embedded metadata and skip silent group sync rows
    final decoded = ChatMessage.decodeEmbeddedMetadata(messagePreview);
    final rawClean = (decoded['cleanMessage'] ?? messagePreview).toString().trim();
    if (rawClean == '[[DM_GROUP_SYNC]]' || rawClean.contains('[[DM_GROUP_SYNC]]')) {
      return;
    }

    bool isPlaceholderName(String value) {
      final s = value.trim();
      if (s.isEmpty) return true;
      final lower = s.toLowerCase();
      if (lower == 'gamer' ||
          lower == 'player' ||
          lower == 'user' ||
          lower == 'unknown' ||
          lower == 'null') {
        return true;
      }
      return RegExp(r'^(user|gamer)[_-]?[a-f0-9]{4,}$', caseSensitive: false)
          .hasMatch(s);
    }

    String cleanSenderName = senderName.trim();
    if (isPlaceholderName(cleanSenderName)) {
      final authMeta = SupabaseService.client.auth.currentUser?.userMetadata;
      final metaCandidates = [
        GamerAuthService().currentGamer?.displayName ?? '',
        GamerAuthService().currentGamer?.username ?? '',
        (authMeta?['display_name'] ?? '').toString(),
        (authMeta?['username'] ?? '').toString(),
        (authMeta?['full_name'] ?? '').toString(),
        (authMeta?['name'] ?? '').toString(),
      ];
      cleanSenderName = '';
      for (final c in metaCandidates) {
        if (!isPlaceholderName(c)) {
          cleanSenderName = c.trim();
          break;
        }
      }
      if (cleanSenderName.isEmpty) {
        try {
          final prof = await SupabaseService.client
              .from('profiles')
              .select('display_name, username, full_name')
              .eq('id', cleanSenderUuid)
              .maybeSingle()
              .timeout(const Duration(seconds: 4));
          if (prof != null) {
            for (final candidate in [
              prof['display_name'],
              prof['username'],
              prof['full_name'],
            ]) {
              final s = (candidate ?? '').toString().trim();
              if (!isPlaceholderName(s)) {
                cleanSenderName = s;
                break;
              }
            }
          }
        } catch (_) {}
      }
      if (cleanSenderName.isEmpty) {
        cleanSenderName = 'Gamer';
      }
    }
    final cleanPreview = rawClean.isNotEmpty ? rawClean : 'Sent you a message';
    final cleanGroupId = (groupId ?? '').trim();
    final bool isGroup = cleanGroupId.isNotEmpty;
    final cleanGroupName = (groupName ?? '').trim().isNotEmpty
        ? groupName!.trim()
        : 'Group Chat';

    final String notifType = isGroup ? 'group_message' : 'direct_message';
    final String notifTitle = isGroup ? cleanGroupName : cleanSenderName;
    final String notifBody = isGroup
        ? (isSystemMessage ? cleanPreview : '$cleanSenderName: $cleanPreview')
        : cleanPreview;
    final String recordId = (messageId != null && messageId.trim().isNotEmpty)
        ? messageId.trim()
        : (isGroup && groupMessageId != null && groupMessageId.trim().isNotEmpty
            ? '${groupMessageId.trim()}_$recipientUuid'
            : 'dm_${DateTime.now().millisecondsSinceEpoch}');

    final List<String> allRecipientAliases = <String>{
      receiverId.trim(),
      recipientUuid,
      ...recipientAliases.map((e) => e.trim()),
    }.where((e) => e.isNotEmpty).toList();

    final Map<String, dynamic> chatData = {
      'type': notifType,
      'sender_id': cleanSenderUuid,
      'receiver_id': recipientUuid,
      'sender_name': cleanSenderName,
      if (senderAvatar != null && senderAvatar.isNotEmpty)
        'sender_avatar': senderAvatar,
      'message_id': recordId,
      if (isGroup) 'group_id': cleanGroupId,
      if (isGroup) 'group_name': cleanGroupName,
      if (isGroup && groupMessageId != null && groupMessageId.trim().isNotEmpty)
        'group_message_id': groupMessageId.trim(),
    };

    final Map<String, dynamic> recordPayload = {
      'id': recordId,
      'message_id': recordId,
      'user_id': recipientUuid,
      'receiver_id': recipientUuid,
      'recipient_aliases': allRecipientAliases,
      'sender_id': cleanSenderUuid,
      'sender_name': cleanSenderName,
      if (senderAvatar != null && senderAvatar.isNotEmpty)
        'sender_avatar': senderAvatar,
      'type': notifType,
      'title': notifTitle,
      'body': notifBody,
      'message': notifBody,
      if (isGroup) 'group_id': cleanGroupId,
      if (isGroup) 'group_name': cleanGroupName,
      if (isGroup && groupMessageId != null && groupMessageId.trim().isNotEmpty)
        'group_message_id': groupMessageId.trim(),
      'data': chatData,
    };

    // Include BOTH top-level fields and `record` (with `type`, `event`, `message`,
    // `body`, `message_id`, and `group_*`) so every revision of `send-push-notification`
    // resolves recipient tokens, sender display name, and notification content cleanly.
    await _invokePushEdgeFunction({
      'type': notifType,
      'event': 'INSERT',
      'notification_type': notifType,
      'table': 'direct_messages',
      'id': recordId,
      'message_id': recordId,
      'user_id': recipientUuid,
      'receiver_id': recipientUuid,
      'recipient_aliases': allRecipientAliases,
      'sender_id': cleanSenderUuid,
      'sender_name': cleanSenderName,
      if (senderAvatar != null && senderAvatar.isNotEmpty)
        'sender_avatar': senderAvatar,
      'title': notifTitle,
      'body': notifBody,
      'message': notifBody,
      if (isGroup) 'group_id': cleanGroupId,
      if (isGroup) 'group_name': cleanGroupName,
      if (isGroup && groupMessageId != null && groupMessageId.trim().isNotEmpty)
        'group_message_id': groupMessageId.trim(),
      'data': chatData,
      'record': recordPayload,
    });
  }

  /// Convenience wrapper for sending WhatsApp-style Group chat push notifications.
  Future<void> sendGroupMessagePushNotification({
    required String receiverId,
    required String senderId,
    required String senderName,
    String? senderAvatar,
    required String groupId,
    required String groupName,
    required String messagePreview,
    String? messageId,
    String? groupMessageId,
    bool isSystemMessage = false,
    List<String> recipientAliases = const <String>[],
  }) {
    return sendDirectMessagePushNotification(
      receiverId: receiverId,
      senderId: senderId,
      senderName: senderName,
      senderAvatar: senderAvatar,
      messagePreview: messagePreview,
      messageId: messageId,
      groupId: groupId,
      groupName: groupName,
      groupMessageId: groupMessageId,
      isSystemMessage: isSystemMessage,
      recipientAliases: recipientAliases,
    );
  }

  /// Sends a separate new notification when someone reacts to a DM or group
  /// message, matching normal SMS notification behavior without overwriting
  /// the existing message notification in the system tray.
  Future<void> sendMessageReactionNotification({
    required String receiverId,
    required String reactorId,
    required String reactorName,
    String? reactorAvatar,
    required String emoji,
    required String messagePreview,
    String? messageId,
    String? groupId,
    String? groupName,
  }) async {
    final cleanReceiver = receiverId.trim();
    final cleanReactor = reactorId.trim();
    final cleanEmoji = emoji.trim();
    if (cleanReceiver.isEmpty || cleanReactor.isEmpty || cleanEmoji.isEmpty) {
      return;
    }

    final receiverUuid = SupabaseService.toUuid(cleanReceiver);
    final reactorUuid = SupabaseService.toUuid(cleanReactor);
    if (receiverUuid.toLowerCase() == reactorUuid.toLowerCase()) return;

    final cleanGroupId = (groupId ?? '').trim();
    final isGroup = cleanGroupId.isNotEmpty;
    final cleanGroupName = (groupName ?? '').trim().isNotEmpty
        ? groupName!.trim()
        : 'Group Chat';
    final cleanReactorName = reactorName.trim().isNotEmpty
        ? reactorName.trim()
        : 'Gamer';

    final String cleanPreview = messagePreview.trim();
    final String bodyText = isGroup
        ? '$cleanReactorName reacted $cleanEmoji to $cleanPreview'
        : 'Reacted $cleanEmoji to $cleanPreview';
    final String titleText = isGroup ? cleanGroupName : cleanReactorName;
    final String reactionRecordId =
        'react_${(messageId ?? 'msg').trim()}_${DateTime.now().millisecondsSinceEpoch}';

    await sendNotification(
      userId: cleanReceiver,
      senderId: cleanReactor,
      senderName: cleanReactorName,
      senderAvatar: reactorAvatar,
      type: isGroup ? 'group_message_reaction' : 'message_reaction',
      title: titleText,
      body: bodyText,
      priority: 'high',
      data: {
        'is_reaction': true,
        'reaction_emoji': cleanEmoji,
        'reaction_id': reactionRecordId,
        if (messageId != null && messageId.trim().isNotEmpty)
          'message_id': messageId.trim(),
        'sender_id': reactorUuid,
        'sender_name': cleanReactorName,
        if (reactorAvatar != null && reactorAvatar.trim().isNotEmpty)
          'sender_avatar': reactorAvatar.trim(),
        'receiver_id': receiverUuid,
        if (isGroup) 'group_id': cleanGroupId,
        if (isGroup) 'group_name': cleanGroupName,
      },
    );
  }

  Future<void> sendSquadJoinNotification({
    required String targetUserId,
    required String squadMemberId,
    required String squadMemberName,
    String? squadMemberAvatar,
  }) async {
    await sendNotification(
      userId: targetUserId,
      senderId: squadMemberId,
      senderName: squadMemberName,
      senderAvatar: squadMemberAvatar,
      type: 'follow',
      title: 'notif_new_follower_title'.tr(),
      body: 'notif_new_follower_body'.tr(args: [squadMemberName]),
      data: {'follower_id': squadMemberId},
    );
  }

  Future<void> sendFollowNotification({
    required String targetUserId,
    required String followerId,
    required String followerName,
    String? followerAvatar,
  }) =>
      sendSquadJoinNotification(
        targetUserId: targetUserId,
        squadMemberId: followerId,
        squadMemberName: followerName,
        squadMemberAvatar: followerAvatar,
      );

  Future<void> sendLikeNotification({
    required String targetUserId,
    required String likerId,
    required String likerName,
    required String postId,
    String? postTitle,
    String? likerAvatar,
  }) async {
    final titleSuffix = (postTitle != null && postTitle.isNotEmpty) ? ' "$postTitle"' : '';
    await sendNotification(
      userId: targetUserId,
      senderId: likerId,
      senderName: likerName,
      senderAvatar: likerAvatar,
      type: 'post_like',
      title: 'notif_post_like_title'.tr(),
      body: 'notif_post_like_body'.tr(args: [likerName, titleSuffix]),
      data: {'post_id': postId},
    );
  }

  Future<void> sendCommentNotification({
    required String targetUserId,
    required String commenterId,
    required String commenterName,
    required String postId,
    required String commentText,
    String? commenterAvatar,
  }) async {
    final preview = commentText.length > 50 ? '${commentText.substring(0, 47)}...' : commentText;
    await sendNotification(
      userId: targetUserId,
      senderId: commenterId,
      senderName: commenterName,
      senderAvatar: commenterAvatar,
      type: 'post_comment',
      title: 'notif_comment_title'.tr(),
      body: 'notif_comment_body'.tr(args: [commenterName, preview]),
      data: {'post_id': postId, 'comment': commentText},
    );
  }

  Future<void> sendProofNotification({
    required String targetUserId,
    required String status,
    required String roomTitle,
    String? reason,
  }) async {
    String title;
    String body;
    String type;
    if (status == 'accepted') {
      type = 'proof_accepted';
      title = 'notif_proof_accepted_title'.tr();
      body = 'notif_proof_accepted_body'.tr(args: [roomTitle]);
    } else if (status == 'rejected') {
      type = 'proof_rejected';
      title = 'notif_proof_rejected_title'.tr();
      final reasonPart = (reason != null && reason.isNotEmpty) ? ': $reason' : '.';
      body = 'notif_proof_rejected_body'.tr(args: [roomTitle, reasonPart]);
    } else {
      type = 'proof_uploaded';
      title = 'notif_proof_uploaded_title'.tr();
      body = 'notif_proof_uploaded_body'.tr(args: [roomTitle]);
    }

    await sendNotification(
      userId: targetUserId,
      type: type,
      title: title,
      body: body,
      data: {'room_title': roomTitle, 'status': status, if (reason != null) 'reason': reason},
    );
  }

  Future<void> sendChallengeNotification({
    required String targetUserId,
    required String challengerId,
    required String challengerName,
    required String challengeId,
    String? gameName,
    String? status,
    String? challengerAvatar,
  }) async {
    String title;
    String body;
    String type;
    if (status == 'accepted') {
      type = 'challenge_accepted';
      title = 'notif_challenge_accepted_title'.tr();
      body = 'notif_challenge_accepted_body'.tr(args: [challengerName]);
    } else if (status == 'rejected') {
      type = 'challenge_rejected';
      title = 'notif_challenge_rejected_title'.tr();
      body = 'notif_challenge_rejected_body'.tr(args: [challengerName]);
    } else {
      type = 'challenge_received';
      title = _trOr('notif_challenge_received_title', 'New Match Challenge');
      body = _trOr(
        'notif_challenge_received_body',
        '$challengerName challenged you in ${gameName ?? 'Gaming'}',
        args: [challengerName, gameName ?? _trOr('notif_gaming_fallback', 'Gaming')],
      );
    }

    await sendNotification(
      userId: targetUserId,
      senderId: challengerId,
      senderName: challengerName,
      senderAvatar: challengerAvatar,
      type: type,
      title: title,
      body: body,
      data: {'challenge_id': challengeId, 'challengeId': challengeId, 'game_name': gameName},
      priority: 'high',
    );
  }

  Future<void> sendTeamNotification({
    required String targetUserId,
    required String teamId,
    required String teamName,
    required String type,
    String? senderId,
    String? senderName,
  }) async {
    final isApproval = type == 'team_join_approved';
    await sendNotification(
      userId: targetUserId,
      senderId: senderId,
      senderName: senderName,
      type: type,
      title: isApproval ? 'notif_team_approved_title'.tr() : 'notif_team_join_title'.tr(),
      body: isApproval
          ? 'notif_team_approved_body'.tr(args: [teamName])
          : 'notif_team_join_body'.tr(args: [senderName ?? 'notif_gamer'.tr(), teamName]),
      data: {'team_id': teamId, 'team_name': teamName},
    );
  }

  Future<void> sendCoinRewardNotification({
    required String targetUserId,
    required int amount,
    required String reason,
    String? type,
  }) async {
    await sendNotification(
      userId: targetUserId,
      type: type ?? 'coin_reward',
      title: 'notif_coins_earned_title'.tr(args: [amount.toString()]),
      body: reason,
      data: {'amount': amount},
    );
  }

  Future<void> sendStorePurchaseNotification({
    required String targetUserId,
    required String itemName,
    required int costCoins,
    required String category,
  }) async {
    await sendNotification(
      userId: targetUserId,
      type: 'store_purchase',
      title: 'notif_store_purchase_title'.tr(),
      body: 'notif_store_purchase_body'.tr(args: [itemName, costCoins.toString(), category]),
      data: {'item_name': itemName, 'cost': costCoins, 'category': category},
    );
  }

  Future<void> sendPerkExpiryReminderNotification({
    required String targetUserId,
    required String perkName,
    required int daysRemaining,
  }) async {
    await sendNotification(
      userId: targetUserId,
      type: 'perk_expiry',
      title: 'notif_perk_expiry_title'.tr(),
      body: 'notif_perk_expiry_body'.tr(args: [perkName, daysRemaining.toString()]),
      data: {'perk_name': perkName, 'days_remaining': daysRemaining},
    );
  }

  Future<void> sendTournamentNotification({
    required String targetUserId,
    required String roomId,
    required String roomTitle,
    required String updateMessage,
  }) async {
    await sendNotification(
      userId: targetUserId,
      type: 'tournament_update',
      title: 'notif_tournament_update_title'.tr(args: [roomTitle]),
      body: updateMessage,
      data: {'room_id': roomId, 'roomId': roomId},
    );
  }

  Future<void> sendAdminAnnouncement({
    required String title,
    required String body,
    Map<String, dynamic>? data,
  }) async {
    try {
      final userRows = await SupabaseService.client.from('users').select('id, uid').limit(200);
      for (final u in userRows) {
        final uid = (u['id'] ?? u['uid'])?.toString() ?? '';
        if (uid.isNotEmpty) {
          await sendNotification(
            userId: uid,
            type: 'admin_announcement',
            title: title,
            body: body,
            data: data,
            priority: 'high',
          );
        }
      }
    } catch (_) {}
  }

  /// Retrieves the device's FCM token and saves/refreshes it in Supabase
  /// (`user_fcm_tokens` table + `users.fcm_token` + `profiles.fcm_token`).
  Future<void> saveUserFcmToken({String? explicitUid, String? explicitToken}) async {
    try {
      final String rawUid = (explicitUid != null && explicitUid.trim().isNotEmpty)
          ? explicitUid.trim()
          : (SupabaseService.client.auth.currentUser?.id ??
              GamerAuthService().currentUid ??
              '');
      if (rawUid.isEmpty) return;

      final String userUuid = SupabaseService.toUuid(rawUid);
      String token = (explicitToken != null && explicitToken.trim().isNotEmpty)
          ? explicitToken.trim()
          : ((_pendingRefreshedFcmToken != null &&
                  _pendingRefreshedFcmToken!.trim().isNotEmpty)
              ? _pendingRefreshedFcmToken!.trim()
              : '');
      if (token.isEmpty) {
        try {
          token = ((await FirebaseMessaging.instance.getToken()) ?? '').trim();
        } catch (e) {
          debugPrint('[NotificationService] FirebaseMessaging.getToken error: $e');
        }
        if (token.isEmpty) {
          // One brief retry in case Firebase Messaging finishes initializing right after app start
          await Future.delayed(const Duration(seconds: 2));
          try {
            token = ((await FirebaseMessaging.instance.getToken()) ?? '').trim();
          } catch (_) {}
        }
      }
      if (token.isEmpty) return;

      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_kLastSavedFcmTokenPrefKey, token);
      } catch (_) {}

      final String nowIso = DateTime.now().toUtc().toIso8601String();
      final String platform = Platform.isIOS ? 'ios' : 'android';
      final Map<String, dynamic> tokenPayload = {
        'user_id': userUuid,
        'fcm_token': token,
        'platform': platform,
        'updated_at': nowIso,
      };

      // 1. Upsert into dedicated multi-device table `user_fcm_tokens`
      // Handles composite unique constraint (user_id,fcm_token), single (user_id), or (fcm_token)
      bool upserted = false;
      try {
        await SupabaseService.client.from('user_fcm_tokens').upsert(
          tokenPayload,
          onConflict: 'user_id,fcm_token',
        );
        upserted = true;
      } catch (e1) {
        try {
          await SupabaseService.client.from('user_fcm_tokens').upsert(
            tokenPayload,
            onConflict: 'user_id',
          );
          upserted = true;
        } catch (e2) {
          try {
            await SupabaseService.client.from('user_fcm_tokens').upsert(
              tokenPayload,
              onConflict: 'fcm_token',
            );
            upserted = true;
          } catch (e3) {
            try {
              await SupabaseService.client
                  .from('user_fcm_tokens')
                  .delete()
                  .eq('user_id', userUuid)
                  .eq('fcm_token', token);
              await SupabaseService.client
                  .from('user_fcm_tokens')
                  .insert(tokenPayload);
              upserted = true;
            } catch (e4) {
              debugPrint('[NotificationService] user_fcm_tokens save fallback info: $e4');
            }
          }
        }
      }
      if (upserted) {
        debugPrint('[NotificationService] Saved FCM token for user_id=$userUuid in public.user_fcm_tokens');
      }

      // 2. Also update `fcm_token` + `fcm_updated_at` on `users` table
      // Match both `id` and `uid` (including in the fallback when `fcm_updated_at`
      // is absent) so users whose `users.id` differs from `auth.uid()` always
      // have their FCM token stored on the row referenced by `direct_messages.receiver_id`.
      bool usersUpdated = false;
      final String usersOrFilter = userUuid.toLowerCase() == rawUid.toLowerCase()
          ? 'id.eq.$userUuid,uid.eq.$rawUid'
          : 'id.eq.$userUuid,uid.eq.$rawUid,uid.eq.$userUuid';
      try {
        await SupabaseService.client
            .from('users')
            .update({
              'fcm_token': token,
              'fcm_updated_at': nowIso,
              'updated_at': nowIso,
            })
            .or(usersOrFilter);
        usersUpdated = true;
      } catch (_) {
        try {
          await SupabaseService.client
              .from('users')
              .update({
                'fcm_token': token,
                'fcm_updated_at': nowIso,
              })
              .or(usersOrFilter);
          usersUpdated = true;
        } catch (_) {
          try {
            await SupabaseService.client
                .from('users')
                .update({'fcm_token': token})
                .or(usersOrFilter);
            usersUpdated = true;
          } catch (_) {
            try {
              await SupabaseService.client
                  .from('users')
                  .update({'fcm_token': token})
                  .eq('id', userUuid);
              usersUpdated = true;
            } catch (e) {
              debugPrint('[NotificationService] users.fcm_token update note: $e');
            }
          }
        }
      }

      // 3. Also update `fcm_token` + `fcm_updated_at` on `profiles` table
      // NOTE: `public.profiles` has `fcm_updated_at` (NOT `updated_at`), so using
      // `updated_at` previously threw PostgREST 400 and silently failed!
      bool profilesUpdated = false;
      try {
        await SupabaseService.client
            .from('profiles')
            .update({
              'fcm_token': token,
              'fcm_updated_at': nowIso,
            })
            .eq('id', userUuid);
        profilesUpdated = true;
      } catch (_) {
        try {
          await SupabaseService.client
              .from('profiles')
              .update({'fcm_token': token})
              .eq('id', userUuid);
          profilesUpdated = true;
        } catch (e) {
          debugPrint('[NotificationService] profiles.fcm_token update note: $e');
        }
      }

      if (upserted || usersUpdated || profilesUpdated) {
        _lastSavedFcmTokenAt = DateTime.now();
        if (_pendingRefreshedFcmToken == token) {
          _pendingRefreshedFcmToken = null;
        }
      }

      // Subscribe to general topic if gaming news alerts are enabled
      try {
        if (await isGamingNewsAlertsEnabled()) {
          await FirebaseMessaging.instance.subscribeToTopic(topicName);
        }
      } catch (_) {}
    } catch (e) {
      debugPrint('[NotificationService] saveUserFcmToken error: $e');
    }
  }

  /// Removes the current device's FCM token from Supabase on logout so
  /// logged-out accounts do not receive background notifications on this device.
  Future<void> clearUserFcmToken([String? explicitUid]) async {
    try {
      final String rawUid = (explicitUid != null && explicitUid.trim().isNotEmpty)
          ? explicitUid.trim()
          : (SupabaseService.client.auth.currentUser?.id ??
              GamerAuthService().currentUid ??
              '');

      String token = '';
      try {
        final prefs = await SharedPreferences.getInstance();
        token = (prefs.getString(_kLastSavedFcmTokenPrefKey) ?? '').trim();
        await prefs.remove(_kLastSavedFcmTokenPrefKey);
      } catch (_) {}

      if (token.isEmpty) {
        try {
          token = ((await FirebaseMessaging.instance.getToken()) ?? '').trim();
        } catch (_) {}
      }

      if (rawUid.isNotEmpty) {
        final String userUuid = SupabaseService.toUuid(rawUid);

        // 1. Delete from `user_fcm_tokens`
        try {
          if (token.isNotEmpty) {
            await SupabaseService.client
                .from('user_fcm_tokens')
                .delete()
                .eq('user_id', userUuid)
                .eq('fcm_token', token);
          } else {
            await SupabaseService.client
                .from('user_fcm_tokens')
                .delete()
                .eq('user_id', userUuid);
          }
        } catch (_) {}

        // 2. Null out `fcm_token` in `users` ONLY when it matches this device's
        //    token so multi-device users keep active tokens on other devices.
        if (token.isNotEmpty) {
          final String clearUsersOrFilter =
              userUuid.toLowerCase() == rawUid.toLowerCase()
                  ? 'id.eq.$userUuid,uid.eq.$rawUid'
                  : 'id.eq.$userUuid,uid.eq.$rawUid,uid.eq.$userUuid';
          try {
            await SupabaseService.client
                .from('users')
                .update({'fcm_token': null})
                .or(clearUsersOrFilter)
                .eq('fcm_token', token);
          } catch (_) {
            try {
              await SupabaseService.client
                  .from('users')
                  .update({'fcm_token': null})
                  .eq('id', userUuid)
                  .eq('fcm_token', token);
            } catch (_) {}
          }

          // 3. Null out `fcm_token` in `profiles` ONLY when it matches this device's token
          try {
            await SupabaseService.client
                .from('profiles')
                .update({'fcm_token': null})
                .eq('id', userUuid)
                .eq('fcm_token', token);
          } catch (_) {}
        }
      }
    } catch (e) {
      debugPrint('[NotificationService] clearUserFcmToken error: $e');
    }
  }

  StreamSubscription? _squadNotifSub;
  final Set<String> _seenSquadNotifIds = {};

  void _listenForSquadNotifications() {
    try {
      _squadAuthSub?.cancel();
      _squadAuthSub = SupabaseService.client.auth.onAuthStateChange.listen(
        (data) {
          final user = data.session?.user;
          if (user == null) {
            _squadNotifSub?.cancel();
            _squadNotifSub = null;
            _seenSquadNotifIds.clear();
            return;
          }
          saveUserFcmToken(explicitUid: user.id);

          _squadNotifSub?.cancel();
          bool isFirstSnapshot = true;
          try {
            _squadNotifSub = SupabaseService.client
                .from('notifications')
                .stream(primaryKey: ['id'])
                .eq('user_id', SupabaseService.toUuid(user.id))
                .order('created_at', ascending: false)
                .limit(10)
                .listen((rows) {
              if (isFirstSnapshot) {
                isFirstSnapshot = false;
                for (final map in rows) {
                  final id = map['id']?.toString() ?? '';
                  if (id.isNotEmpty) {
                    _seenSquadNotifIds.add(id);
                  }
                }
                return;
              }

              for (final map in rows) {
                final id = map['id']?.toString() ?? '';
                if (id.isNotEmpty && !_seenSquadNotifIds.add(id)) {
                  continue;
                }
                final type = map['type'] as String? ?? '';
                if (type.startsWith('squad_')) {
                  final title = map['title'] as String? ?? 'notif_squad_update_title'.tr();
                  final message = map['body'] as String? ?? map['message'] as String? ?? 'notif_squad_update_body'.tr();
                  final dataMap = map['data'] is Map ? Map<String, dynamic>.from(map['data'] as Map) : null;
                  final postId = (dataMap?['post_id'] ?? dataMap?['postId'] ?? map['post_id'] ?? map['postId'] ?? '').toString();
                  showSquadNotification(
                    title: title,
                    body: message,
                    postId: postId,
                    recipientUid: user.id,
                  );
                }
              }
            }, onError: (_) {});
          } catch (_) {}
        },
        onError: (e) {
          debugPrint('[NotificationService] squadAuthSub error: $e');
        },
      );
    } catch (_) {}
  }

  Future<void> showSquadNotification({
    required String title,
    required String body,
    required String postId,
    required String recipientUid,
  }) async {
    try {
      final currentUid = SupabaseService.client.auth.currentUser?.id;
      if (currentUid != null && currentUid != recipientUid) {
        return;
      }

      final payloadData = {
        'postId': postId,
        'title': title,
        'body': body,
        'type': 'squad_event',
        'click_action': 'FLUTTER_NOTIFICATION_CLICK',
      };

      final androidDetails = AndroidNotificationDetails(
        _androidChannel.id,
        _androidChannel.name,
        channelDescription: _androidChannel.description,
        importance: Importance.max,
        priority: Priority.high,
        playSound: true,
        enableVibration: true,
        icon: '@mipmap/ic_launcher',
        color: const Color(0xFF00FF88),
        styleInformation: BigTextStyleInformation(
          body,
          contentTitle: title,
          summaryText: 'Games Khabar • Squads',
        ),
      );

      const iosDetails = DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      );

      final notifId = DateTime.now().millisecondsSinceEpoch.remainder(100000);
      await _localNotifications.show(
        notifId,
        title,
        body,
        NotificationDetails(android: androidDetails, iOS: iosDetails),
        payload: jsonEncode(payloadData),
      );
    } catch (_) {}
  }

  void _listenForNewNewsDocuments() {
    _newsDocsSub?.cancel();
    bool isFirstSnapshot = true;
    try {
      _newsDocsSub = SupabaseService.client
          .from('posts')
          .stream(primaryKey: ['id'])
          .order('created_at', ascending: false)
          .limit(10)
          .listen((rows) async {
        // On initial snapshot (app launch / stream connect), mark all existing post IDs as seen
        // and never fire notifications for pre-existing articles.
        if (isFirstSnapshot) {
          isFirstSnapshot = false;
          bool addedAny = false;
          for (final data in rows) {
            final id = data['id']?.toString().trim() ?? '';
            if (id.isNotEmpty && _seenNewsDocumentIds.add(id)) {
              addedAny = true;
            }
          }
          if (addedAny) {
            await _persistSeenNewsIds();
          }
          return;
        }

        // Collect only genuinely unseen post IDs from this snapshot and immediately mark them seen
        final List<Map<String, dynamic>> unseenRows = [];
        bool addedAny = false;
        for (final data in rows) {
          final id = data['id']?.toString().trim() ?? '';
          if (id.isEmpty) continue;
          if (_seenNewsDocumentIds.add(id)) {
            addedAny = true;
            unseenRows.add(data);
          }
        }
        if (addedAny) {
          await _persistSeenNewsIds();
        }

        if (unseenRows.isEmpty || _isProcessingNewsAlert) {
          return;
        }

        if (!await _canFireGamingNewsAlert()) {
          return;
        }

        final now = DateTime.now();
        Map<String, dynamic>? candidateArticle;

        for (final data in unseenRows) {
          // Only trigger news notifications for genuine news articles, never for team rewards, reposts, or generic fallbacks
          final postType = (data['type'] ?? '').toString().toLowerCase();
          final isRepost = data['is_repost'] == true || data['repost_of_id'] != null;
          final rawTitle = (data['title'] ?? '').toString().trim();

          if (isRepost ||
              rawTitle.isEmpty ||
              postType == 'weekly_team_reward' ||
              _isGenericOrFallbackNewsText(rawTitle)) {
            continue;
          }

          // Require a recent created_at timestamp so old articles loaded on reconnect never trigger alerts
          final createdAtRaw = (data['created_at'] ?? data['createdAt'] ?? data['timestamp'])?.toString() ?? '';
          if (createdAtRaw.isNotEmpty) {
            final createdAt = DateTime.tryParse(createdAtRaw);
            if (createdAt != null && now.difference(createdAt.toLocal()).inMinutes.abs() > 20) {
              continue;
            }
          }

          candidateArticle = data;
          break; // At most ONE news alert per batch/cooldown window
        }

        if (candidateArticle == null) {
          return;
        }

        final rawTitle = (candidateArticle['title'] ?? '').toString().trim();
        final rawGame = (candidateArticle['gameName'] ?? candidateArticle['game_name'])?.toString().trim() ?? '';
        final rawCat = (candidateArticle['category'])?.toString().trim() ?? '';
        final gameName = (rawGame.isNotEmpty && !_isGenericOrFallbackNewsText(rawGame))
            ? rawGame
            : ((rawCat.isNotEmpty && !_isGenericOrFallbackNewsText(rawCat))
                ? rawCat
                : 'Gaming');
        final newsId = candidateArticle['id']?.toString().trim() ?? '';
        final imageUrl = (candidateArticle['imageUrl'] ?? candidateArticle['image_url'])?.toString();
        final category = (rawCat.isNotEmpty && !_isGenericOrFallbackNewsText(rawCat))
            ? rawCat
            : gameName;

        _isProcessingNewsAlert = true;
        try {
          await _showLocalNotification(
            title: _trOr('notif_new_news_title', '$gameName News', args: [gameName]),
            body: rawTitle,
            newsId: newsId,
            imageUrl: imageUrl,
            category: category,
          );
        } finally {
          _isProcessingNewsAlert = false;
        }
      }, onError: (_) {});
    } catch (_) {}
  }

  Future<void> _showLocalNotification({
    required String title,
    required String body,
    required String newsId,
    String? imageUrl,
    String? category,
  }) async {
    if (_isGenericOrFallbackNewsText(body)) {
      return;
    }
    if (!await _canFireGamingNewsAlert()) {
      return;
    }
    await _recordGamingNewsAlertFired();

    final cleanCat = (category != null &&
            category.trim().isNotEmpty &&
            !_isGenericOrFallbackNewsText(category))
        ? category.trim()
        : 'Gaming News';
    final payloadData = {
      'type': 'news',
      'newsId': newsId,
      'title': title,
      'body': body,
      'category': cleanCat,
      if (imageUrl != null && imageUrl.isNotEmpty) 'imageUrl': imageUrl,
      'click_action': 'FLUTTER_NOTIFICATION_CLICK',
    };

    final androidDetails = AndroidNotificationDetails(
      _androidChannel.id,
      _androidChannel.name,
      channelDescription: _androidChannel.description,
      importance: Importance.max,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
      icon: '@mipmap/ic_launcher',
      color: const Color(0xFF00FF88),
      onlyAlertOnce: true,
      styleInformation: BigTextStyleInformation(
        body,
        contentTitle: title,
        summaryText: cleanCat,
      ),
    );

    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    final notificationDetails = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    // Always reuse the single fixed notification ID so new alerts replace rather than stack
    await _localNotifications.show(
      _kGamingNewsNotificationId,
      title,
      body,
      notificationDetails,
      payload: jsonEncode(payloadData),
    );
  }

  Future<void> requestPermissions() async {
    try {
      final androidPlugin = _localNotifications.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin != null) {
        await androidPlugin.createNotificationChannel(_androidChannel);
        await androidPlugin.createNotificationChannel(_chatAndroidChannel);
        await androidPlugin.createNotificationChannel(_legacyAndroidChannel);
        await androidPlugin.requestNotificationsPermission();
      }
    } catch (_) {}

    try {
      await FirebaseMessaging.instance.requestPermission(
        alert: true,
        announcement: false,
        badge: true,
        carPlay: false,
        criticalAlert: false,
        provisional: false,
        sound: true,
      );
    } catch (e) {
      debugPrint('[NotificationService] FCM requestPermission error: $e');
    }

    // Re-sync FCM token right after permissions are resolved
    unawaited(ensureFcmTokenSynced(force: true));
  }

  Future<void> subscribeToAllNewsTopic() async {
    try {
      await FirebaseMessaging.instance.subscribeToTopic(topicName);
    } catch (_) {}
  }

  Future<void> _setupLocalNotifications() async {
    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosSettings = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );

    const initSettings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
    );

    await _localNotifications.initialize(
      initSettings,
      onDidReceiveNotificationResponse: (NotificationResponse response) {
        final rawPayload = response.payload;
        if (rawPayload != null && rawPayload.isNotEmpty) {
          try {
            final decoded = jsonDecode(rawPayload);
            if (decoded is Map) {
              _queueOrHandleMessageTap(Map<String, dynamic>.from(decoded));
              return;
            }
          } catch (_) {}
          _queueOrHandleMessageTap({'type': 'news', 'newsId': rawPayload});
        }
      },
    );

    // Check if app was cold-launched by tapping a local notification while terminated
    try {
      final launchDetails =
          await _localNotifications.getNotificationAppLaunchDetails();
      if (launchDetails != null && launchDetails.didNotificationLaunchApp) {
        final rawPayload = launchDetails.notificationResponse?.payload;
        if (rawPayload != null && rawPayload.isNotEmpty) {
          try {
            final decoded = jsonDecode(rawPayload);
            if (decoded is Map) {
              _queueOrHandleMessageTap(Map<String, dynamic>.from(decoded));
            }
          } catch (_) {
            _queueOrHandleMessageTap({'type': 'news', 'newsId': rawPayload});
          }
        }
      }
    } catch (e) {
      debugPrint('[NotificationService] getNotificationAppLaunchDetails error: $e');
    }

    try {
      final androidPlugin = _localNotifications.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin != null) {
        await androidPlugin.createNotificationChannel(_androidChannel);
        await androidPlugin.createNotificationChannel(_chatAndroidChannel);
        await androidPlugin.createNotificationChannel(_legacyAndroidChannel);
      }
    } catch (_) {}
  }

  void _handleMessageTap(Map<String, dynamic> data) {
    final navigator = navigatorKey.currentState;
    if (!_isMainShellReady || navigator == null) {
      _pendingTapPayload = Map<String, dynamic>.from(data);
      return;
    }

    final type = (data['type'] ?? data['notification_type'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final titleStr = (data['title'] ?? '').toString();
    final lowerTitle = titleStr.toLowerCase();
    final lowerBody = (data['body'] ?? '').toString().toLowerCase();
    final String streamId =
        (data['stream_id'] ?? data['streamId'] ?? '').toString().trim();
    final String groupId =
        (data['group_id'] ?? data['groupId'] ?? '').toString().trim();
    final String chatId =
        (data['chat_id'] ?? data['chatId'] ?? '').toString().trim();
    final String tournamentId =
        (data['tournament_id'] ?? data['tournamentId'] ?? '').toString().trim();
    final String teamId =
        (data['team_id'] ?? data['teamId'] ?? '').toString().trim();
    final String matchId =
        (data['match_id'] ?? data['matchId'] ?? '').toString().trim();
    final String senderId =
        (data['sender_id'] ?? data['senderId'] ?? '').toString().trim();

    // Return to the root tab shell first so we don't stack duplicate screens
    navigator.popUntil((route) => route.isFirst);

    // 1. Live Stream notifications -> switch to Teams tab & open stream or Live discovery
    final bool isLiveStreamNotif = type == 'live_stream_started' ||
        type.startsWith('live_stream') ||
        streamId.isNotEmpty;
    if (isLiveStreamNotif) {
      GamerMainNavigationScreen.switchToTab(GamerMainNavigationScreen.tabTeams);
      final String fallbackHostId = (data['host_id'] ??
              data['hostId'] ??
              data['sender_id'] ??
              data['senderId'] ??
              '')
          .toString()
          .trim();
      String fallbackHostName = (data['host_name'] ??
              data['hostName'] ??
              data['sender_name'] ??
              data['senderName'] ??
              '')
          .toString()
          .trim();
      if (fallbackHostName.isEmpty) {
        fallbackHostName = LiveStreamService.extractHostNameFromLiveTitle(
          (data['notification_title'] ?? data['title'] ?? '').toString(),
        );
      }
      final String fallbackHostAvatar = (data['host_avatar'] ??
              data['hostAvatar'] ??
              data['sender_avatar'] ??
              data['senderAvatar'] ??
              '')
          .toString()
          .trim();
      if (streamId.isNotEmpty) {
        navigator.push(
          MaterialPageRoute(
            builder: (_) => LiveStreamRoomScreen(
              isHost: false,
              streamId: streamId,
              fallbackHostId:
                  fallbackHostId.isNotEmpty ? fallbackHostId : null,
              fallbackHostName:
                  fallbackHostName.isNotEmpty ? fallbackHostName : null,
              fallbackHostAvatar:
                  fallbackHostAvatar.isNotEmpty ? fallbackHostAvatar : null,
            ),
          ),
        );
      } else {
        navigator.push(
          MaterialPageRoute(
            builder: (_) => const LiveStreamsDiscoveryScreen(),
          ),
        );
      }
      return;
    }

    // 2. Direct & Group Message notifications (STRICT: only explicit chat types,
    //    or untyped payloads with explicit group_id/chat_id — never generic message_id)
    final bool isExplicitChatType = type == 'direct_message' ||
        type == 'group_message' ||
        type == 'message_reaction' ||
        type == 'group_message_reaction' ||
        type == 'chat' ||
        type == 'message' ||
        type == 'dm';
    final bool isGroupChatNotif = type == 'group_message' ||
        type == 'group_message_reaction' ||
        (type.isEmpty && groupId.isNotEmpty);
    final bool isChatNotif =
        isExplicitChatType || (type.isEmpty && (groupId.isNotEmpty || chatId.isNotEmpty));
    if (isChatNotif) {
      GamerMainNavigationScreen.switchToMessagesTab(
        preferGroups: isGroupChatNotif,
      );
      unawaited(DirectMessageService().refreshUnreadCount(null, true));
      DirectMessageService.requestConversationsRefresh();

      if (isGroupChatNotif && groupId.isNotEmpty) {
        unawaited(
          _openGroupChatFromNotification(
            groupId,
            notificationData: data,
          ),
        );
        return;
      }

      final String senderName =
          (data['sender_name'] ?? data['senderName'] ?? '').toString().trim();
      final String senderAvatar =
          (data['sender_avatar'] ?? data['senderAvatar'] ?? '').toString().trim();
      if (senderId.isNotEmpty) {
        unawaited(
          _openDirectChatFromNotification(
            senderId: senderId,
            senderName: senderName,
            senderAvatar: senderAvatar,
            notificationData: data,
          ),
        );
      }
      return;
    }

    // 3. Coin Store / Perks notifications -> open CoinStoreScreen
    if (type == 'store_purchase' || type == 'perk_expiry') {
      GamerMainNavigationScreen.switchToTab(GamerMainNavigationScreen.tabProfile);
      navigator.push(
        MaterialPageRoute(builder: (_) => const CoinStoreScreen()),
      );
      return;
    }

    // 4. Rewards / Claims / Coins / Bonus -> open CoinWalletScreen on matching tab
    final bool isRewardClaimOrDelivery = type == 'weekly_team_reward' ||
        type.contains('reward_claim') ||
        type.contains('reward_delivered') ||
        type == 'tournament_reward_delivered' ||
        type.contains('claim') ||
        lowerTitle.contains('reward delivered') ||
        lowerTitle.contains('reward sent') ||
        lowerTitle.contains('weekly #1 team') ||
        lowerBody.contains('reward delivered') ||
        lowerBody.contains('reward has been sent');
    final bool isReferralCoinBonus = type.contains('referral') ||
        lowerBody.contains('wallet_referral_bonus_reason') ||
        lowerTitle.contains('referral bonus') ||
        lowerBody.contains('referral bonus') ||
        lowerBody.contains('referral coin');
    final bool isPersonalCoinActivity = isReferralCoinBonus ||
        type == 'coin_reward' ||
        type == 'ad_reward' ||
        type == 'daily_bonus' ||
        type == 'welcome_bonus' ||
        type.contains('coin') ||
        type.contains('bonus');
    final bool isCoinsOrBonusNotif = isRewardClaimOrDelivery ||
        isPersonalCoinActivity ||
        type.contains('reward') ||
        titleStr.contains('ہفتہ وار #1 ٹیم');

    if (isCoinsOrBonusNotif) {
      GamerMainNavigationScreen.switchToTab(
        GamerMainNavigationScreen.tabProfile,
      );
      final bool openRewardsTab =
          isRewardClaimOrDelivery && !isReferralCoinBonus;
      final bool openPassbook =
          isReferralCoinBonus || (!openRewardsTab && isPersonalCoinActivity);
      navigator.push(
        MaterialPageRoute(
          builder: (_) => CoinWalletScreen(
            initialPage: openRewardsTab ? 1 : 0,
            openPassbookOnStart: openPassbook,
          ),
        ),
      );
      return;
    }

    // 5. Tournament notifications -> open exact TournamentDetailScreen (or Leaderboard for ended +25 win notifications)
    final bool isLeaderboardPointsWin = lowerTitle.contains('tournament champion') ||
        lowerTitle.contains('leaderboard pts') ||
        lowerTitle.contains('+25') ||
        lowerBody.contains('leaderboard points') ||
        lowerBody.contains('leaderboard pts') ||
        lowerBody.contains('+25 leaderboard') ||
        type.contains('tournament_win') ||
        type.contains('tournament_champion') ||
        type == 'leaderboard_points';
    final bool isEntryApprovedNotif = data['entry_approved'] == true ||
        data['entry_approved']?.toString().toLowerCase() == 'true' ||
        data['is_registered'] == true ||
        data['is_registered']?.toString().toLowerCase() == 'true' ||
        lowerTitle.contains('entry approved') ||
        lowerTitle.contains('you are registered') ||
        lowerTitle.contains('registration confirmed') ||
        lowerBody.contains('slot is now confirmed');
    final String notifTeamId = (data['team_id'] ?? '').toString().trim();
    final bool isTournamentNotif = isLeaderboardPointsWin ||
        isEntryApprovedNotif ||
        type.contains('tournament') ||
        tournamentId.isNotEmpty ||
        lowerTitle.contains('tournament');
    if (isTournamentNotif) {
      GamerMainNavigationScreen.switchToTab(GamerMainNavigationScreen.tabGames);
      if (tournamentId.isNotEmpty) {
        unawaited(
          _openTournamentFromNotification(
            tournamentId,
            openLeaderboardIfEndedOrUnavailable: isLeaderboardPointsWin,
            fallbackGame: (data['game_name'] ?? data['game'])?.toString(),
            initialIsRegistered: isEntryApprovedNotif,
            teamIdHint: notifTeamId,
          ),
        );
      } else if (isLeaderboardPointsWin) {
        final fallbackGame =
            (data['game_name'] ?? data['game'] ?? '').toString().trim();
        navigator.push(
          MaterialPageRoute(
            builder: (_) => LeaderboardScreen(
              initialMode: 1,
              initialGame: fallbackGame.isNotEmpty ? fallbackGame : null,
            ),
          ),
        );
      } else {
        navigator.push(
          MaterialPageRoute(builder: (_) => const NotificationsScreen()),
        );
      }
      return;
    }

    // 6. Team / Squad notifications -> open exact TeamProfileScreen when teamId exists, else Teams tab
    final bool isTeamNotif = type.startsWith('team') ||
        type.contains('team_') ||
        type.contains('squad') ||
        teamId.isNotEmpty;
    if (isTeamNotif) {
      GamerMainNavigationScreen.switchToTab(GamerMainNavigationScreen.tabTeams);
      if (teamId.isNotEmpty) {
        navigator.push(
          MaterialPageRoute(
            builder: (_) => TeamProfileScreen(teamId: teamId),
          ),
        );
      }
      return;
    }

    // 7. Match / Challenge / Room / Proof / Dispute -> exact match room or GamerRoomsScreen
    final bool isMatchOrRoomNotif = matchId.isNotEmpty ||
        type.contains('challenge') ||
        type.contains('match') ||
        type.contains('dispute') ||
        type.contains('room') ||
        type.contains('proof');
    if (isMatchOrRoomNotif) {
      GamerMainNavigationScreen.switchToTab(GamerMainNavigationScreen.tabGames);
      if (matchId.isNotEmpty) {
        navigator.push(
          MaterialPageRoute(
            builder: (_) => TeamMatchRoomScreen(matchId: matchId),
          ),
        );
      } else {
        navigator.push(
          MaterialPageRoute(builder: (_) => const GamerRoomsScreen()),
        );
      }
      return;
    }

    // 8. News notifications -> switch to Feed tab & open NewsDetailScreen
    final explicitNewsId = data['newsId']?.toString().trim() ?? '';
    final isNewsNotification = (type == 'news' || data.containsKey('newsId')) &&
        explicitNewsId.isNotEmpty;

    if (isNewsNotification) {
      GamerMainNavigationScreen.switchToTab(GamerMainNavigationScreen.tabFeed);
      _navigateToNewsDetail(
        explicitNewsId,
        fallbackTitle: data['title']?.toString(),
        fallbackCategory: data['category']?.toString(),
        fallbackDesc: (data['description'] ?? data['body'])?.toString(),
        fallbackImage: data['imageUrl']?.toString(),
      );
      return;
    }

    // 9. Social (follow / like / comment) -> open sender profile if valid
    final bool isSocialNotif = type == 'follow' ||
        type.contains('like') ||
        type.contains('comment') ||
        type == 'mention';
    final String myUid = (SupabaseService.client.auth.currentUser?.id ??
            GamerAuthService().currentUid ??
            '')
        .trim();
    if (isSocialNotif &&
        senderId.isNotEmpty &&
        senderId.toLowerCase() != 'admin' &&
        senderId != myUid) {
      GamerMainNavigationScreen.switchToTab(GamerMainNavigationScreen.tabFeed);
      navigator.push(
        MaterialPageRoute(
          builder: (_) => GamerProfileScreen(userId: senderId),
        ),
      );
      return;
    }

    // 10. All other notifications -> Feed tab + NotificationsScreen (never DM)
    GamerMainNavigationScreen.switchToTab(GamerMainNavigationScreen.tabFeed);
    navigator.push(
      MaterialPageRoute(builder: (_) => const NotificationsScreen()),
    );
  }

  Future<void> _openTournamentFromNotification(
    String tournamentId, {
    bool openLeaderboardIfEndedOrUnavailable = false,
    String? fallbackGame,
    bool initialIsRegistered = false,
    String? teamIdHint,
  }) async {
    final cleanId = tournamentId.trim();
    if (cleanId.isEmpty) return;
    Map<String, dynamic>? tournamentMap;
    try {
      final row = await SupabaseService.client
          .from('tournaments')
          .select()
          .eq('id', cleanId)
          .maybeSingle();
      if (row != null) {
        tournamentMap = Map<String, dynamic>.from(row);
      }
    } catch (_) {}
    final navigator = navigatorKey.currentState;
    if (navigator == null) return;

    bool isEndedOrCompleted = tournamentMap == null;
    if (tournamentMap != null) {
      final rawStatus =
          (tournamentMap['status'] ?? '').toString().trim().toLowerCase();
      final rawProofStatus =
          (tournamentMap['proof_status'] ?? '').toString().trim().toLowerCase();
      isEndedOrCompleted = rawStatus == 'completed' ||
          rawStatus == 'ended' ||
          rawStatus == 'expired' ||
          rawProofStatus == 'approved' ||
          rawProofStatus == 'accepted';
    }

    if (openLeaderboardIfEndedOrUnavailable && isEndedOrCompleted) {
      final resolvedGame = (tournamentMap?['game_name'] ??
              tournamentMap?['game'] ??
              fallbackGame ??
              '')
          .toString()
          .trim();
      navigator.push(
        MaterialPageRoute(
          builder: (_) => LeaderboardScreen(
            initialMode: 1,
            initialGame: resolvedGame.isNotEmpty ? resolvedGame : null,
          ),
        ),
      );
      return;
    }

    if (tournamentMap != null) {
      final String currentUid =
          SupabaseService.client.auth.currentUser?.id.trim() ?? '';
      final String cleanTeamHint = (teamIdHint ?? '').trim();
      final bool isSinglePlayerSlot = TeamService.isSinglePlayerSlotFormat(
        TeamService.resolveTournamentFormat(tournamentMap),
      );
      bool resolvedRegistered = initialIsRegistered;
      if (!resolvedRegistered && currentUid.isNotEmpty) {
        resolvedRegistered = TournamentDetailScreen.hasOptimisticRegistration(
              tournamentId: cleanId,
              userId: currentUid,
              teamIds: cleanTeamHint.isNotEmpty ? [cleanTeamHint] : const [],
              isSinglePlayerSlot: isSinglePlayerSlot,
            ) ||
            TournamentEntryPaymentService.instance.isEntryApprovedForTournament(
              tournamentId: cleanId,
              userId: currentUid,
              teamIds: cleanTeamHint.isNotEmpty ? [cleanTeamHint] : const [],
              isSinglePlayerSlot: isSinglePlayerSlot,
            );
        if (!resolvedRegistered) {
          resolvedRegistered = await TournamentEntryPaymentService.instance
              .checkApprovedEntryOnServer(
            tournamentId: cleanId,
            userId: currentUid,
            teamIds: cleanTeamHint.isNotEmpty ? [cleanTeamHint] : const [],
            isSinglePlayerSlot: isSinglePlayerSlot,
          );
        }
      }
      if (resolvedRegistered && currentUid.isNotEmpty) {
        TournamentDetailScreen.recordOptimisticRegistration(
          tournamentId: cleanId,
          userId: currentUid,
          teamId: cleanTeamHint.isNotEmpty ? cleanTeamHint : null,
          isSinglePlayerSlot: isSinglePlayerSlot,
        );
        TournamentEntryPaymentService.instance
            .markOptimisticApprovedForTournament(
          tournamentId: cleanId,
          userId: currentUid,
          teamIds: cleanTeamHint.isNotEmpty ? [cleanTeamHint] : const [],
          isSinglePlayerSlot: isSinglePlayerSlot,
        );
      }
      navigator.push(
        MaterialPageRoute(
          builder: (_) => TournamentDetailScreen(
            tournamentId: cleanId,
            tournament: tournamentMap,
            initialData: tournamentMap,
            isRegistered: resolvedRegistered,
          ),
        ),
      );
    } else {
      navigator.push(
        MaterialPageRoute(builder: (_) => const NotificationsScreen()),
      );
    }
  }

  String? _extractNotificationMessageId(Map<String, dynamic>? data) {
    if (data == null || data.isEmpty) return null;
    for (final key in const [
      'message_id',
      'messageId',
      'group_message_id',
      'groupMessageId',
      'id',
    ]) {
      final v = (data[key] ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    return null;
  }

  ChatMessage? _buildChatMessageFromNotificationData(
    Map<String, dynamic>? data, {
    required bool isGroup,
    String? fallbackBody,
  }) {
    if (data == null || data.isEmpty) return null;
    final rawType =
        (data['type'] ?? data['notification_type'] ?? '').toString().trim().toLowerCase();
    // Reaction notifications should highlight the existing target message, not insert a new bubble
    if (rawType == 'message_reaction' || rawType == 'group_message_reaction') {
      return null;
    }

    final currentUid = (SupabaseService.client.auth.currentUser?.id ??
            GamerAuthService().currentUid ??
            '')
        .trim();
    final senderId =
        (data['sender_id'] ?? data['senderId'] ?? '').toString().trim();
    final groupId =
        (data['group_id'] ?? data['groupId'] ?? '').toString().trim();
    final receiverId = isGroup && groupId.isNotEmpty
        ? SupabaseService.toUuid('dm_group_$groupId')
        : (data['receiver_id'] ?? data['receiverId'] ?? data['user_id'] ?? currentUid)
            .toString()
            .trim();

    if (senderId.isEmpty) return null;
    if (!isGroup && receiverId.isEmpty) return null;
    if (isGroup && groupId.isEmpty) return null;

    final senderName =
        (data['sender_name'] ?? data['senderName'] ?? '').toString().trim();
    final senderAvatar = DirectMessageService.normalizeAvatarUrl(
      (data['sender_avatar'] ?? data['senderAvatar'] ?? '').toString(),
    );
    final imageUrl =
        (data['image_url'] ?? data['imageUrl'] ?? data['media_url'] ?? '')
            .toString()
            .trim();
    final audioUrl =
        (data['audio_url'] ?? data['audioUrl'] ?? '').toString().trim();

    String rawText = (data['message'] ??
            data['text'] ??
            data['body'] ??
            fallbackBody ??
            '')
        .toString()
        .trim();
    if (rawText == '[[DM_GROUP_SYNC]]' ||
        rawText.contains('[[DM_GROUP_SYNC]]')) {
      return null;
    }
    if (isGroup &&
        senderName.isNotEmpty &&
        rawText.toLowerCase().startsWith('${senderName.toLowerCase()}: ')) {
      rawText = rawText.substring(senderName.length + 2).trim();
    }
    if (rawText.isEmpty && imageUrl.isEmpty && audioUrl.isEmpty) {
      return null;
    }

    DateTime createdAt = DateTime.now().toUtc();
    final rawTime = data['created_at'] ??
        data['createdAt'] ??
        data['timestamp'] ??
        data['sent_at'];
    if (rawTime != null) {
      final rawStr = rawTime.toString().trim();
      final parsedIso = DateTime.tryParse(rawStr);
      if (parsedIso != null) {
        createdAt = parsedIso.toUtc();
      } else {
        final epoch = int.tryParse(rawStr);
        if (epoch != null && epoch > 0) {
          createdAt = DateTime.fromMillisecondsSinceEpoch(
            epoch > 100000000000 ? epoch : epoch * 1000,
            isUtc: true,
          );
        }
      }
    }

    final explicitId =
        (data['message_id'] ?? data['messageId'] ?? '').toString().trim();
    final groupMsgId =
        (data['group_message_id'] ?? data['groupMessageId'] ?? '')
            .toString()
            .trim();
    final resolvedId = explicitId.isNotEmpty
        ? explicitId
        : (groupMsgId.isNotEmpty
            ? groupMsgId
            : 'notif_${senderId}_${createdAt.millisecondsSinceEpoch}');

    final msgType = audioUrl.isNotEmpty
        ? 'audio'
        : (imageUrl.isNotEmpty ? 'image' : 'text');

    return ChatMessage(
      id: resolvedId,
      senderId: senderId,
      receiverId: receiverId,
      message: rawText,
      messageType: msgType,
      createdAt: createdAt,
      imageUrl: imageUrl.isNotEmpty ? imageUrl : null,
      audioUrl: audioUrl.isNotEmpty ? audioUrl : null,
      groupId: isGroup ? groupId : null,
      groupMessageId: groupMsgId.isNotEmpty ? groupMsgId : null,
      senderName: senderName.isNotEmpty ? senderName : null,
      senderAvatar: senderAvatar.isNotEmpty ? senderAvatar : null,
    );
  }

  Future<void> _openDirectChatFromNotification({
    required String senderId,
    required String senderName,
    required String senderAvatar,
    Map<String, dynamic>? notificationData,
  }) async {
    final cleanSenderId = senderId.trim();
    if (cleanSenderId.isEmpty) return;

    final hydratedMsg = _buildChatMessageFromNotificationData(
      notificationData,
      isGroup: false,
    );
    final highlightId =
        _extractNotificationMessageId(notificationData) ?? hydratedMsg?.id;
    if (hydratedMsg != null) {
      DirectMessageService().hydrateMessageFromNotification(hydratedMsg);
    }

    String resolvedName = senderName.trim();
    if (resolvedName.isEmpty || resolvedName.toLowerCase() == 'gamer') {
      final notifTitle = (notificationData?['title'] ?? '').toString().trim();
      final lowerTitle = notifTitle.toLowerCase();
      if (notifTitle.isNotEmpty &&
          lowerTitle != 'gamers id' &&
          lowerTitle != 'new message' &&
          !lowerTitle.contains('notification')) {
        resolvedName = notifTitle;
      }
    }
    final resolvedAvatar =
        DirectMessageService.normalizeAvatarUrl(senderAvatar.trim());

    final navigator = navigatorKey.currentState;
    if (navigator == null) return;
    // Open immediately on the same frame with zero network wait;
    // GamerChatScreen refreshes partner profile/presence in the background.
    navigator.push(
      MaterialPageRoute(
        builder: (_) => GamerChatScreen(
          otherUserId: cleanSenderId,
          otherUserName: resolvedName.isNotEmpty ? resolvedName : 'Gamer',
          otherUserPhoto: resolvedAvatar,
          initialNotificationMessage: hydratedMsg,
          highlightMessageId: highlightId,
        ),
      ),
    );
  }

  Future<void> _openGroupChatFromNotification(
    String groupId, {
    Map<String, dynamic>? notificationData,
  }) async {
    final cleanGroupId = groupId.trim();
    if (cleanGroupId.isEmpty) return;

    final groupService = DmGroupChatService();
    final hydratedMsg = _buildChatMessageFromNotificationData(
      notificationData,
      isGroup: true,
    );
    final highlightId =
        _extractNotificationMessageId(notificationData) ?? hydratedMsg?.id;
    if (hydratedMsg != null) {
      groupService.hydrateGroupMessageFromNotification(
        cleanGroupId,
        hydratedMsg,
      );
    }

    DmGroupChat? group = groupService.getCachedGroup(cleanGroupId);
    if (group == null) {
      // Check local SharedPreferences registry first (~3-5ms, zero network wait)
      await groupService.ensureGroupsRegistryLoadedFromPrefs();
      group = groupService.getCachedGroup(cleanGroupId);
    }

    final uid = (SupabaseService.client.auth.currentUser?.id ??
            GamerAuthService().currentUid ??
            '')
        .trim();

    if (group == null) {
      // Build an immediate lightweight placeholder from notification metadata so
      // the group chat opens instantly without a 1-5s network stall, then hydrate
      // full group metadata in the background via groupRevisionNotifier.
      final rawTitle = (notificationData?['group_name'] ??
              notificationData?['groupName'] ??
              notificationData?['title'] ??
              '')
          .toString()
          .trim();
      final resolvedTitle =
          rawTitle.isNotEmpty && rawTitle.toLowerCase() != 'gamers id'
              ? rawTitle
              : 'Group Chat';
      final now = hydratedMsg?.createdAt ?? DateTime.now().toUtc();
      group = DmGroupChat(
        id: cleanGroupId,
        name: resolvedTitle,
        creatorId: uid,
        members: uid.isNotEmpty
            ? [
                DmGroupMember(
                  userId: uid,
                  displayName: GamerAuthService().currentGamer?.displayName ?? 'Gamer',
                  role: 'member',
                  joinedAt: now,
                ),
              ]
            : const [],
        lastMessage: hydratedMsg?.message ?? '',
        lastMessageType: hydratedMsg?.messageType ?? 'text',
        lastMessageSenderName: hydratedMsg?.senderName ?? '',
        lastMessageTime: now,
        createdAt: now,
      );
      if (uid.isNotEmpty) {
        unawaited(groupService.fetchAllGroupsForUser(uid, forceRefresh: true));
      }
    } else if (uid.isNotEmpty) {
      // Background revalidation of group metadata without blocking navigation
      unawaited(groupService.fetchAllGroupsForUser(uid));
    }

    final navigator = navigatorKey.currentState;
    if (navigator == null) return;
    navigator.push(
      MaterialPageRoute(
        builder: (_) => GamerChatScreen(
          groupChat: group,
          initialNotificationMessage: hydratedMsg,
          highlightMessageId: highlightId,
        ),
      ),
    );
  }

  Future<void> _navigateToNewsDetail(
    String newsId, {
    String? fallbackTitle,
    String? fallbackCategory,
    String? fallbackDesc,
    String? fallbackImage,
  }) async {
    final context = navigatorKey.currentContext;
    if (context == null) return;

    NewsModel? news = await SupabaseStoreService().getNewsById(newsId);
    if (news == null) {
      // Do not fabricate a fake news article if it isn't a real news item
      final cleanTitle = (fallbackTitle ?? '').trim();
      final cleanDesc = (fallbackDesc ?? '').trim();
      if (cleanTitle.isEmpty ||
          cleanTitle.contains('Weekly #1 Team') ||
          cleanTitle.contains('ہفتہ وار #1 ٹیم') ||
          cleanTitle.startsWith('notif_')) {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const NotificationsScreen()),
        );
        return;
      }
      final cleanCat = (fallbackCategory != null &&
              fallbackCategory.trim().isNotEmpty &&
              !fallbackCategory.startsWith('notif_'))
          ? fallbackCategory.trim()
          : 'Gaming News';

      news = NewsModel(
        id: newsId,
        title: cleanTitle,
        description: cleanDesc.startsWith('notif_') ? '' : cleanDesc,
        category: cleanCat,
        imageUrl: fallbackImage ??
            'https://images.unsplash.com/photo-1542751371-adc38448a05e?auto=format&fit=crop&w=1000&q=80',
        timeAgo: _trOr('notif_just_now', 'Just now'),
        views: 1,
      );
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => NewsDetailScreen(
          newsModel: news,
        ),
      ),
    );
  }

  Future<void> sendNewsNotification({
    required String newsId,
    required String title,
    required String description,
    required String category,
    String? gameName,
    String? imageUrl,
  }) async {
    final cleanTitle = title.trim();
    if (_isGenericOrFallbackNewsText(cleanTitle)) {
      return;
    }

    if (newsId.trim().isNotEmpty) {
      _seenNewsDocumentIds.add(newsId.trim());
      await _persistSeenNewsIds();
    }

    final effectiveGame = (gameName != null &&
            gameName.trim().isNotEmpty &&
            !_isGenericOrFallbackNewsText(gameName))
        ? gameName.trim()
        : ((category.trim().isNotEmpty && !_isGenericOrFallbackNewsText(category))
            ? category.trim()
            : 'Gaming');
    final notifTitle = _trOr('notif_new_news_title', '$effectiveGame News', args: [effectiveGame]);
    final notifBody = cleanTitle;

    final payloadData = {
      'type': 'news',
      'newsId': newsId,
      'category': category,
      'gameName': effectiveGame,
      'title': cleanTitle,
      'description': description,
      if (imageUrl != null && imageUrl.isNotEmpty) 'imageUrl': imageUrl,
      'click_action': 'FLUTTER_NOTIFICATION_CLICK',
    };

    try {
      final currentAuthUid = SupabaseService.client.auth.currentUser?.id;
      if (currentAuthUid != null && currentAuthUid.isNotEmpty) {
        await SupabaseService.client.from('notifications').insert({
          'user_id': SupabaseService.toUuid(currentAuthUid),
          'type': 'news',
          'title': notifTitle,
          'body': notifBody,
          'data': {
            'topic': topicName,
            'news_id': newsId,
            'category': category,
            if (imageUrl != null && imageUrl.isNotEmpty) 'image_url': imageUrl,
          },
          'is_read': false,
          'is_seen': false,
          'priority': 'normal',
          'created_at': DateTime.now().toUtc().toIso8601String(),
        }).timeout(const Duration(seconds: 4));
      }
    } catch (_) {}

    if (!await isGamingNewsAlertsEnabled()) {
      return;
    }
    await _recordGamingNewsAlertFired();

    try {
      final androidDetails = AndroidNotificationDetails(
        _androidChannel.id,
        _androidChannel.name,
        channelDescription: _androidChannel.description,
        importance: Importance.max,
        priority: Priority.high,
        playSound: true,
        enableVibration: true,
        icon: '@mipmap/ic_launcher',
        color: const Color(0xFF00FF88),
        onlyAlertOnce: true,
      );

      await _localNotifications.show(
        _kGamingNewsNotificationId,
        notifTitle,
        notifBody,
        NotificationDetails(android: androidDetails),
        payload: jsonEncode(payloadData),
      );
    } catch (_) {}
  }

  Future<void> createNotification({
    required String userId,
    required String title,
    required String body,
    String type = 'general',
    Map<String, dynamic>? additionalData,
  }) async {
    await sendNotification(
      userId: userId,
      type: type,
      title: title,
      body: body,
      data: additionalData,
    );
  }
}