// ===============================================================================
// GAMER CHAT SCREEN — Adaptive Day/Night Theme with UTC Presence, Profile Tap & Delete
// File: lib/screens/gamer_chat_screen.dart
// ===============================================================================

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';
import '../models/chat_model.dart';
import '../services/direct_message_service.dart';
import '../services/dm_group_chat_service.dart';
import '../services/dm_lock_service.dart';
import '../services/gamer_auth_service.dart';
import '../services/notification_service.dart';
import '../services/supabase_service.dart';
import '../services/theme_service.dart';
import '../widgets/blue_tick_badge.dart';
import '../widgets/chat_link_text.dart';
import '../widgets/swipe_to_reply_wrapper.dart';
import 'dm_group_sheets.dart';
import 'gamer_profile_screen.dart';

class GamerChatScreen extends StatefulWidget {
  final String otherUserId;
  final String otherUserName;
  final String otherUserPhoto;
  final bool otherUserVerified;
  final DmGroupChat? groupChat;
  final ChatMessage? initialNotificationMessage;
  final String? highlightMessageId;

  const GamerChatScreen({
    super.key,
    this.otherUserId = '',
    this.otherUserName = '',
    this.otherUserPhoto = '',
    this.otherUserVerified = false,
    this.groupChat,
    this.initialNotificationMessage,
    this.highlightMessageId,
  });

  @override
  State<GamerChatScreen> createState() => _GamerChatScreenState();
}

class _GamerChatScreenState extends State<GamerChatScreen>
    with WidgetsBindingObserver {
  final _dmService = DirectMessageService();
  final _groupService = DmGroupChatService();
  final _dmLockService = DmLockService();
  final _authService = GamerAuthService();
  final _messageController = TextEditingController();
  final _inputFocusNode = FocusNode();
  final _scrollController = ScrollController();
  final _imagePicker = ImagePicker();

  DmGroupChat? _activeGroupChat;
  bool get _isGroupChat => _activeGroupChat != null;
  bool _isSendingGroupJoinRequest = false;

  bool _initialLoad = true;
  bool _hasCompletedInitialFetch = false;
  bool _hasDiskCacheCheckCompleted = false;
  bool _hasReceivedStreamData = false;
  List<ChatMessage> _loadedServerMessages = [];
  bool _isOtherUserOnline = false;
  bool _otherUserShowOnlineLastSeen = false;
  bool _otherUserAllowDirectMessages = true;
  String _dmBlockedReason =
      'Direct messages are locked. Only friends/allies and team members can message this gamer.';
  bool _isPartnerFriendOrTeammate = false;
  bool _myDmUnlockedForPartner = true;
  bool _iLockedThem = false;
  bool _theyLockedMe = false;
  bool _isTogglingMyDmForPartner = false;
  DateTime? _otherUserLastSeenUtc;
  DateTime? _latestPartnerMessageUtc;
  Set<String> _myAliases = {};
  String _effectiveMyId = '';
  String _effectiveOtherId = '';
  String _otherUserPhoto = '';
  String _resolvedOtherUserName = '';
  Stream<List<ChatMessage>>? _chatStream;
  Timer? _presencePollTimer;

  String? _highlightedMessageId;
  Timer? _highlightClearTimer;
  bool _didScrollToHighlight = false;
  int _lastRenderedMessageCount = 0;
  final GlobalKey _highlightedItemKey = GlobalKey();

  String get _displayOtherUserName => _resolvedOtherUserName.isNotEmpty
      ? _resolvedOtherUserName
      : widget.otherUserName;

  final List<_OptimisticMessage> _optimisticMessages = [];
  final Set<String> _deletedMessageIds = {};
  final Set<String> _deletedForEveryoneIds = {};
  final Map<String, Map<String, List<String>>> _optimisticReactionsByMsgId = {};
  final Map<String, File> _localAudioFilesByServerId = {};
  final Map<String, File> _localImageFilesByServerId = {};
  final Set<String> _markedUnreadPartnerIds = {};
  ChatMessage? _replyingToMessage;
  int _tempIdCounter = 0;
  int _lastMarkedUnreadCount = 0;

  static const MethodChannel _voiceRecorderChannel = MethodChannel(
    'com.gameskhabar.games_khabar/voice_recorder',
  );
  late final _VoiceNoteRecorder _recorder =
      _VoiceNoteRecorder(_voiceRecorderChannel);
  static const int _maxVoiceDurationSec = 120;
  static const int _minVoiceDurationSec = 1;
  bool _isRecordingVoice = false;
  bool _isStoppingOrStartingVoice = false;
  int _recordingElapsedSec = 0;
  Timer? _recordingTimer;
  String? _activeRecordingPath;

  VideoPlayerController? _activeAudioController;
  String? _activePlayingMessageKey;
  int _audioPlaybackGeneration = 0;
  bool _isAudioPlaying = false;
  bool _isAudioLoading = false;
  Duration _audioPosition = Duration.zero;
  Duration _audioDuration = Duration.zero;

  static const List<String> _quickReactionEmojis = [
    '👍', '❤️', '😂', '🔥', '😢', '🙏',
  ];
  static const Map<String, List<String>> _reactionEmojiCategories = {
    'Popular': [
      '👍', '❤️', '😂', '🔥', '😢', '🙏', '😮', '🎉', '💯', '👏', '🙌', '✨',
    ],
    'PUBG & BGMI': [
      '🍗', '🍳', '🪂', '🪖', '🎯', '💣', '💨', '🚙', '📦', '🔫', '🩺', '🧭',
      '💥', '🏆',
    ],
    'Free Fire': [
      '🔥', '💎', '🧊', '👑', '💀', '⚡', '🛡️', '🦅', '🐉', '🥊', '🎖️', '🚀',
      '🏅', '😈',
    ],
    'Gaming & Esports': [
      '🎮', '🏆', '👑', '⚡', '🎯', '🕹️', '⚔️', '🛡️', '💣', '🚀', '💎', '🥇',
      '🎖️', '🏅', '🔫', '🪂', '🏎️', '🎲',
    ],
    'Expressions & Vibes': [
      '😎', '🤣', '😍', '🤩', '🥳', '🤯', '😤', '😡', '🤬', '😱', '🥶', '🥵',
      '🤡', '👻', '💀', '☠️', '👽', '🤖', '😈', '🫡', '🤫', '🤔', '🤨', '🙄',
      '😴', '🥱', '🥴', '🥹',
    ],
    'Gestures & Hype': [
      '🤝', '👊', '✌️', '🤞', '🤟', '🤘', '👌', '🤌', '💪', '🫶', '👀', '🧠',
      '🫀', '💥', '💫', '⭐', '🌟', '❤️‍🔥', '💔', '💢', '💤', '🐐', '🫡', '🙌',
    ],
  };
  static const List<String> _extendedReactionEmojis = [
    '👍', '❤️', '😂', '🔥', '😢', '🙏', '😮', '🎉', '💯', '👏', '🙌', '✨',
    '🍗', '🍳', '🪂', '🪖', '🎯', '💣', '💨', '🚙', '📦', '🔫', '🩺', '🧭',
    '💎', '🧊', '👑', '💀', '⚡', '🛡️', '🦅', '🐉', '🥊', '🎖️', '🚀', '🏅',
    '🎮', '🏆', '🕹️', '⚔️', '🥇', '🏎️', '🎲', '😎', '🤣', '😍', '🤩', '🥳',
    '🤯', '😤', '😡', '🤬', '😱', '🥶', '🥵', '🤡', '👻', '☠️', '👽', '🤖',
    '😈', '🫡', '🤫', '🤔', '🤨', '🙄', '😴', '🥱', '🥴', '🥹', '🤝', '👊',
    '✌️', '🤞', '🤟', '🤘', '👌', '🤌', '💪', '🫶', '👀', '🧠', '🫀', '💥',
    '💫', '⭐', '🌟', '❤️‍🔥', '💔', '💢', '💤', '🐐',
  ];

  static const Color neonBlue = Color(0xFF1877F2);
  static const Color neonCyan = Color(0xFF00E5FF);
  static const Color neonGreen = Color(0xFF00FF88);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _activeGroupChat = widget.groupChat != null
        ? (_groupService.getCachedGroup(widget.groupChat!.id) ??
            widget.groupChat)
        : null;
    DmGroupChatService.groupRevisionNotifier
        .addListener(_onGroupRevisionChanged);

    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    _effectiveMyId = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
    _effectiveOtherId = _isGroupChat
        ? _activeGroupChat!.groupUuid
        : widget.otherUserId;
    _otherUserPhoto = DirectMessageService.normalizeAvatarUrl(
      _isGroupChat ? _activeGroupChat!.avatarUrl : widget.otherUserPhoto,
    );
    _resolvedOtherUserName = widget.otherUserName.trim();

    final rawHighlightId =
        (widget.highlightMessageId ?? widget.initialNotificationMessage?.id ?? '')
            .trim();
    if (rawHighlightId.isNotEmpty) {
      _highlightedMessageId = rawHighlightId;
      _highlightClearTimer = Timer(const Duration(milliseconds: 2800), () {
        if (!mounted) return;
        setState(() {
          _highlightedMessageId = null;
        });
      });
    }

    if (_isGroupChat) {
      _otherUserAllowDirectMessages = true;
      _myDmUnlockedForPartner = true;
      _iLockedThem = false;
      _theyLockedMe = false;
      if (widget.initialNotificationMessage != null) {
        _groupService.hydrateGroupMessageFromNotification(
          _activeGroupChat!.id,
          widget.initialNotificationMessage!,
        );
      }
      final cachedGroupMsgs = _mergeNotificationMessageIfMissing(
        _groupService.getCachedGroupMessages(_activeGroupChat!.id),
      );
      if (cachedGroupMsgs.isNotEmpty) {
        _loadedServerMessages = List<ChatMessage>.from(cachedGroupMsgs);
        _hasCompletedInitialFetch = true;
        _hasDiskCacheCheckCompleted = true;
        _initialLoad = false;
        _scrollToBottom(animate: false);
      }
      _chatStream = _groupService.getGroupMessagesStream(
        group: _activeGroupChat!,
        currentUserId: _effectiveMyId,
      );
      unawaited(_hydrateFromDiskCache());
      _dmService.updateUserPresence(userId: _effectiveMyId, force: true);
      NotificationService().setActiveChat(groupId: _activeGroupChat!.id);
      _initIds();
      _markAsRead();
    } else {
      final cachedShowOnline =
          _dmService.getCachedShowOnlineLastSeen(_effectiveOtherId);
      if (cachedShowOnline != null) {
        _otherUserShowOnlineLastSeen = cachedShowOnline;
      }
      final cachedPresence = _dmService.getCachedPresenceStatus(
        _effectiveOtherId.isNotEmpty ? _effectiveOtherId : widget.otherUserId,
      );
      if (cachedPresence != null) {
        final bool cachedShow = cachedPresence['showOnlineLastSeen'] != false;
        _otherUserShowOnlineLastSeen = cachedShow;
        _isOtherUserOnline = cachedShow && cachedPresence['isOnline'] == true;
        _otherUserLastSeenUtc =
            cachedShow && cachedPresence['lastSeen'] is DateTime
                ? (cachedPresence['lastSeen'] as DateTime)
                : null;
        final cachedName = (cachedPresence['name'] ?? '').toString().trim();
        if (cachedName.isNotEmpty &&
            (_resolvedOtherUserName.isEmpty ||
                _resolvedOtherUserName.toLowerCase() == 'gamer')) {
          _resolvedOtherUserName = cachedName;
        }
      }
      DirectMessageService.presenceTickNotifier
          .addListener(_onSharedPresenceUpdated);
      _otherUserAllowDirectMessages = true;
      _myDmUnlockedForPartner = true;
      _iLockedThem = false;
      _theyLockedMe = false;
      if (widget.initialNotificationMessage != null) {
        _dmService.hydrateMessageFromNotification(
          widget.initialNotificationMessage!,
        );
      }
      final cached = _mergeNotificationMessageIfMissing(
        _dmService.getCachedMessages(
          userId1: _effectiveMyId,
          userId2: _effectiveOtherId,
        ),
      );
      if (cached.isNotEmpty) {
        _loadedServerMessages = List<ChatMessage>.from(cached);
        _hasCompletedInitialFetch = true;
        _hasDiskCacheCheckCompleted = true;
        _initialLoad = false;
        _scrollToBottom(animate: false);
      }
      _chatStream = _dmService.getMessagesStream(
        userId1: _effectiveMyId,
        userId2: _effectiveOtherId,
      );
      unawaited(_hydrateFromDiskCache());
      _dmService.updateUserPresence(userId: _effectiveMyId, force: true);
      NotificationService().setActiveChat(
        partnerId: _effectiveOtherId,
        partnerAliases: [widget.otherUserId, _effectiveOtherId],
      );
      _initIds();
      _loadDmLockState();
      _fetchOtherUserStatus();
      _markAsRead();
    }

    _presencePollTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      _dmService.updateUserPresence(userId: _effectiveMyId);
      if (!_isGroupChat) {
        _fetchOtherUserStatus();
      }
    });
  }

  List<ChatMessage> _mergeNotificationMessageIfMissing(
    List<ChatMessage> baseList,
  ) {
    final notifMsg = widget.initialNotificationMessage;
    if (notifMsg == null) return baseList;
    final ageSec =
        DateTime.now().toUtc().difference(notifMsg.createdAt.toUtc()).inSeconds.abs();
    if (ageSec > 90 && baseList.isNotEmpty) return baseList;

    final nId = notifMsg.id.trim().toLowerCase();
    final nGmsgId = (notifMsg.groupMessageId ?? '').trim().toLowerCase();
    final nSenderUuid = SupabaseService.toUuid(notifMsg.senderId).toLowerCase();
    final nText = notifMsg.message.trim();
    final nImg = notifMsg.resolvedImageUrl;

    final alreadyPresent = baseList.any((m) {
      if (nId.isNotEmpty && m.id.trim().toLowerCase() == nId) return true;
      if (nGmsgId.isNotEmpty &&
          (m.groupMessageId ?? '').trim().toLowerCase() == nGmsgId) {
        return true;
      }
      final mSenderUuid = SupabaseService.toUuid(m.senderId).toLowerCase();
      if (mSenderUuid != nSenderUuid) return false;
      final dt = m.createdAt
          .toUtc()
          .difference(notifMsg.createdAt.toUtc())
          .inSeconds
          .abs();
      if (dt > 120) return false;
      return (nText.isNotEmpty && m.message.trim() == nText) ||
          (nImg.isNotEmpty && m.resolvedImageUrl == nImg);
    });
    if (alreadyPresent) return baseList;
    final merged = List<ChatMessage>.from(baseList)..add(notifMsg);
    merged.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return merged;
  }

  Future<void> _hydrateFromDiskCache() async {
    try {
      List<ChatMessage> diskMessages;
      if (_isGroupChat && _activeGroupChat != null) {
        diskMessages = await _groupService
            .loadCachedGroupMessagesFromPrefs(_activeGroupChat!.id);
      } else {
        diskMessages = await _dmService.loadCachedMessagesFromPrefs(
          userId1: _effectiveMyId,
          userId2: _effectiveOtherId,
        );
      }
      final merged = _mergeNotificationMessageIfMissing(diskMessages);
      if (!mounted) return;
      if (merged.isNotEmpty &&
          (_loadedServerMessages.isEmpty ||
              (!_hasReceivedStreamData &&
                  merged.length > _loadedServerMessages.length))) {
        setState(() {
          _loadedServerMessages = List<ChatMessage>.from(merged);
          _hasCompletedInitialFetch = true;
          _hasDiskCacheCheckCompleted = true;
          _initialLoad = false;
        });
        if (_highlightedMessageId != null) {
          _scrollToHighlightedOrBottom();
        } else {
          _scrollToBottom(animate: false);
        }
      } else if (!_hasDiskCacheCheckCompleted) {
        setState(() {
          _hasDiskCacheCheckCompleted = true;
        });
      }
    } catch (_) {
      if (mounted && !_hasDiskCacheCheckCompleted) {
        setState(() {
          _hasDiskCacheCheckCompleted = true;
        });
      }
    }
  }

  bool _matchesHighlightedMessage(ChatMessage m) {
    final targetId = (_highlightedMessageId ?? '').trim().toLowerCase();
    if (targetId.isEmpty) return false;
    if (m.id.trim().toLowerCase() == targetId) return true;
    if ((m.groupMessageId ?? '').trim().toLowerCase() == targetId) return true;
    final notifMsg = widget.initialNotificationMessage;
    if (notifMsg != null && targetId == notifMsg.id.trim().toLowerCase()) {
      final nSenderUuid = SupabaseService.toUuid(notifMsg.senderId).toLowerCase();
      final mSenderUuid = SupabaseService.toUuid(m.senderId).toLowerCase();
      if (nSenderUuid == mSenderUuid) {
        final dt = m.createdAt
            .toUtc()
            .difference(notifMsg.createdAt.toUtc())
            .inSeconds
            .abs();
        if (dt <= 120) {
          final nText = notifMsg.message.trim();
          final nImg = notifMsg.resolvedImageUrl;
          if ((nText.isNotEmpty && m.message.trim() == nText) ||
              (nImg.isNotEmpty && m.resolvedImageUrl == nImg)) {
            return true;
          }
        }
      }
    }
    return false;
  }

  void _scrollToHighlightedOrBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _highlightedItemKey.currentContext;
      if (ctx != null) {
        try {
          Scrollable.ensureVisible(
            ctx,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
            alignment: 0.72,
          );
          return;
        } catch (_) {}
      }
      _scrollToBottom(animate: false);
    });
  }

  void _onSharedPresenceUpdated() {
    if (_isGroupChat || !mounted) return;
    final targetId =
        _effectiveOtherId.isNotEmpty ? _effectiveOtherId : widget.otherUserId;
    if (targetId.isEmpty) return;
    final cached = _dmService.getCachedPresenceStatus(targetId);
    if (cached == null) return;
    final bool nextShow = cached['showOnlineLastSeen'] != false;
    final bool nextOnline = nextShow && cached['isOnline'] == true;
    final DateTime? nextLastSeen =
        nextShow && cached['lastSeen'] is DateTime
            ? (cached['lastSeen'] as DateTime)
            : null;
    if (_otherUserShowOnlineLastSeen != nextShow ||
        _isOtherUserOnline != nextOnline ||
        _otherUserLastSeenUtc != nextLastSeen) {
      setState(() {
        _otherUserShowOnlineLastSeen = nextShow;
        _isOtherUserOnline = nextOnline;
        _otherUserLastSeenUtc = nextLastSeen;
      });
    }
  }

  void _onGroupRevisionChanged() {
    if (!_isGroupChat || !mounted) return;
    final latest = _groupService.getCachedGroup(_activeGroupChat!.id);
    if (latest != null) {
      setState(() {
        _activeGroupChat = latest;
      });
    }
  }

  bool _isUserMemberOfCurrentGroup(String myUid) {
    if (!_isGroupChat) return true;
    return _activeGroupChat!.isUserMember(myUid, _myAliases);
  }

  Future<void> _openGroupInfoSheet() async {
    if (!_isGroupChat) return;
    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final sourceUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
    final myUid = _effectiveMyId.isNotEmpty ? _effectiveMyId : sourceUid;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => DmGroupInfoSheet(
        initialGroup: _activeGroupChat!,
        currentUserId: myUid,
        currentUserAliases: _myAliases,
        onGroupUpdated: (updatedGroup) {
          if (mounted) {
            setState(() => _activeGroupChat = updatedGroup);
          }
        },
        onLeftGroup: () {
          if (mounted) {
            Navigator.pop(context);
          }
        },
      ),
    );
    if (mounted && _isGroupChat) {
      final refreshed = _groupService.getCachedGroup(_activeGroupChat!.id);
      if (refreshed != null) {
        setState(() => _activeGroupChat = refreshed);
      }
    }
  }

  bool _isUserAdminOrCreatorOfCurrentGroup([String? candidateUid]) {
    if (!_isGroupChat || _activeGroupChat == null) return false;
    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final sourceUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
    final myUid = (candidateUid != null && candidateUid.trim().isNotEmpty)
        ? candidateUid.trim()
        : (_effectiveMyId.isNotEmpty ? _effectiveMyId : sourceUid);
    return _activeGroupChat!.isGroupAdminOrCreator(myUid, _myAliases);
  }

  Future<void> _openAddGroupFriendsSheet() async {
    if (!_isGroupChat || !_isUserAdminOrCreatorOfCurrentGroup()) return;
    final updated = await showModalBottomSheet<DmGroupChat>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => DmAddGroupMembersSheet(group: _activeGroupChat!),
    );
    if (updated != null && mounted) {
      setState(() => _activeGroupChat = updated);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Friends added to ${updated.name}!'),
          backgroundColor: const Color(0xFF00C853),
        ),
      );
    }
  }

  Future<void> _requestToJoinCurrentGroup() async {
    if (!_isGroupChat || _isSendingGroupJoinRequest) return;
    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final sourceUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
    final myUid = _effectiveMyId.isNotEmpty ? _effectiveMyId : sourceUid;
    if (myUid.isEmpty) return;

    setState(() => _isSendingGroupJoinRequest = true);
    final updated = await _groupService.requestToJoinGroup(
      group: _activeGroupChat!,
      userId: myUid,
    );
    if (!mounted) return;
    setState(() {
      _isSendingGroupJoinRequest = false;
      if (updated != null) _activeGroupChat = updated;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Join request sent to ${_activeGroupChat!.name}! Group members can approve your request.',
        ),
        backgroundColor: const Color(0xFF00C853),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      NotificationService().setAppForegroundState(true);
      if (_isGroupChat && _activeGroupChat != null) {
        NotificationService().setActiveChat(groupId: _activeGroupChat!.id);
      } else if (_effectiveOtherId.isNotEmpty) {
        NotificationService().setActiveChat(
          partnerId: _effectiveOtherId,
          partnerAliases: [widget.otherUserId, _effectiveOtherId],
        );
      }
      _dmService.updateUserPresence(userId: _effectiveMyId, force: true);
      if (!_isGroupChat) {
        _fetchOtherUserStatus();
      }
      _markAsRead();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      NotificationService().setAppForegroundState(false);
      if (_isGroupChat && _activeGroupChat != null) {
        NotificationService().clearActiveChat(groupId: _activeGroupChat!.id);
      } else if (_effectiveOtherId.isNotEmpty) {
        NotificationService().clearActiveChat(partnerId: _effectiveOtherId);
      }
      _dmService.setUserOffline(userId: _effectiveMyId);
      if (_isAudioPlaying) {
        _activeAudioController?.pause();
      }
    }
  }

  Future<void> _openOtherUserProfile() async {
    if (_isGroupChat) {
      await _openGroupInfoSheet();
      return;
    }
    String targetUserId = _effectiveOtherId.trim().isNotEmpty
        ? _effectiveOtherId.trim()
        : widget.otherUserId.trim();
    if (targetUserId.isEmpty) return;

    final resolved = await _dmService.ensureUserRecordLinked(
      targetUserId,
      fallbackDisplayName: widget.otherUserName,
      fallbackPhotoUrl:
          _otherUserPhoto.isNotEmpty ? _otherUserPhoto : widget.otherUserPhoto,
    );
    if (resolved.isNotEmpty) {
      targetUserId = resolved;
      if (mounted && _effectiveOtherId != resolved) {
        setState(() => _effectiveOtherId = resolved);
      }
    }
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => GamerProfileScreen(userId: targetUserId),
      ),
    );
    if (mounted && !_isGroupChat) {
      unawaited(_fetchOtherUserStatus());
    }
  }

  Future<void> _loadDmLockState({bool forceRefresh = false}) async {
    if (!mounted) return;
    setState(() {
      _iLockedThem = false;
      _theyLockedMe = false;
      _myDmUnlockedForPartner = true;
      _otherUserAllowDirectMessages = true;
    });
  }

  Future<void> _fetchOtherUserStatus() async {
    try {
      final targetId =
          _effectiveOtherId.isNotEmpty ? _effectiveOtherId : widget.otherUserId;
      final myAuthUid = _authService.currentUid ?? '';
      final myGamerUid = _authService.currentGamer?.uid ?? '';
      final myUid = _effectiveMyId.isNotEmpty
          ? _effectiveMyId
          : (myGamerUid.isNotEmpty ? myGamerUid : myAuthUid);

      final futures = await Future.wait<dynamic>([
        _dmService.fetchUserPresenceStatus(
          targetId,
          latestMessageUtc: _latestPartnerMessageUtc,
          forceRefresh: true,
        ),
        if (myUid.isNotEmpty)
          _dmService.checkDmAccess(
            senderId: myUid,
            targetUserId: targetId,
          )
        else
          Future.value(null),
        if (myUid.isNotEmpty)
          _dmService.getOwnerPerUserDmPermissions(myUid)
        else
          Future.value(const <String, bool>{}),
        if (myUid.isNotEmpty)
          _dmLockService.getLockState(targetId, myUserId: myUid)
        else
          Future.value(null),
      ]);

      final status = futures[0] as Map<String, dynamic>;
      final dmAccess = futures[1] as DmAccessResult?;
      final lockState = futures[3] as DmLockState?;

      if (mounted) {
        final showOnlineLastSeen = status['showOnlineLastSeen'] == true;
        const bool nextILockedThem = false;
        const bool nextTheyLockedMe = false;
        const bool allowDirectMessages = true;
        const String blockedReason = '';
        final isFriendOrTeammate = dmAccess?.isFriendOrTeammate ?? true;
        const bool myUnlockedForPartner = true;

        final online = showOnlineLastSeen && status['isOnline'] == true;
        final DateTime? fetchedLastSeen = showOnlineLastSeen
            ? (status['lastSeen'] is DateTime
                ? (status['lastSeen'] as DateTime)
                : _latestPartnerMessageUtc)
            : null;
        final fetchedPhoto = DirectMessageService.normalizeAvatarUrl(
          status['photo']?.toString(),
        );
        final fetchedName = (status['name'] ?? '').toString().trim();
        final shouldUpdateName = fetchedName.isNotEmpty &&
            (_resolvedOtherUserName.isEmpty ||
                _resolvedOtherUserName.toLowerCase() == 'gamer') &&
            fetchedName != _resolvedOtherUserName;
        final shouldUpdatePhoto =
            fetchedPhoto.isNotEmpty && fetchedPhoto != _otherUserPhoto;
        final shouldUpdateLastSeen = showOnlineLastSeen
            ? (fetchedLastSeen != null &&
                (_otherUserLastSeenUtc == null ||
                    fetchedLastSeen
                            .difference(_otherUserLastSeenUtc!)
                            .inSeconds
                            .abs() >=
                        1))
            : (_otherUserLastSeenUtc != null);
        if (_isOtherUserOnline != online ||
            _otherUserShowOnlineLastSeen != showOnlineLastSeen ||
            _otherUserAllowDirectMessages != allowDirectMessages ||
            _dmBlockedReason != blockedReason ||
            _isPartnerFriendOrTeammate != isFriendOrTeammate ||
            _myDmUnlockedForPartner != myUnlockedForPartner ||
            _iLockedThem != nextILockedThem ||
            _theyLockedMe != nextTheyLockedMe ||
            shouldUpdatePhoto ||
            shouldUpdateName ||
            shouldUpdateLastSeen) {
          setState(() {
            _isOtherUserOnline = online;
            _otherUserShowOnlineLastSeen = showOnlineLastSeen;
            _otherUserAllowDirectMessages = allowDirectMessages;
            _dmBlockedReason = blockedReason;
            _isPartnerFriendOrTeammate = isFriendOrTeammate;
            _myDmUnlockedForPartner = myUnlockedForPartner;
            _iLockedThem = nextILockedThem;
            _theyLockedMe = nextTheyLockedMe;
            if (!showOnlineLastSeen) {
              _otherUserLastSeenUtc = null;
            } else if (fetchedLastSeen != null) {
              _otherUserLastSeenUtc = fetchedLastSeen;
            }
            if (shouldUpdatePhoto) {
              _otherUserPhoto = fetchedPhoto;
            }
            if (shouldUpdateName) {
              _resolvedOtherUserName = fetchedName;
            }
          });
        }
      }
    } catch (_) {}
  }

  Future<void> _toggleMyDmPermissionForPartner([bool? explicitLockEnabled]) async {
    if (_isTogglingMyDmForPartner) return;
    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final myUid = _effectiveMyId.isNotEmpty
        ? _effectiveMyId
        : (myGamerUid.isNotEmpty ? myGamerUid : myAuthUid);
    final targetId =
        _effectiveOtherId.isNotEmpty ? _effectiveOtherId : widget.otherUserId;
    if (myUid.isEmpty || targetId.isEmpty) return;

    final nextLockEnabled = explicitLockEnabled ?? !_iLockedThem;
    final nextUnlocked = !nextLockEnabled;
    final prevLocked = _iLockedThem;

    setState(() {
      _isTogglingMyDmForPartner = true;
      _iLockedThem = nextLockEnabled;
      _myDmUnlockedForPartner = nextUnlocked;
    });

    try {
      final updatedState = await _dmLockService.setDmLock(
        otherUserId: targetId,
        lockEnabled: nextLockEnabled,
        myUserId: myUid,
      );
      if (!mounted) return;
      setState(() {
        _isTogglingMyDmForPartner = false;
        _iLockedThem = updatedState.iLockedThem;
        _theyLockedMe = updatedState.theyLockedMe;
        _myDmUnlockedForPartner = !updatedState.iLockedThem;
        if (updatedState.theyLockedMe) {
          _otherUserAllowDirectMessages = false;
          _dmBlockedReason = 'Direct messages are locked for this user.';
        }
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            nextLockEnabled
                ? 'Direct messages locked for ${widget.otherUserName}'
                : 'Direct messages unlocked for ${widget.otherUserName}',
          ),
          backgroundColor:
              nextLockEnabled ? const Color(0xFFFF8A00) : const Color(0xFF00C853),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isTogglingMyDmForPartner = false;
        _iLockedThem = prevLocked;
        _myDmUnlockedForPartner = !prevLocked;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not update DM lock: $e'),
          backgroundColor: const Color(0xFFFF4655),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  Future<void> _initIds() async {
    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final sourceUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;

    if (sourceUid.isNotEmpty) {
      final prevMyId = _effectiveMyId;
      final prevOtherId = _effectiveOtherId;

      if (_isGroupChat) {
        unawaited(
          _groupService.ensureGroupVirtualUserRecord(_activeGroupChat!),
        );
        final results = await Future.wait<dynamic>([
          _dmService.getUserAliases(sourceUid),
          _dmService.resolveToTableId(sourceUid),
        ]);

        final myAliases = results[0] as Set<String>;
        final myTableId = (results[1] as String).trim();

        if (mounted) {
          setState(() {
            _myAliases = myAliases;
            if (myTableId.isNotEmpty) {
              _effectiveMyId = myTableId;
              _myAliases.add(myTableId);
              _myAliases.add(myTableId.toLowerCase());
            }
            _effectiveOtherId = _activeGroupChat!.groupUuid;
            final idsChanged =
                _effectiveMyId.toLowerCase() != prevMyId.toLowerCase();
            if (idsChanged && _chatStream == null) {
              _chatStream = _groupService.getGroupMessagesStream(
                group: _activeGroupChat!,
                currentUserId: _effectiveMyId,
              );
            }
          });
          unawaited(_markAsRead());
        }
        return;
      }

      final results = await Future.wait<dynamic>([
        _dmService.getUserAliases(sourceUid),
        _dmService.resolveToTableId(sourceUid),
        _dmService.ensureUserRecordLinked(
          widget.otherUserId,
          fallbackDisplayName: widget.otherUserName,
          fallbackPhotoUrl:
              _otherUserPhoto.isNotEmpty ? _otherUserPhoto : widget.otherUserPhoto,
        ),
      ]);

      final myAliases = results[0] as Set<String>;
      final myTableId = (results[1] as String).trim();
      final otherTableId = (results[2] as String).trim();

      if (mounted) {
        setState(() {
          _myAliases = myAliases;
          if (myTableId.isNotEmpty) {
            _effectiveMyId = myTableId;
            _myAliases.add(myTableId);
            _myAliases.add(myTableId.toLowerCase());
          }
          if (otherTableId.isNotEmpty) _effectiveOtherId = otherTableId;

          if (_loadedServerMessages.isEmpty) {
            final newlyCached = _dmService.getCachedMessages(
              userId1: _effectiveMyId,
              userId2: _effectiveOtherId,
            );
            if (newlyCached.isNotEmpty) {
              _loadedServerMessages = List<ChatMessage>.from(newlyCached);
              _hasCompletedInitialFetch = true;
            }
          }

          final idsChanged = _effectiveMyId.toLowerCase() !=
                  prevMyId.toLowerCase() ||
              _effectiveOtherId.toLowerCase() != prevOtherId.toLowerCase();
          if (idsChanged) {
            NotificationService().setActiveChat(
              partnerId: _effectiveOtherId,
              partnerAliases: [widget.otherUserId, prevOtherId, _effectiveOtherId],
            );
            _chatStream = _dmService.getMessagesStream(
              userId1: _effectiveMyId,
              userId2: _effectiveOtherId,
            );
          }
        });
        _fetchOtherUserStatus();
        unawaited(_markAsRead());
      }
    }
  }

  @override
  void deactivate() {
    if (_isAudioPlaying || _activeAudioController != null) {
      unawaited(_stopAudioPlayback());
    }
    if (_isRecordingVoice) {
      unawaited(_cancelVoiceRecording());
    }
    super.deactivate();
  }

  @override
  void dispose() {
    if (_isGroupChat && _activeGroupChat != null) {
      NotificationService().clearActiveChat(groupId: _activeGroupChat!.id);
    } else if (_effectiveOtherId.isNotEmpty) {
      NotificationService().clearActiveChat(partnerId: _effectiveOtherId);
    }
    WidgetsBinding.instance.removeObserver(this);
    DmGroupChatService.groupRevisionNotifier
        .removeListener(_onGroupRevisionChanged);
    DirectMessageService.presenceTickNotifier
        .removeListener(_onSharedPresenceUpdated);
    _presencePollTimer?.cancel();
    _highlightClearTimer?.cancel();
    _recordingTimer?.cancel();
    if (_isRecordingVoice) {
      unawaited(_cancelVoiceRecordingOnDispose());
    }
    _disposeAudioController();
    _messageController.dispose();
    _inputFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _cancelVoiceRecordingOnDispose() async {
    try {
      await _recorder.cancel();
    } catch (_) {}
    final path = _activeRecordingPath;
    if (path != null && path.isNotEmpty) {
      try {
        final f = File(path);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }

  void _disposeAudioController() {
    _audioPlaybackGeneration++;
    final ctrl = _activeAudioController;
    _activeAudioController = null;
    _activePlayingMessageKey = null;
    _isAudioPlaying = false;
    _isAudioLoading = false;
    _audioPosition = Duration.zero;
    _audioDuration = Duration.zero;
    if (ctrl != null) {
      ctrl.removeListener(_onAudioControllerUpdate);
      unawaited(ctrl.pause());
      unawaited(ctrl.dispose());
    }
  }

  Future<void> _stopAudioPlayback() async {
    _audioPlaybackGeneration++;
    final ctrl = _activeAudioController;
    _activeAudioController = null;
    _activePlayingMessageKey = null;
    _isAudioPlaying = false;
    _isAudioLoading = false;
    _audioPosition = Duration.zero;
    _audioDuration = Duration.zero;
    if (mounted) setState(() {});
    if (ctrl != null) {
      ctrl.removeListener(_onAudioControllerUpdate);
      try {
        await ctrl.pause();
      } catch (_) {}
      try {
        await ctrl.dispose();
      } catch (_) {}
    }
  }

  void _onAudioControllerUpdate() {
    final ctrl = _activeAudioController;
    if (ctrl == null || !mounted) return;
    final val = ctrl.value;
    final pos = val.position;
    final dur = val.duration;
    final playing = val.isPlaying;

    if (dur.inMilliseconds > 0 &&
        pos.inMilliseconds > 0 &&
        pos.inMilliseconds >= dur.inMilliseconds - 120 &&
        !playing) {
      ctrl.seekTo(Duration.zero);
      setState(() {
        _isAudioPlaying = false;
        _audioPosition = Duration.zero;
        _audioDuration = dur;
      });
      return;
    }

    if (_isAudioPlaying != playing ||
        (_audioPosition.inMilliseconds - pos.inMilliseconds).abs() >= 120 ||
        _audioDuration != dur) {
      setState(() {
        _isAudioPlaying = playing;
        _audioPosition = pos;
        if (dur.inMilliseconds > 0) {
          _audioDuration = dur;
        }
      });
    }
  }

  String _messageAudioKey(ChatMessage m, _OptimisticMessage? opt) {
    if (m.id.isNotEmpty) return m.id;
    if (opt != null) return opt.tempId;
    return '${m.senderId}_${m.createdAt.microsecondsSinceEpoch}';
  }

  Future<void> _toggleVoicePlayback(
    ChatMessage m,
    _OptimisticMessage? opt,
  ) async {
    final key = _messageAudioKey(m, opt);
    final localAudioFile = opt?.localAudioFile ??
        (m.id.isNotEmpty ? _localAudioFilesByServerId[m.id] : null);
    final audioUrl = m.resolvedAudioUrl.isNotEmpty
        ? m.resolvedAudioUrl
        : (opt?.uploadedAudioUrl ?? '');

    if (_activePlayingMessageKey == key && _activeAudioController != null) {
      final ctrl = _activeAudioController!;
      if (ctrl.value.isPlaying) {
        await ctrl.pause();
        if (mounted) setState(() => _isAudioPlaying = false);
      } else {
        if (ctrl.value.duration.inMilliseconds > 0 &&
            ctrl.value.position >= ctrl.value.duration) {
          await ctrl.seekTo(Duration.zero);
        }
        await ctrl.play();
        if (mounted) setState(() => _isAudioPlaying = true);
      }
      return;
    }

    await _stopAudioPlayback();
    final int currentGeneration = ++_audioPlaybackGeneration;

    final hasLocalFile = localAudioFile != null &&
        await localAudioFile.exists() &&
        await localAudioFile.length() > 0;
    if (!hasLocalFile && audioUrl.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Audio file is unavailable.'),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
      return;
    }

    if (!mounted || currentGeneration != _audioPlaybackGeneration) return;

    final fallbackDurationSec =
        m.audioDurationSec ?? opt?.audioDurationSec ?? 0;
    setState(() {
      _activePlayingMessageKey = key;
      _isAudioLoading = true;
      _isAudioPlaying = false;
      _audioPosition = Duration.zero;
      _audioDuration = Duration(seconds: fallbackDurationSec);
    });

    try {
      final VideoPlayerController controller = hasLocalFile
          ? VideoPlayerController.file(localAudioFile!)
          : VideoPlayerController.networkUrl(Uri.parse(audioUrl));

      _activeAudioController = controller;
      await controller.initialize();

      if (!mounted ||
          currentGeneration != _audioPlaybackGeneration ||
          _activePlayingMessageKey != key) {
        await controller.dispose();
        return;
      }

      await controller.setVolume(1.0);
      controller.addListener(_onAudioControllerUpdate);
      final initializedDuration = controller.value.duration;
      await controller.play();

      if (mounted &&
          currentGeneration == _audioPlaybackGeneration &&
          _activePlayingMessageKey == key) {
        setState(() {
          _isAudioLoading = false;
          _isAudioPlaying = true;
          if (initializedDuration.inMilliseconds > 0) {
            _audioDuration = initializedDuration;
          }
        });
      }
    } catch (e) {
      debugPrint('[GamerChatScreen] Audio playback error: $e');
      if (currentGeneration == _audioPlaybackGeneration) {
        await _stopAudioPlayback();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Unable to play voice message.'),
              backgroundColor: Color(0xFFFF4655),
            ),
          );
        }
      }
    }
  }

  Future<void> _seekVoicePlayback(
    ChatMessage m,
    _OptimisticMessage? opt,
    double normalizedValue,
  ) async {
    final key = _messageAudioKey(m, opt);
    if (_activePlayingMessageKey != key || _activeAudioController == null) {
      return;
    }
    final ctrl = _activeAudioController!;
    final totalMs = _audioDuration.inMilliseconds > 0
        ? _audioDuration.inMilliseconds
        : ((m.audioDurationSec ?? opt?.audioDurationSec ?? 0) * 1000);
    if (totalMs <= 0) return;
    final targetMs = (normalizedValue.clamp(0.0, 1.0) * totalMs).round();
    final targetDuration = Duration(milliseconds: targetMs);
    await ctrl.seekTo(targetDuration);
    if (mounted) setState(() => _audioPosition = targetDuration);
  }

  String _formatSecondsAsClock(int totalSeconds) {
    final safe = totalSeconds < 0 ? 0 : totalSeconds;
    final mins = safe ~/ 60;
    final secs = safe % 60;
    return '$mins:${secs.toString().padLeft(2, '0')}';
  }

  Future<bool> _ensureMicPermission() async {
    try {
      final hasPerm = await _voiceRecorderChannel.invokeMethod<bool>(
        'hasMicPermission',
      );
      if (hasPerm == true) return true;

      final granted = await _voiceRecorderChannel.invokeMethod<bool>(
        'requestMicPermission',
      );
      if (granted == true) return true;

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Microphone permission denied. Please allow microphone access to send voice messages.',
            ),
            backgroundColor: Color(0xFFFF4655),
            duration: Duration(seconds: 3),
          ),
        );
      }
      return false;
    } on MissingPluginException {
      return true;
    } catch (e) {
      debugPrint('[GamerChatScreen] Mic permission check error: $e');
      return false;
    }
  }

  Future<void> _startVoiceRecording() async {
    if (_isRecordingVoice || _isStoppingOrStartingVoice) return;

    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final sourceUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
    final myUid = _effectiveMyId.isNotEmpty ? _effectiveMyId : sourceUid;
    if (myUid.isEmpty) return;

    final targetOtherId = _isGroupChat
        ? _activeGroupChat!.groupUuid
        : (_effectiveOtherId.isNotEmpty
            ? _effectiveOtherId
            : widget.otherUserId);

    if (_isGroupChat) {
      if (!_isUserMemberOfCurrentGroup(myUid)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Send a join request and get approved to send voice messages in this group.',
            ),
            backgroundColor: Color(0xFFFF8A00),
          ),
        );
        return;
      }
    } else {
      if (_myAliases.any((a) => a.toLowerCase() == targetOtherId.toLowerCase()) ||
          myUid.toLowerCase() == targetOtherId.toLowerCase()) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('cannot_message_self'.tr()),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
        return;
      }

      if (!_otherUserAllowDirectMessages) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_dmBlockedReason),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
        return;
      }
    }

    _isStoppingOrStartingVoice = true;
    try {
      await _stopAudioPlayback();

      final permitted = await _ensureMicPermission();
      if (!permitted) return;

      final tempDir = await getTemporaryDirectory();
      final ts = DateTime.now().millisecondsSinceEpoch;
      final outputPath = '${tempDir.path}/voice_msg_$ts.m4a';

      try {
        await _recorder.start(
          const RecordConfig(
            encoder: AudioEncoder.aacLc,
            sampleRate: 44100,
            bitRate: 128000,
            numChannels: 1,
          ),
          path: outputPath,
        );
        _activeRecordingPath = outputPath;
      } catch (e) {
        debugPrint('[GamerChatScreen] Failed to start voice recorder: $e');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Unable to start microphone recording.'),
              backgroundColor: Color(0xFFFF4655),
            ),
          );
        }
        return;
      }

      if (!mounted) return;
      _recordingTimer?.cancel();
      setState(() {
        _isRecordingVoice = true;
        _recordingElapsedSec = 0;
      });

      _recordingTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted || !_isRecordingVoice) {
          timer.cancel();
          return;
        }
        final nextSec = _recordingElapsedSec + 1;
        setState(() => _recordingElapsedSec = nextSec);
        if (nextSec >= _maxVoiceDurationSec) {
          timer.cancel();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Maximum voice message length (2:00) reached. Sending clip...',
                ),
                backgroundColor: neonBlue,
                duration: Duration(seconds: 2),
              ),
            );
          }
          unawaited(_finishAndSendVoiceRecording());
        }
      });
    } finally {
      _isStoppingOrStartingVoice = false;
    }
  }

  Future<void> _cancelVoiceRecording({bool showToast = false}) async {
    if (!_isRecordingVoice && _activeRecordingPath == null) return;
    _recordingTimer?.cancel();
    _recordingTimer = null;

    final pathToClean = _activeRecordingPath;
    _activeRecordingPath = null;

    if (mounted) {
      setState(() {
        _isRecordingVoice = false;
        _recordingElapsedSec = 0;
      });
    }

    try {
      await _recorder.cancel();
    } catch (_) {}

    if (pathToClean != null && pathToClean.isNotEmpty) {
      try {
        final f = File(pathToClean);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }

    if (showToast && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Voice recording discarded.'),
          duration: Duration(seconds: 1),
        ),
      );
    }
  }

  Future<void> _finishAndSendVoiceRecording() async {
    if (!_isRecordingVoice || _isStoppingOrStartingVoice) return;
    _isStoppingOrStartingVoice = true;

    _recordingTimer?.cancel();
    _recordingTimer = null;

    final durationSec = _recordingElapsedSec;
    final recordedPath = _activeRecordingPath;
    _activeRecordingPath = null;

    if (mounted) {
      setState(() {
        _isRecordingVoice = false;
        _recordingElapsedSec = 0;
      });
    }

    try {
      if (durationSec < _minVoiceDurationSec) {
        try {
          await _recorder.cancel();
        } catch (_) {}
        if (recordedPath != null && recordedPath.isNotEmpty) {
          try {
            final f = File(recordedPath);
            if (await f.exists()) await f.delete();
          } catch (_) {}
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Voice message is too short (minimum 1 second). Hold or record a little longer.',
              ),
              backgroundColor: Color(0xFFFF4655),
              duration: Duration(seconds: 2),
            ),
          );
        }
        return;
      }

      final clampedDurationSec =
          durationSec.clamp(_minVoiceDurationSec, _maxVoiceDurationSec);

      // Ensure await recorder.stop() completes fully before accessing the file
      final String? stoppedPath = await _recorder.stop();
      final String resolvedPath =
          (stoppedPath != null && stoppedPath.trim().isNotEmpty)
              ? stoppedPath.trim()
              : (recordedPath ?? '').trim();

      if (resolvedPath.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Voice recording could not be saved.'),
              backgroundColor: Color(0xFFFF4655),
            ),
          );
        }
        return;
      }

      final File audioFile = File(resolvedPath);
      final bool fileExists = await audioFile.exists();
      final int fileLength = fileExists ? await audioFile.length() : 0;
      if (!fileExists || fileLength <= 0) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Recorded audio file is empty or missing.'),
              backgroundColor: Color(0xFFFF4655),
            ),
          );
        }
        return;
      }

      final Uint8List audioBytes = await audioFile.readAsBytes();
      if (audioBytes.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Recorded audio bytes are empty.'),
              backgroundColor: Color(0xFFFF4655),
            ),
          );
        }
        return;
      }

      final myAuthUid = _authService.currentUid ?? '';
      final myGamerUid = _authService.currentGamer?.uid ?? '';
      final sourceUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
      final myUid = _effectiveMyId.isNotEmpty ? _effectiveMyId : sourceUid;
      if (myUid.isEmpty) return;

      final targetOtherId = _isGroupChat
          ? _activeGroupChat!.groupUuid
          : (_effectiveOtherId.isNotEmpty
              ? _effectiveOtherId
              : widget.otherUserId);

      final replyTarget = _replyingToMessage;
      final replyToId = replyTarget?.id;
      final replyToText =
          replyTarget != null ? _resolveReplySnippetText(replyTarget) : null;
      final replyToSenderId = replyTarget?.senderId;
      final replyToSenderName = replyTarget != null
          ? _resolveReplySenderName(replyTarget, myUid)
          : null;
      final replyToImageUrl =
          (replyTarget != null && replyTarget.resolvedImageUrl.isNotEmpty)
              ? replyTarget.resolvedImageUrl
              : null;

      final nowLocal = DateTime.now();
      final seq = ++_tempIdCounter;
      final tempId = 'temp_aud_${nowLocal.microsecondsSinceEpoch}_$seq';
      final clientMsgId = 'gmsg_${nowLocal.microsecondsSinceEpoch}_$seq';
      final currentGamer = _authService.currentGamer;
      final myMember = _activeGroupChat?.findMember(myUid);
      final senderName = (currentGamer != null &&
              currentGamer.displayName.trim().isNotEmpty)
          ? currentGamer.displayName.trim()
          : (myMember?.displayName.isNotEmpty == true
              ? myMember!.displayName
              : (currentGamer?.username ?? 'Gamer'));
      final senderAvatar = DirectMessageService.normalizeAvatarUrl(
        (currentGamer?.photoUrl.trim().isNotEmpty == true)
            ? currentGamer!.photoUrl
            : myMember?.avatarUrl,
      );
      final optimisticMsg = ChatMessage(
        id: tempId,
        senderId: myUid,
        receiverId: targetOtherId,
        message: '🎤 Voice message (${_formatSecondsAsClock(clampedDurationSec)})',
        messageType: 'audio',
        audioDurationSec: clampedDurationSec,
        createdAt: nowLocal,
        isRead: false,
        replyToId: replyToId,
        replyToText: replyToText,
        replyToSenderId: replyToSenderId,
        replyToSenderName: replyToSenderName,
        replyToImageUrl: replyToImageUrl,
        groupId: _activeGroupChat?.id,
        groupMessageId: _isGroupChat ? clientMsgId : null,
        senderName: _isGroupChat ? senderName : null,
        senderAvatar: _isGroupChat ? senderAvatar : null,
      );

      final entry = _OptimisticMessage(
        tempId: tempId,
        message: optimisticMsg,
        localAudioFile: audioFile,
        localAudioBytes: audioBytes,
        audioDurationSec: clampedDurationSec,
        isSending: true,
      );

      if (!mounted) return;
      setState(() {
        _replyingToMessage = null;
        _optimisticMessages.add(entry);
      });
      if (_isGroupChat && _activeGroupChat != null) {
        _groupService.addOptimisticGroupMessage(
          group: _activeGroupChat!,
          optimisticMessage: optimisticMsg,
        );
      }
      _scrollToBottom();

      unawaited(_persistOptimisticMessage(entry, myUid, targetOtherId));
    } finally {
      _isStoppingOrStartingVoice = false;
    }
  }

  Future<void> _markAsRead() async {
    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final myUid = _effectiveMyId.isNotEmpty
        ? _effectiveMyId
        : (myGamerUid.isNotEmpty ? myGamerUid : myAuthUid);
    if (myUid.isEmpty) return;
    if (_isGroupChat) {
      if (_activeGroupChat != null) {
        await _groupService.markGroupAsRead(
          groupId: _activeGroupChat!.id,
          currentUserId: myUid,
        );
      }
      return;
    }
    await _dmService.markAsRead(
      currentUserId: myUid,
      otherUserId:
          _effectiveOtherId.isNotEmpty ? _effectiveOtherId : widget.otherUserId,
    );
  }

  void _scrollToBottom({bool animate = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      final target = _scrollController.position.maxScrollExtent + 200;
      if (animate) {
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      } else {
        _scrollController.jumpTo(target);
      }
    });
  }

  bool _isMessageFromMe(String senderId, String myUid) {
    final sLower = senderId.toLowerCase();
    return _myAliases.any((a) => a.toLowerCase() == sLower) ||
        sLower == _effectiveMyId.toLowerCase() ||
        sLower == myUid.toLowerCase() ||
        sLower == SupabaseService.toUuid(myUid).toLowerCase();
  }

  ChatMessage _applyOptimisticReactions(ChatMessage msg) {
    if (msg.id.isEmpty) return msg;
    final override = _optimisticReactionsByMsgId[msg.id];
    if (override == null) return msg;
    return msg.copyWith(reactions: override);
  }

  String _normalizeMediaUrlForMatch(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return '';
    final qIdx = trimmed.indexOf('?');
    return qIdx > 0 ? trimmed.substring(0, qIdx) : trimmed;
  }

  List<ChatMessage> _mergeMessagesWithOptimistic(
    List<ChatMessage> serverMessages,
    String myUid,
  ) {
    final filteredServer = serverMessages
        .where((m) => m.id.isEmpty || !_deletedMessageIds.contains(m.id))
        .map(_applyOptimisticReactions)
        .toList();

    if (_optimisticMessages.isEmpty) {
      return filteredServer;
    }

    final confirmedServerIds = <String>{};
    final confirmedServerGroupMsgIds = <String>{};
    for (final m in filteredServer) {
      final idClean = m.id.trim().toLowerCase();
      final isConfirmedDbId = idClean.isNotEmpty &&
          !idClean.startsWith('temp_') &&
          !idClean.startsWith('gmsg_');
      if (isConfirmedDbId) {
        confirmedServerIds.add(idClean);
        if (m.groupMessageId != null && m.groupMessageId!.trim().isNotEmpty) {
          confirmedServerGroupMsgIds.add(
            m.groupMessageId!.trim().toLowerCase(),
          );
        }
      }
    }

    final matchedServerIndices = <int>{};
    final remainingOptimistic = <ChatMessage>[];
    final activeOptTempIds = <String>{};
    final activeOptGroupMsgIds = <String>{};

    for (final opt in List<_OptimisticMessage>.from(_optimisticMessages)) {
      if (_deletedMessageIds.contains(opt.tempId) ||
          (opt.serverId != null && _deletedMessageIds.contains(opt.serverId))) {
        _optimisticMessages.removeWhere((item) => item.tempId == opt.tempId);
        continue;
      }

      final optGroupMsgId =
          (opt.message.groupMessageId ?? '').trim().toLowerCase();
      final isConfirmedInServerList = !opt.isSending &&
          !opt.hasFailed &&
          ((opt.serverId != null &&
                  opt.serverId!.isNotEmpty &&
                  (confirmedServerIds.contains(opt.serverId!.toLowerCase()) ||
                      confirmedServerGroupMsgIds
                          .contains(opt.serverId!.toLowerCase()))) ||
              (optGroupMsgId.isNotEmpty &&
                  (confirmedServerGroupMsgIds.contains(optGroupMsgId) ||
                      confirmedServerIds.contains(optGroupMsgId))));

      if (isConfirmedInServerList) {
        final effectiveServerKey = (opt.serverId != null &&
                opt.serverId!.isNotEmpty)
            ? opt.serverId!
            : opt.message.groupMessageId!;
        if (opt.localAudioFile != null) {
          _localAudioFilesByServerId[effectiveServerKey] = opt.localAudioFile!;
        }
        if (opt.localImageFile != null) {
          _localImageFilesByServerId[effectiveServerKey] = opt.localImageFile!;
        }
        if (_activePlayingMessageKey == opt.tempId) {
          _activePlayingMessageKey = effectiveServerKey;
        }
        _optimisticMessages.removeWhere((item) => item.tempId == opt.tempId);
        continue;
      }

      if (!opt.hasFailed && !opt.isSending) {
        int matchedIndex = -1;
        final optImgUrl = _normalizeMediaUrlForMatch(
          opt.message.resolvedImageUrl.isNotEmpty
              ? opt.message.resolvedImageUrl
              : (opt.uploadedImageUrl ?? ''),
        );
        final optAudioUrl = _normalizeMediaUrlForMatch(
          opt.message.resolvedAudioUrl.isNotEmpty
              ? opt.message.resolvedAudioUrl
              : (opt.uploadedAudioUrl ?? ''),
        );
        final optAudioDur =
            opt.audioDurationSec ?? opt.message.audioDurationSec;

        for (int i = filteredServer.length - 1; i >= 0; i--) {
          if (matchedServerIndices.contains(i)) continue;
          final srv = filteredServer[i];
          final srvIdLower = srv.id.trim().toLowerCase();
          if (srvIdLower.isEmpty ||
              srvIdLower.startsWith('temp_') ||
              srvIdLower.startsWith('gmsg_')) {
            continue;
          }
          if (!_isMessageFromMe(srv.senderId, myUid)) continue;
          final srvImgUrl = _normalizeMediaUrlForMatch(srv.resolvedImageUrl);
          final srvAudioUrl = _normalizeMediaUrlForMatch(srv.resolvedAudioUrl);

          final isSameImage = optImgUrl.isNotEmpty &&
              srvImgUrl.isNotEmpty &&
              srvImgUrl == optImgUrl;
          final isSameAudioByUrl = optAudioUrl.isNotEmpty &&
              srvAudioUrl.isNotEmpty &&
              srvAudioUrl == optAudioUrl;
          final isSameAudioByMeta = opt.isAudioMessage &&
              (srv.hasAudio || srv.messageType == 'audio') &&
              (optAudioDur == null ||
                  srv.audioDurationSec == null ||
                  srv.audioDurationSec == optAudioDur);
          final isSameAudio = isSameAudioByUrl || isSameAudioByMeta;
          final isSameText = !opt.isImageMessage &&
              !opt.isAudioMessage &&
              srvImgUrl.isEmpty &&
              srvAudioUrl.isEmpty &&
              srv.message.trim().isNotEmpty &&
              srv.message.trim() == opt.message.message.trim();
          if (!isSameText && !isSameImage && !isSameAudio) continue;
          final diffSeconds =
              srv.createdAt.difference(opt.message.createdAt).inSeconds.abs();
          if (diffSeconds <= 45) {
            matchedIndex = i;
            break;
          }
        }
        if (matchedIndex != -1) {
          final matchedSrv = filteredServer[matchedIndex];
          if (matchedSrv.id.isNotEmpty) {
            if (opt.localAudioFile != null) {
              _localAudioFilesByServerId[matchedSrv.id] = opt.localAudioFile!;
            }
            if (opt.localImageFile != null) {
              _localImageFilesByServerId[matchedSrv.id] = opt.localImageFile!;
            }
            final existingReaction = _optimisticReactionsByMsgId[opt.tempId];
            if (existingReaction != null) {
              _optimisticReactionsByMsgId[matchedSrv.id] = existingReaction;
            }
            if (_activePlayingMessageKey == opt.tempId) {
              _activePlayingMessageKey = matchedSrv.id;
            }
          }
          matchedServerIndices.add(matchedIndex);
          _optimisticMessages.removeWhere((item) => item.tempId == opt.tempId);
          continue;
        }
      }

      activeOptTempIds.add(opt.tempId.toLowerCase());
      if (opt.serverId != null && opt.serverId!.isNotEmpty) {
        activeOptTempIds.add(opt.serverId!.toLowerCase());
      }
      if (optGroupMsgId.isNotEmpty) {
        activeOptGroupMsgIds.add(optGroupMsgId);
      }
      remainingOptimistic.add(_applyOptimisticReactions(opt.displayMessage));
    }

    if (remainingOptimistic.isEmpty) {
      return filteredServer;
    }

    final deduplicatedServer = filteredServer.where((m) {
      final idLow = m.id.trim().toLowerCase();
      final gmsgLow = (m.groupMessageId ?? '').trim().toLowerCase();
      if (idLow.isNotEmpty && activeOptTempIds.contains(idLow)) return false;
      if (gmsgLow.isNotEmpty && activeOptGroupMsgIds.contains(gmsgLow)) {
        return false;
      }
      return true;
    }).toList();

    final combined = <ChatMessage>[
      ...deduplicatedServer,
      ...remainingOptimistic,
    ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return combined;
  }

  _OptimisticMessage? _findOptimisticForMessage(ChatMessage m) {
    final msgGmsgId = (m.groupMessageId ?? '').trim().toLowerCase();
    for (final opt in _optimisticMessages) {
      if (opt.tempId == m.id ||
          (opt.serverId != null &&
              opt.serverId!.isNotEmpty &&
              opt.serverId == m.id) ||
          (msgGmsgId.isNotEmpty &&
              (opt.message.groupMessageId ?? '').trim().toLowerCase() ==
                  msgGmsgId)) {
        return opt;
      }
    }
    return null;
  }

  String _resolveReplySenderName(ChatMessage target, String myUid) {
    if (_isMessageFromMe(target.senderId, myUid)) return 'You';
    if (_isGroupChat) {
      final profile =
          _groupService.resolveSenderProfileSync(target, _activeGroupChat!);
      return (profile['name'] ?? '').trim().isNotEmpty
          ? profile['name']!.trim()
          : 'Member';
    }
    return widget.otherUserName;
  }

  String _resolveReplySnippetText(ChatMessage target) {
    if (target.hasAudio || target.messageType == 'audio') {
      final durLabel = target.formattedAudioDuration;
      return durLabel.isNotEmpty
          ? '🎤 Voice message ($durLabel)'
          : '🎤 Voice message';
    }
    final cleanText = target.message.trim();
    final imgUrl = target.resolvedImageUrl;
    final audUrl = target.resolvedAudioUrl;
    if (cleanText.isNotEmpty &&
        cleanText != imgUrl &&
        cleanText != audUrl &&
        !cleanText.startsWith('http://') &&
        !cleanText.startsWith('https://')) {
      return cleanText;
    }
    if (target.hasImage) return '📷 Photo';
    return cleanText;
  }

  void _startReplyToMessage(ChatMessage m) {
    setState(() => _replyingToMessage = m);
    _inputFocusNode.requestFocus();
  }

  void _cancelReply() {
    if (_replyingToMessage == null) return;
    setState(() => _replyingToMessage = null);
  }

  Future<void> _toggleReaction(ChatMessage m, String emoji) async {
    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final sourceUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
    final myUid = _effectiveMyId.isNotEmpty ? _effectiveMyId : sourceUid;
    if (myUid.isEmpty) return;

    final currentReactions = <String, List<String>>{};
    final baseMap = _optimisticReactionsByMsgId[m.id] ?? m.reactions;
    baseMap.forEach((k, v) {
      currentReactions[k] = List<String>.from(v);
    });

    final myAliasesLower = <String>{
      myUid.toLowerCase(),
      SupabaseService.toUuid(myUid).toLowerCase(),
      ..._myAliases.map((a) => a.toLowerCase()),
    };

    final existingUsers = currentReactions[emoji] ?? <String>[];
    final alreadyReactedWithSame =
        existingUsers.any((u) => myAliasesLower.contains(u.toLowerCase()));

    for (final key in currentReactions.keys.toList()) {
      currentReactions[key]!.removeWhere(
        (u) => myAliasesLower.contains(u.toLowerCase()),
      );
      if (currentReactions[key]!.isEmpty) {
        currentReactions.remove(key);
      }
    }

    if (!alreadyReactedWithSame) {
      currentReactions.putIfAbsent(emoji, () => <String>[]).add(myUid);
    }

    final opt = _findOptimisticForMessage(m);
    setState(() {
      if (m.id.isNotEmpty) {
        _optimisticReactionsByMsgId[m.id] = currentReactions;
      }
      if (opt != null) {
        opt.message = opt.message.copyWith(reactions: currentReactions);
        if (opt.serverId != null && opt.serverId!.isNotEmpty) {
          _optimisticReactionsByMsgId[opt.serverId!] = currentReactions;
        }
      }
    });

    final targetServerId = (opt?.serverId != null && opt!.serverId!.isNotEmpty)
        ? opt.serverId!
        : m.id;
    final hasGroupMsgId = (m.groupMessageId ?? '').trim().isNotEmpty;
    if ((targetServerId.isEmpty || targetServerId.startsWith('temp_')) &&
        !(_isGroupChat && hasGroupMsgId)) {
      return;
    }

    if (_isGroupChat && _activeGroupChat != null) {
      await _groupService.toggleGroupMessageReaction(
        group: _activeGroupChat!,
        message: m.copyWith(
          id: targetServerId,
          groupId: m.groupId ?? _activeGroupChat!.id,
          reactions: baseMap,
        ),
        emoji: emoji,
        currentUserId: myUid,
      );
      return;
    }

    await _dmService.toggleMessageReaction(
      message: m.copyWith(id: targetServerId, reactions: baseMap),
      emoji: emoji,
      currentUserId: myUid,
    );
  }

  Future<void> _sendMessage() async {
    final text = _messageController.text.trim();
    if (text.isEmpty) return;

    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final sourceUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
    final myUid = _effectiveMyId.isNotEmpty ? _effectiveMyId : sourceUid;
    if (myUid.isEmpty) return;

    final targetOtherId = _isGroupChat
        ? _activeGroupChat!.groupUuid
        : (_effectiveOtherId.isNotEmpty
            ? _effectiveOtherId
            : widget.otherUserId);

    if (_isGroupChat) {
      if (!_isUserMemberOfCurrentGroup(myUid)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Send a join request and get approved to send messages in this group.',
            ),
            backgroundColor: Color(0xFFFF8A00),
          ),
        );
        return;
      }
    } else {
      if (_myAliases.any((a) => a.toLowerCase() == targetOtherId.toLowerCase()) ||
          myUid.toLowerCase() == targetOtherId.toLowerCase()) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('cannot_message_self'.tr()),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
        return;
      }

      if (!_otherUserAllowDirectMessages) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_dmBlockedReason),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
        return;
      }
    }

    final replyTarget = _replyingToMessage;
    final replyToId = replyTarget?.id;
    final replyToText =
        replyTarget != null ? _resolveReplySnippetText(replyTarget) : null;
    final replyToSenderId = replyTarget?.senderId;
    final replyToSenderName = replyTarget != null
        ? _resolveReplySenderName(replyTarget, myUid)
        : null;
    final replyToImageUrl =
        (replyTarget != null && replyTarget.resolvedImageUrl.isNotEmpty)
            ? replyTarget.resolvedImageUrl
            : null;

    final nowLocal = DateTime.now();
    final seq = ++_tempIdCounter;
    final tempId = 'temp_${nowLocal.microsecondsSinceEpoch}_$seq';
    final clientMsgId = 'gmsg_${nowLocal.microsecondsSinceEpoch}_$seq';
    final currentGamer = _authService.currentGamer;
    final myMember = _activeGroupChat?.findMember(myUid);
    final senderName = (currentGamer != null &&
            currentGamer.displayName.trim().isNotEmpty)
        ? currentGamer.displayName.trim()
        : (myMember?.displayName.isNotEmpty == true
            ? myMember!.displayName
            : (currentGamer?.username ?? 'Gamer'));
    final senderAvatar = DirectMessageService.normalizeAvatarUrl(
      (currentGamer?.photoUrl.trim().isNotEmpty == true)
          ? currentGamer!.photoUrl
          : myMember?.avatarUrl,
    );
    final optimisticMsg = ChatMessage(
      id: tempId,
      senderId: myUid,
      receiverId: targetOtherId,
      message: text,
      createdAt: nowLocal,
      isRead: false,
      replyToId: replyToId,
      replyToText: replyToText,
      replyToSenderId: replyToSenderId,
      replyToSenderName: replyToSenderName,
      replyToImageUrl: replyToImageUrl,
      groupId: _activeGroupChat?.id,
      groupMessageId: _isGroupChat ? clientMsgId : null,
      senderName: _isGroupChat ? senderName : null,
      senderAvatar: _isGroupChat ? senderAvatar : null,
    );

    final entry = _OptimisticMessage(
      tempId: tempId,
      message: optimisticMsg,
    );

    _messageController.clear();
    setState(() {
      _replyingToMessage = null;
      _optimisticMessages.add(entry);
    });
    if (_isGroupChat && _activeGroupChat != null) {
      _groupService.addOptimisticGroupMessage(
        group: _activeGroupChat!,
        optimisticMessage: optimisticMsg,
      );
    }
    _scrollToBottom();

    unawaited(_persistOptimisticMessage(entry, myUid, targetOtherId));
  }

  Future<void> _pickAndSendImage() async {
    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final sourceUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
    final myUid = _effectiveMyId.isNotEmpty ? _effectiveMyId : sourceUid;
    if (myUid.isEmpty) return;

    final targetOtherId = _isGroupChat
        ? _activeGroupChat!.groupUuid
        : (_effectiveOtherId.isNotEmpty
            ? _effectiveOtherId
            : widget.otherUserId);

    if (_isGroupChat) {
      if (!_isUserMemberOfCurrentGroup(myUid)) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Send a join request and get approved to share photos in this group.',
            ),
            backgroundColor: Color(0xFFFF8A00),
          ),
        );
        return;
      }
    } else {
      if (_myAliases.any((a) => a.toLowerCase() == targetOtherId.toLowerCase()) ||
          myUid.toLowerCase() == targetOtherId.toLowerCase()) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('cannot_message_self'.tr()),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
        return;
      }

      if (!_otherUserAllowDirectMessages) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_dmBlockedReason),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
        return;
      }
    }

    try {
      List<XFile> pickedList = [];
      try {
        pickedList = await _imagePicker.pickMultiImage(
          imageQuality: 82,
          maxWidth: 1600,
        );
      } catch (_) {
        final single = await _imagePicker.pickImage(
          source: ImageSource.gallery,
          imageQuality: 82,
          maxWidth: 1600,
        );
        if (single != null) pickedList = [single];
      }

      if (pickedList.isEmpty) return;

      if (pickedList.length > 10) {
        pickedList = pickedList.take(10).toList();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'You can send up to 10 images at once. Sending the first 10 images.',
              ),
              backgroundColor: neonBlue,
              duration: Duration(seconds: 3),
            ),
          );
        }
      }

      final validFiles = <File>[];
      for (final xfile in pickedList) {
        final f = File(xfile.path);
        if (await f.exists()) validFiles.add(f);
      }
      if (validFiles.isEmpty) return;

      final captionText = _messageController.text.trim();
      if (captionText.isNotEmpty) _messageController.clear();

      final replyTarget = _replyingToMessage;
      final replyToId = replyTarget?.id;
      final replyToText =
          replyTarget != null ? _resolveReplySnippetText(replyTarget) : null;
      final replyToSenderId = replyTarget?.senderId;
      final replyToSenderName = replyTarget != null
          ? _resolveReplySenderName(replyTarget, myUid)
          : null;
      final replyToImageUrl =
          (replyTarget != null && replyTarget.resolvedImageUrl.isNotEmpty)
              ? replyTarget.resolvedImageUrl
              : null;

      final baseNow = DateTime.now();
      final batchEntries = <_OptimisticMessage>[];
      final currentGamer = _authService.currentGamer;
      final myMember = _activeGroupChat?.findMember(myUid);
      final senderName = (currentGamer != null &&
              currentGamer.displayName.trim().isNotEmpty)
          ? currentGamer.displayName.trim()
          : (myMember?.displayName.isNotEmpty == true
              ? myMember!.displayName
              : (currentGamer?.username ?? 'Gamer'));
      final senderAvatar = DirectMessageService.normalizeAvatarUrl(
        (currentGamer?.photoUrl.trim().isNotEmpty == true)
            ? currentGamer!.photoUrl
            : myMember?.avatarUrl,
      );

      for (int i = 0; i < validFiles.length; i++) {
        final itemTime = baseNow.add(Duration(milliseconds: i * 15));
        final seq = ++_tempIdCounter;
        final tempId =
            'temp_img_${itemTime.microsecondsSinceEpoch}_$seq';
        final clientMsgId =
            'gmsg_${itemTime.microsecondsSinceEpoch}_$seq';
        final isFirstInBatch = i == 0;
        final optimisticMsg = ChatMessage(
          id: tempId,
          senderId: myUid,
          receiverId: targetOtherId,
          message: isFirstInBatch ? captionText : '',
          messageType: 'image',
          createdAt: itemTime,
          isRead: false,
          replyToId: isFirstInBatch ? replyToId : null,
          replyToText: isFirstInBatch ? replyToText : null,
          replyToSenderId: isFirstInBatch ? replyToSenderId : null,
          replyToSenderName: isFirstInBatch ? replyToSenderName : null,
          replyToImageUrl: isFirstInBatch ? replyToImageUrl : null,
          groupId: _activeGroupChat?.id,
          groupMessageId: _isGroupChat ? clientMsgId : null,
          senderName: _isGroupChat ? senderName : null,
          senderAvatar: _isGroupChat ? senderAvatar : null,
        );

        batchEntries.add(
          _OptimisticMessage(
            tempId: tempId,
            message: optimisticMsg,
            localImageFile: validFiles[i],
            isSending: true,
          ),
        );
      }

      if (!mounted) return;
      setState(() {
        _replyingToMessage = null;
        _optimisticMessages.addAll(batchEntries);
      });
      if (_isGroupChat && _activeGroupChat != null) {
        for (final entry in batchEntries) {
          _groupService.addOptimisticGroupMessage(
            group: _activeGroupChat!,
            optimisticMessage: entry.message,
          );
        }
      }
      _scrollToBottom();

      for (final entry in batchEntries) {
        unawaited(_persistOptimisticMessage(entry, myUid, targetOtherId));
      }
    } catch (e) {
      debugPrint('[GamerChatScreen] Multi-image picker error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not select images.'),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
    }
  }

  Future<void> _persistOptimisticMessage(
    _OptimisticMessage entry,
    String myUid,
    String targetOtherId,
  ) async {
    try {
      String? uploadedImageUrl = entry.uploadedImageUrl;
      String? uploadedAudioUrl = entry.uploadedAudioUrl;

      // 1. Upload local voice recording as raw binary bytes (Uint8List via readAsBytes()) with Content-Type: audio/mp4
      if (entry.localAudioFile != null &&
          (uploadedAudioUrl == null || uploadedAudioUrl.trim().isEmpty)) {
        final File localFile = entry.localAudioFile!;
        final Uint8List? rawAudioBytes =
            (entry.localAudioBytes != null && entry.localAudioBytes!.isNotEmpty)
                ? entry.localAudioBytes
                : (await localFile.exists() && await localFile.length() > 0
                    ? await localFile.readAsBytes()
                    : null);
        uploadedAudioUrl = await _dmService.uploadVoiceMessage(
          file: localFile,
          senderId: myUid,
          audioBytes: rawAudioBytes,
        );
        if (!mounted) return;
        final cleanResolvedAudioUrl = (uploadedAudioUrl ?? '').trim();
        if (cleanResolvedAudioUrl.isEmpty) {
          final detailedUploadError =
              (_dmService.lastSendErrorMessage ?? '').trim();
          final exactErr = detailedUploadError.isNotEmpty
              ? detailedUploadError
              : 'Failed to upload voice file or resolve URL from voice-messages.';
          debugPrint('[GamerChatScreen] Voice upload/URL error: $exactErr');
          setState(() {
            entry.isSending = false;
            entry.hasFailed = true;
            entry.errorMessage = exactErr;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('$exactErr Tap to retry.'),
              backgroundColor: const Color(0xFFFF4655),
              duration: const Duration(seconds: 5),
              action: SnackBarAction(
                label: 'Retry',
                textColor: Colors.white,
                onPressed: () => _retryFailedMessage(entry),
              ),
            ),
          );
          return;
        }

        uploadedAudioUrl = cleanResolvedAudioUrl;
        setState(() {
          entry.uploadedAudioUrl = cleanResolvedAudioUrl;
          entry.message = entry.message.copyWith(
            messageType: 'audio',
            audioUrl: cleanResolvedAudioUrl,
            audioDurationSec:
                entry.audioDurationSec ?? entry.message.audioDurationSec,
            message: entry.message.message.trim().isNotEmpty
                ? entry.message.message.trim()
                : '🎤 Voice message',
          );
        });
      }

      // 2. Upload local image file to Supabase Storage first if this is an image message
      if (entry.localImageFile != null &&
          (uploadedImageUrl == null || uploadedImageUrl.trim().isEmpty)) {
        uploadedImageUrl = await _dmService.uploadChatImage(
          file: entry.localImageFile!,
          senderId: myUid,
        );
        if (!mounted) return;
        if (uploadedImageUrl == null || uploadedImageUrl.trim().isEmpty) {
          final detailedImgErr =
              (_dmService.lastSendErrorMessage ?? '').trim();
          final exactImgErr = detailedImgErr.isNotEmpty
              ? detailedImgErr
              : 'Failed to upload image.';
          debugPrint('[GamerChatScreen] Image upload error: $exactImgErr');
          setState(() {
            entry.isSending = false;
            entry.hasFailed = true;
            entry.errorMessage = exactImgErr;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('$exactImgErr Tap the image to retry.'),
              backgroundColor: const Color(0xFFFF4655),
              action: SnackBarAction(
                label: 'Retry',
                textColor: Colors.white,
                onPressed: () => _retryFailedMessage(entry),
              ),
            ),
          );
          return;
        }
        uploadedImageUrl = uploadedImageUrl.trim();
        setState(() {
          entry.uploadedImageUrl = uploadedImageUrl;
          entry.message = entry.message.copyWith(
            imageUrl: uploadedImageUrl,
            message: entry.message.message.trim().isNotEmpty
                ? entry.message.message.trim()
                : uploadedImageUrl,
          );
        });
      }

      final isAudio =
          (uploadedAudioUrl != null && uploadedAudioUrl.isNotEmpty) ||
              entry.isAudioMessage;
      final isImage =
          !isAudio && (uploadedImageUrl != null && uploadedImageUrl.isNotEmpty);

      final ChatMessage? persisted = _isGroupChat
          ? await _groupService.sendGroupMessageReturningRecord(
              group: _activeGroupChat!,
              senderId: myUid,
              message: entry.message.message,
              messageType: isAudio ? 'audio' : (isImage ? 'image' : 'text'),
              type: isAudio ? 'audio' : (isImage ? 'image' : 'text'),
              imageUrl: uploadedImageUrl,
              audioUrl: uploadedAudioUrl,
              audioDurationSec:
                  entry.audioDurationSec ?? entry.message.audioDurationSec,
              audioFile: entry.localAudioFile,
              replyToId: entry.message.replyToId,
              replyToText: entry.message.replyToText,
              replyToSenderId: entry.message.replyToSenderId,
              replyToSenderName: entry.message.replyToSenderName,
              replyToImageUrl: entry.message.replyToImageUrl,
              clientCreatedAt: entry.message.createdAt,
              clientMessageId: entry.message.groupMessageId,
            )
          : await _dmService.sendMessageReturningRecord(
              senderId: myUid,
              receiverId: targetOtherId,
              message: entry.message.message,
              messageType: isAudio ? 'audio' : (isImage ? 'image' : 'text'),
              type: isAudio ? 'audio' : (isImage ? 'image' : 'text'),
              imageUrl: uploadedImageUrl,
              audioUrl: uploadedAudioUrl,
              audioDurationSec:
                  entry.audioDurationSec ?? entry.message.audioDurationSec,
              replyToId: entry.message.replyToId,
              replyToText: entry.message.replyToText,
              replyToSenderId: entry.message.replyToSenderId,
              replyToSenderName: entry.message.replyToSenderName,
              replyToImageUrl: entry.message.replyToImageUrl,
              clientCreatedAt: entry.message.createdAt,
              receiverDisplayName: widget.otherUserName,
              receiverPhotoUrl: _otherUserPhoto.isNotEmpty
                  ? _otherUserPhoto
                  : widget.otherUserPhoto,
            );

      if (!mounted) return;

      if (persisted != null) {
        setState(() {
          entry.isSending = false;
          entry.hasFailed = false;
          entry.errorMessage = null;
          final resolvedImg = persisted.resolvedImageUrl.isNotEmpty
              ? persisted.resolvedImageUrl
              : uploadedImageUrl;
          final resolvedAud = persisted.resolvedAudioUrl.isNotEmpty
              ? persisted.resolvedAudioUrl
              : uploadedAudioUrl;
          final resolvedAudDur = persisted.audioDurationSec ??
              entry.audioDurationSec ??
              entry.message.audioDurationSec;
          if (persisted.id.isNotEmpty) {
            if (entry.localAudioFile != null) {
              _localAudioFilesByServerId[persisted.id] = entry.localAudioFile!;
            }
            if (entry.localImageFile != null) {
              _localImageFilesByServerId[persisted.id] = entry.localImageFile!;
            }
            final existingOptimisticReaction =
                _optimisticReactionsByMsgId[entry.tempId];
            if (existingOptimisticReaction != null) {
              _optimisticReactionsByMsgId[persisted.id] =
                  existingOptimisticReaction;
            }
            if (_activePlayingMessageKey == entry.tempId) {
              _activePlayingMessageKey = persisted.id;
            }
            entry.serverId = persisted.id;
            entry.message = entry.message.copyWith(
              id: persisted.id,
              senderId: persisted.senderId.isNotEmpty
                  ? persisted.senderId
                  : entry.message.senderId,
              receiverId: persisted.receiverId.isNotEmpty
                  ? persisted.receiverId
                  : entry.message.receiverId,
              messageType: isAudio
                  ? 'audio'
                  : (isImage ? 'image' : persisted.messageType),
              imageUrl: resolvedImg,
              audioUrl: resolvedAud,
              audioDurationSec: resolvedAudDur,
              createdAt: persisted.createdAt,
              groupId: persisted.groupId ?? entry.message.groupId,
              groupMessageId:
                  persisted.groupMessageId ?? entry.message.groupMessageId,
            );
          } else {
            entry.message = entry.message.copyWith(
              messageType: isAudio
                  ? 'audio'
                  : (isImage ? 'image' : entry.message.messageType),
              imageUrl: resolvedImg,
              audioUrl: resolvedAud,
              audioDurationSec: resolvedAudDur,
              groupId: persisted.groupId ?? entry.message.groupId,
              groupMessageId:
                  persisted.groupMessageId ?? entry.message.groupMessageId,
            );
          }
        });
        if (!_isGroupChat) {
          unawaited(_fetchOtherUserStatus());
        }
      } else {
        final detailedError = (_dmService.lastSendErrorMessage ?? '').trim();
        final isLockedByDb =
            detailedError.toLowerCase().contains('direct messages are locked');
        final exactErr = isLockedByDb
            ? 'Direct messages are locked for this user.'
            : (detailedError.isNotEmpty
                ? detailedError
                : (entry.isAudioMessage
                    ? 'Failed to insert voice message into public.messages.'
                    : 'Failed to send message.'));
        debugPrint('[GamerChatScreen] Message DB insert error: $exactErr');
        setState(() {
          entry.isSending = false;
          entry.hasFailed = true;
          entry.errorMessage = exactErr;
          if (isLockedByDb) {
            _theyLockedMe = true;
            _otherUserAllowDirectMessages = false;
            _dmBlockedReason = 'Direct messages are locked for this user.';
          }
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isLockedByDb ? exactErr : '$exactErr Tap the message to retry.',
            ),
            backgroundColor: const Color(0xFFFF4655),
            duration: const Duration(seconds: 5),
            action: isLockedByDb
                ? null
                : SnackBarAction(
                    label: 'Retry',
                    textColor: Colors.white,
                    onPressed: () => _retryFailedMessage(entry),
                  ),
          ),
        );
      }
    } catch (e, st) {
      final isLockedByDb = DmLockService.isDmLockedError(e);
      final exactErr = isLockedByDb
          ? 'Direct messages are locked for this user.'
          : 'Unexpected error: $e';
      debugPrint(
          '[GamerChatScreen] _persistOptimisticMessage exception: $e\n$st');
      if (!mounted) return;
      setState(() {
        entry.isSending = false;
        entry.hasFailed = true;
        entry.errorMessage = exactErr;
        if (isLockedByDb) {
          _theyLockedMe = true;
          _otherUserAllowDirectMessages = false;
          _dmBlockedReason = 'Direct messages are locked for this user.';
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isLockedByDb ? exactErr : '$exactErr Tap the message to retry.',
          ),
          backgroundColor: const Color(0xFFFF4655),
          duration: const Duration(seconds: 5),
          action: isLockedByDb
              ? null
              : SnackBarAction(
                  label: 'Retry',
                  textColor: Colors.white,
                  onPressed: () => _retryFailedMessage(entry),
                ),
        ),
      );
    }
  }

  Future<void> _retryFailedMessage(_OptimisticMessage entry) async {
    if (entry.isSending) return;
    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final sourceUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
    final myUid = _effectiveMyId.isNotEmpty ? _effectiveMyId : sourceUid;
    final targetOtherId = _isGroupChat
        ? _activeGroupChat!.groupUuid
        : (_effectiveOtherId.isNotEmpty
            ? _effectiveOtherId
            : widget.otherUserId);

    setState(() {
      entry.isSending = true;
      entry.hasFailed = false;
      entry.errorMessage = null;
    });

    await _persistOptimisticMessage(entry, myUid, targetOtherId);
  }

  Future<void> _deleteMessage(ChatMessage message) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.delete_forever_rounded, color: Color(0xFFFF4655)),
            const SizedBox(width: 8),
            Text(
              'Delete Message for You?',
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontWeight: FontWeight.bold,
                fontSize: 16,
              ),
            ),
          ],
        ),
        content: Text(
          _isGroupChat
              ? 'This message will only be removed from your view. Other group members will still see it.'
              : 'This message will only be removed from your view. The other person will still see it.',
          style: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text('Cancel',
                style: TextStyle(color: ThemeService.textSecondary)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete for Me',
                style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      final msgId = message.id;
      final opt = _findOptimisticForMessage(message);

      setState(() {
        if (msgId.isNotEmpty) _deletedMessageIds.add(msgId);
        if ((message.groupMessageId ?? '').isNotEmpty) {
          _deletedMessageIds.add(message.groupMessageId!);
        }
        if (opt != null) {
          _deletedMessageIds.add(opt.tempId);
          if (opt.serverId != null && opt.serverId!.isNotEmpty) {
            _deletedMessageIds.add(opt.serverId!);
          }
          _optimisticMessages.removeWhere((item) => item.tempId == opt.tempId);
        }
      });

      final serverTargetId = (opt?.serverId != null && opt!.serverId!.isNotEmpty)
          ? opt.serverId!
          : (!msgId.startsWith('temp_') ? msgId : '');

      if (_isGroupChat && _activeGroupChat != null) {
        await _groupService.hideGroupMessageForMe(
          groupId: _activeGroupChat!.id,
          messageId: serverTargetId.isNotEmpty ? serverTargetId : msgId,
          secondaryMessageId: message.groupMessageId,
          currentUserId: _effectiveMyId,
        );
      } else if (serverTargetId.isNotEmpty) {
        await _dmService.deleteMessage(
          serverTargetId,
          userId: _effectiveMyId,
          partnerId: _effectiveOtherId,
        );
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Message removed for you'),
            backgroundColor: Color(0xFF2E7D32),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      debugPrint('[GamerChatScreen] Delete message error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not remove this message right now. Please try again.'),
          ),
        );
      }
    }
  }

  bool _isMessageDeletedForEveryone(ChatMessage m) {
    if (m.isDeletedForEveryone) return true;
    if (m.id.isNotEmpty && _deletedForEveryoneIds.contains(m.id)) return true;
    final grpMsgId = (m.groupMessageId ?? '').trim();
    if (grpMsgId.isNotEmpty && _deletedForEveryoneIds.contains(grpMsgId)) {
      return true;
    }
    return false;
  }

  bool _canDeleteForEveryone(ChatMessage m, bool isMyMsg) {
    if (m.isSystemMessage || _isMessageDeletedForEveryone(m)) return false;
    if (_isGroupChat) {
      if (isMyMsg) return true;
      final group = _activeGroupChat;
      if (group != null &&
          group.isGroupAdminOrCreator(_effectiveMyId, _myAliases)) {
        return true;
      }
      return false;
    }
    return isMyMsg;
  }

  Future<void> _deleteMessageForEveryone(ChatMessage message, bool isMyMsg) async {
    if (!_canDeleteForEveryone(message, isMyMsg)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('You do not have permission to delete this message for everyone.'),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.delete_sweep_rounded, color: Color(0xFFFF4655)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Delete for Everyone?',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          _isGroupChat
              ? 'This message will be deleted for all members in this group.'
              : 'This message will be deleted for both you and ${widget.otherUserName.isNotEmpty ? widget.otherUserName : 'this gamer'}.',
          style: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              'Cancel',
              style: TextStyle(color: ThemeService.textSecondary),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(
              'Delete for Everyone',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    final opt = _findOptimisticForMessage(message);
    final serverTargetId = (opt?.serverId != null && opt!.serverId!.isNotEmpty)
        ? opt.serverId!
        : (!message.id.startsWith('temp_') ? message.id : '');
    final grpMsgId = (message.groupMessageId ?? '').trim();

    // If this was only a local unsent/failed optimistic message, just remove it cleanly.
    if (serverTargetId.isEmpty && grpMsgId.isEmpty) {
      setState(() {
        if (message.id.isNotEmpty) _deletedMessageIds.add(message.id);
        if (opt != null) {
          _deletedMessageIds.add(opt.tempId);
          _optimisticMessages.removeWhere((item) => item.tempId == opt.tempId);
        }
      });
      return;
    }

    final trackedKeys = <String>{
      if (message.id.isNotEmpty) message.id,
      if (serverTargetId.isNotEmpty) serverTargetId,
      if (grpMsgId.isNotEmpty) grpMsgId,
    };

    setState(() {
      _deletedForEveryoneIds.addAll(trackedKeys);
      _optimisticReactionsByMsgId.remove(message.id);
      if (opt != null) {
        _optimisticMessages.removeWhere((item) => item.tempId == opt.tempId);
      }
    });

    try {
      final targetMessage = serverTargetId.isNotEmpty
          ? message.copyWith(id: serverTargetId)
          : message;

      bool deletedOk = false;
      if (_isGroupChat && _activeGroupChat != null) {
        deletedOk = await _groupService.deleteGroupMessageForEveryone(
          group: _activeGroupChat!,
          message: targetMessage,
          currentUserId: _effectiveMyId,
        );
      } else {
        deletedOk = await _dmService.deleteMessageForEveryone(
          message: targetMessage,
          currentUserId: _effectiveMyId,
        );
      }

      if (!deletedOk) {
        if (mounted) {
          setState(() {
            _deletedForEveryoneIds.removeAll(trackedKeys);
          });
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Could not delete for everyone. Please check your connection or permissions.'),
              backgroundColor: Color(0xFFFF4655),
            ),
          );
        }
        return;
      }

      if (mounted) {
        setState(() {
          _loadedServerMessages = _loadedServerMessages.map((item) {
            final matchesId = trackedKeys.contains(item.id);
            final matchesGrp = (item.groupMessageId ?? '').isNotEmpty &&
                trackedKeys.contains(item.groupMessageId);
            if (matchesId || matchesGrp) {
              return item.copyWith(
                isDeletedForEveryone: true,
                deletedBy: _effectiveMyId,
              );
            }
            return item;
          }).toList();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Message deleted for everyone'),
            backgroundColor: Color(0xFF2E7D32),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      debugPrint('[GamerChatScreen] Delete for everyone error: $e');
      if (mounted) {
        setState(() {
          _deletedForEveryoneIds.removeAll(trackedKeys);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not delete this message for everyone right now.'),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
    }
  }

  bool _hasMyReactionForEmoji(ChatMessage m, String emoji) {
    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final sourceUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
    final myUid = _effectiveMyId.isNotEmpty ? _effectiveMyId : sourceUid;
    final myAliasesLower = <String>{
      myUid.toLowerCase(),
      SupabaseService.toUuid(myUid).toLowerCase(),
      ..._myAliases.map((a) => a.toLowerCase()),
    };
    final users =
        (_optimisticReactionsByMsgId[m.id] ?? m.reactions)[emoji] ?? const [];
    return users.any((u) => myAliasesLower.contains(u.toLowerCase()));
  }

  void _showExtendedEmojiReactionPicker(ChatMessage m) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: ThemeService.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) {
        final maxSheetHeight = MediaQuery.of(ctx).size.height * 0.68;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxSheetHeight),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 38,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: ThemeService.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const SizedBox(width: 28),
                      Text(
                        'React with Emoji',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontWeight: FontWeight.bold,
                          fontSize: 15.5,
                        ),
                      ),
                      InkWell(
                        onTap: () => Navigator.pop(ctx),
                        borderRadius: BorderRadius.circular(14),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.close_rounded,
                            color: ThemeService.textSecondary,
                            size: 20,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Flexible(
                    child: SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: _reactionEmojiCategories.entries.map((entry) {
                          final categoryTitle = entry.key;
                          final emojis = entry.value;
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(
                                    left: 4,
                                    bottom: 8,
                                  ),
                                  child: Text(
                                    categoryTitle,
                                    style: TextStyle(
                                      color: ThemeService.textSecondary,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12,
                                      letterSpacing: 0.3,
                                    ),
                                  ),
                                ),
                                Wrap(
                                  spacing: 10,
                                  runSpacing: 10,
                                  children: emojis.map((emoji) {
                                    final isSelected =
                                        _hasMyReactionForEmoji(m, emoji);
                                    return InkWell(
                                      onTap: () {
                                        Navigator.pop(ctx);
                                        _toggleReaction(m, emoji);
                                      },
                                      borderRadius: BorderRadius.circular(14),
                                      child: Container(
                                        width: 48,
                                        height: 48,
                                        alignment: Alignment.center,
                                        decoration: BoxDecoration(
                                          color: isSelected
                                              ? neonBlue.withOpacity(0.25)
                                              : ThemeService.cardSecondary,
                                          borderRadius:
                                              BorderRadius.circular(14),
                                          border: Border.all(
                                            color: isSelected
                                                ? neonCyan
                                                : ThemeService.border,
                                            width: isSelected ? 1.5 : 1,
                                          ),
                                        ),
                                        child: Text(
                                          emoji,
                                          style: const TextStyle(fontSize: 23),
                                        ),
                                      ),
                                    );
                                  }).toList(),
                                ),
                              ],
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _showMessageOptions(ChatMessage m, bool isMyMsg) {
    final opt = _findOptimisticForMessage(m);
    final isDeletedForAll = _isMessageDeletedForEveryone(m);
    final canDeleteForAll = _canDeleteForEveryone(m, isMyMsg);
    final rawText = m.message.trim();
    final imageUrl = m.resolvedImageUrl.isNotEmpty
        ? m.resolvedImageUrl
        : (opt?.uploadedImageUrl ?? '');
    final audioUrl = m.resolvedAudioUrl.isNotEmpty
        ? m.resolvedAudioUrl
        : (opt?.uploadedAudioUrl ?? '');
    final localFile = opt?.localImageFile;
    final hasImage = !isDeletedForAll && (localFile != null || imageUrl.isNotEmpty);
    final hasAudio = !isDeletedForAll &&
        (opt?.localAudioFile != null || audioUrl.isNotEmpty || m.hasAudio);
    final hasCopyableText = !isDeletedForAll &&
        !hasAudio &&
        rawText.isNotEmpty &&
        rawText != imageUrl &&
        rawText != audioUrl &&
        !(hasImage && ChatMessage.looksLikeStandaloneMediaUrl(rawText));

    showModalBottomSheet(
      context: context,
      backgroundColor: ThemeService.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Wrap(
          children: [
            Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: ThemeService.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            if (!isDeletedForAll)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: ThemeService.cardSecondary,
                    borderRadius: BorderRadius.circular(30),
                    border: Border.all(color: ThemeService.border),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      ..._quickReactionEmojis.map((emoji) {
                        final isSelected = _hasMyReactionForEmoji(m, emoji);
                        return GestureDetector(
                          onTap: () {
                            Navigator.pop(ctx);
                            _toggleReaction(m, emoji);
                          },
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 150),
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? neonBlue.withOpacity(0.28)
                                  : Colors.transparent,
                              shape: BoxShape.circle,
                              border: isSelected
                                  ? Border.all(color: neonCyan, width: 1.2)
                                  : null,
                            ),
                            child: Text(
                              emoji,
                              style: const TextStyle(fontSize: 22),
                            ),
                          ),
                        );
                      }),
                      GestureDetector(
                        onTap: () {
                          Navigator.pop(ctx);
                          _showExtendedEmojiReactionPicker(m);
                        },
                        child: Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: ThemeService.card,
                            shape: BoxShape.circle,
                            border: Border.all(color: ThemeService.border),
                          ),
                          child: Icon(
                            Icons.add_rounded,
                            color: ThemeService.textSecondary,
                            size: 20,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (!isDeletedForAll)
              ListTile(
                leading: const Icon(Icons.reply_rounded, color: neonCyan),
                title: Text(
                  'Reply',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _startReplyToMessage(m);
                },
              ),
            if (!isDeletedForAll && opt != null && opt.hasFailed)
              ListTile(
                leading: const Icon(Icons.refresh_rounded, color: neonCyan),
                title: Text(
                  'Retry Sending',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _retryFailedMessage(opt);
                },
              ),
            if (hasImage)
              ListTile(
                leading: const Icon(Icons.fullscreen_rounded, color: neonCyan),
                title: Text(
                  'View Full Image',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _openFullScreenImageViewer(
                    imageUrl: imageUrl,
                    localFile: localFile,
                  );
                },
              ),
            if (hasCopyableText)
              ListTile(
                leading: const Icon(Icons.copy_rounded, color: neonCyan),
                title: Text(
                  'Copy Text',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  Clipboard.setData(ClipboardData(text: m.message));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Copied to clipboard!'),
                      backgroundColor: neonBlue,
                      duration: Duration(seconds: 2),
                    ),
                  );
                },
              ),
            if (canDeleteForAll)
              ListTile(
                leading: const Icon(
                  Icons.delete_sweep_rounded,
                  color: Color(0xFFFF4655),
                ),
                title: const Text(
                  'Delete for Everyone',
                  style: TextStyle(
                    color: Color(0xFFFF4655),
                    fontWeight: FontWeight.bold,
                  ),
                ),
                subtitle: Text(
                  _isGroupChat
                      ? 'Remove for all group members'
                      : 'Remove for both participants',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 11.5,
                  ),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _deleteMessageForEveryone(m, isMyMsg);
                },
              ),
            ListTile(
              leading: const Icon(
                Icons.delete_outline_rounded,
                color: Color(0xFFFF4655),
              ),
              title: const Text(
                'Delete for Me',
                style: TextStyle(
                  color: Color(0xFFFF4655),
                  fontWeight: FontWeight.bold,
                ),
              ),
              onTap: () {
                Navigator.pop(ctx);
                _deleteMessage(m);
              },
            ),
          ],
        ),
      ),
    );
  }

  String _formatTime(DateTime dt) => DateFormat('hh:mm a').format(dt.toLocal());

  String _formatDateDivider(DateTime dt) {
    final localDt = dt.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final msgDay = DateTime(localDt.year, localDt.month, localDt.day);
    final diff = today.difference(msgDay).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    return DateFormat('dd MMMM yyyy').format(localDt);
  }

  Widget _buildDatePill(String label) {
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 14),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
        decoration: BoxDecoration(
          color: ThemeService.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: ThemeService.border),
          boxShadow: [
            BoxShadow(
              color: Colors.black
                  .withOpacity(ThemeService.isDarkMode ? 0.3 : 0.05),
              blurRadius: 4,
            ),
          ],
        ),
        child: Text(
          label,
          style: TextStyle(
            color: ThemeService.textSecondary,
            fontWeight: FontWeight.bold,
            fontSize: 11.5,
          ),
        ),
      ),
    );
  }

  void _checkRecentPartnerActivityFromMessages(
    List<ChatMessage> messages,
    String myUid,
  ) {
    if (messages.isEmpty) return;
    DateTime? latestPartnerUtc;
    int unreadPartnerCount = 0;
    bool hasNewUnreadId = false;
    for (int i = messages.length - 1; i >= 0; i--) {
      final m = messages[i];
      final sLower = m.senderId.toLowerCase();
      final isMyMsg = _myAliases.any((a) => a.toLowerCase() == sLower) ||
          sLower == _effectiveMyId.toLowerCase() ||
          sLower == myUid.toLowerCase() ||
          sLower == SupabaseService.toUuid(myUid).toLowerCase();
      if (!isMyMsg) {
        latestPartnerUtc ??= m.createdAt.toUtc();
        if (!m.isSeen) {
          unreadPartnerCount++;
          if (m.id.isNotEmpty && !_markedUnreadPartnerIds.contains(m.id)) {
            _markedUnreadPartnerIds.add(m.id);
            hasNewUnreadId = true;
          }
        }
      }
    }

    if ((unreadPartnerCount > 0 &&
            unreadPartnerCount != _lastMarkedUnreadCount) ||
        hasNewUnreadId) {
      _lastMarkedUnreadCount = unreadPartnerCount;
      unawaited(_markAsRead());
    } else if (unreadPartnerCount == 0) {
      _lastMarkedUnreadCount = 0;
    }

    if (latestPartnerUtc != null && _otherUserShowOnlineLastSeen) {
      _latestPartnerMessageUtc = latestPartnerUtc;
      if (_otherUserLastSeenUtc == null ||
          latestPartnerUtc.isAfter(_otherUserLastSeenUtc!)) {
        _otherUserLastSeenUtc = latestPartnerUtc;
      }
      if (DirectMessageService.isTimestampRecentlyActive(latestPartnerUtc) &&
          !_isOtherUserOnline) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_isOtherUserOnline && _otherUserShowOnlineLastSeen) {
            setState(() => _isOtherUserOnline = true);
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final sourceUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
    final myUid = _effectiveMyId.isNotEmpty ? _effectiveMyId : sourceUid;
    final isGroupMember = _isUserMemberOfCurrentGroup(myUid);
    final isGroupAdminOrCreator = _isUserAdminOrCreatorOfCurrentGroup(myUid);

    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return Scaffold(
          backgroundColor: ThemeService.bg,
          appBar: AppBar(
            backgroundColor: ThemeService.appBarBg,
            elevation: 0,
            leading: IconButton(
              icon: Icon(Icons.arrow_back,
                  color: ThemeService.textPrimary, size: 22),
              onPressed: () => Navigator.pop(context),
            ),
            titleSpacing: 0,
            title: InkWell(
              onTap: _openOtherUserProfile,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                child: Row(
                  children: [
                    Stack(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: ThemeService.cardSecondary,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: ThemeService.border,
                              width: 1.2,
                            ),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: _isGroupChat
                                ? DmGroupAvatarWidget(
                                    rawPhotoUrl: _activeGroupChat!.avatarUrl,
                                    name: _activeGroupChat!.name,
                                    size: 40,
                                    isTeamGroup:
                                        _activeGroupChat!.isTeamGroup,
                                  )
                                : _buildPartnerAvatar(
                                    _otherUserPhoto.isNotEmpty
                                        ? _otherUserPhoto
                                        : widget.otherUserPhoto,
                                    _displayOtherUserName,
                                    40,
                                  ),
                          ),
                        ),
                        if (!_isGroupChat &&
                            _otherUserShowOnlineLastSeen &&
                            _isOtherUserOnline)
                          Positioned(
                            bottom: 0,
                            right: 0,
                            child: Container(
                              width: 11,
                              height: 11,
                              decoration: BoxDecoration(
                                color: neonGreen,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: ThemeService.card,
                                  width: 2,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: neonGreen.withOpacity(0.6),
                                    blurRadius: 4,
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  _isGroupChat
                                      ? _activeGroupChat!.name
                                      : _displayOtherUserName,
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 15,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (!_isGroupChat)
                                UserBlueTickBadge(
                                  userId: widget.otherUserId,
                                  size: 15,
                                  padding: const EdgeInsets.only(left: 4),
                                  initialVerified: widget.otherUserVerified,
                                ),
                            ],
                          ),
                          if (_isGroupChat) ...[
                            const SizedBox(height: 2),
                            Text(
                              '${_activeGroupChat!.memberCount} members • Tap for group info',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: ThemeService.textSecondary,
                                fontWeight: FontWeight.w600,
                                fontSize: 11,
                              ),
                            ),
                          ] else if (_otherUserShowOnlineLastSeen) ...[
                            const SizedBox(height: 2),
                            Text(
                              DirectMessageService.formatLastSeen(
                                _otherUserLastSeenUtc ??
                                    _latestPartnerMessageUtc,
                                isOnline: _isOtherUserOnline,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: _isOtherUserOnline
                                    ? neonGreen
                                    : ThemeService.textSecondary,
                                fontWeight: FontWeight.w600,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            actions: _isGroupChat
                ? [
                    if (isGroupAdminOrCreator)
                      IconButton(
                        tooltip: 'Add Members',
                        icon: const Icon(
                          Icons.person_add_alt_1_rounded,
                          color: neonCyan,
                          size: 22,
                        ),
                        onPressed: _openAddGroupFriendsSheet,
                      ),
                    IconButton(
                      tooltip: 'Group Info',
                      icon: Icon(
                        Icons.info_outline_rounded,
                        color: ThemeService.textPrimary,
                        size: 22,
                      ),
                      onPressed: _openGroupInfoSheet,
                    ),
                    const SizedBox(width: 4),
                  ]
                : const [],
          ),
          body: Column(
            children: [
              if (_isGroupChat &&
                  isGroupAdminOrCreator &&
                  _activeGroupChat!.pendingRequests.isNotEmpty)
                _buildPendingGroupJoinRequestsBanner(),
              Expanded(
                child: StreamBuilder<List<ChatMessage>>(
                  stream: _chatStream,
                  builder: (context, snapshot) {
                    if (snapshot.hasData) {
                      final incoming =
                          _mergeNotificationMessageIfMissing(snapshot.data!);
                      // Never overwrite populated cached messages with an empty snapshot
                      // while a stream is still rebinding/initializing.
                      if (incoming.isNotEmpty ||
                          snapshot.connectionState != ConnectionState.waiting) {
                        _loadedServerMessages = incoming;
                        _hasReceivedStreamData = true;
                      }
                      _hasCompletedInitialFetch = true;
                      _hasDiskCacheCheckCompleted = true;
                    }

                    final serverMessages = _loadedServerMessages;
                    _checkRecentPartnerActivityFromMessages(
                      serverMessages,
                      myUid,
                    );
                    final messages = _mergeMessagesWithOptimistic(
                      serverMessages,
                      myUid,
                    );

                    // Cache-first: never block or show a blank spinner if cached or
                    // notification-hydrated messages are already available.
                    final isWaitingInitialHistory = messages.isEmpty &&
                        (!_hasDiskCacheCheckCompleted ||
                            !_hasCompletedInitialFetch);

                    if (isWaitingInitialHistory) {
                      return const Center(
                        child: CircularProgressIndicator(color: neonCyan),
                      );
                    }

                    final bool grewWithNewMessage =
                        _lastRenderedMessageCount > 0 &&
                            messages.length > _lastRenderedMessageCount;
                    _lastRenderedMessageCount = messages.length;

                    if (_initialLoad && messages.isNotEmpty) {
                      _initialLoad = false;
                      if (_highlightedMessageId != null &&
                          !_didScrollToHighlight) {
                        _didScrollToHighlight = true;
                        _scrollToHighlightedOrBottom();
                      } else {
                        _scrollToBottom(animate: false);
                      }
                    } else if (_highlightedMessageId != null &&
                        !_didScrollToHighlight &&
                        messages.isNotEmpty) {
                      _didScrollToHighlight = true;
                      _scrollToHighlightedOrBottom();
                    } else if (grewWithNewMessage) {
                      final nearBottom = !_scrollController.hasClients ||
                          (_scrollController.position.maxScrollExtent -
                                  _scrollController.offset) <
                              240;
                      if (nearBottom) {
                        _scrollToBottom(animate: true);
                      }
                    } else if (_initialLoad && _hasCompletedInitialFetch) {
                      _initialLoad = false;
                    }

                    if (messages.isEmpty) {
                      return _buildEmptyState();
                    }

                    int lastMyMsgIndex = -1;
                    for (int idx = messages.length - 1; idx >= 0; idx--) {
                      if (_isMessageFromMe(messages[idx].senderId, myUid)) {
                        lastMyMsgIndex = idx;
                        break;
                      }
                    }

                    return ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      itemCount: messages.length,
                      itemBuilder: (context, i) {
                        final m = messages[i];
                        final isMyMsg = _isMessageFromMe(m.senderId, myUid);
                        final isLatestMyMsg = isMyMsg && i == lastMyMsgIndex;
                        final isHighlighted = _matchesHighlightedMessage(m);

                        bool showDate = false;
                        if (i == 0) {
                          showDate = true;
                        } else {
                          final prev = messages[i - 1];
                          final prevDay = DateTime(
                            prev.createdAt.year,
                            prev.createdAt.month,
                            prev.createdAt.day,
                          );
                          final curDay = DateTime(
                            m.createdAt.year,
                            m.createdAt.month,
                            m.createdAt.day,
                          );
                          if (prevDay != curDay) showDate = true;
                        }

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (showDate)
                              _buildDatePill(_formatDateDivider(m.createdAt)),
                            _buildMessageBubble(
                              m,
                              isMyMsg,
                              isLatestMyMsg: isLatestMyMsg,
                              isHighlighted: isHighlighted,
                              canReply: !_isGroupChat || isGroupMember,
                              itemKey: isHighlighted ? _highlightedItemKey : null,
                            ),
                          ],
                        );
                      },
                    );
                  },
                ),
              ),
              if (_isGroupChat && !isGroupMember)
                _buildGroupJoinRequestBottomBar(myUid)
              else
                _buildInputBar(),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPendingGroupJoinRequestsBanner() {
    final count = _activeGroupChat?.pendingRequests.length ?? 0;
    if (count <= 0) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFFB300).withOpacity(0.14),
        border: Border(
          bottom: BorderSide(
            color: const Color(0xFFFFB300).withOpacity(0.45),
          ),
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.person_add_alt_1_rounded,
            color: Color(0xFFFFB300),
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '$count friend join request${count > 1 ? 's' : ''} waiting for approval',
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          InkWell(
            onTap: _openGroupInfoSheet,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: const Color(0xFFFFB300),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Text(
                'Review',
                style: TextStyle(
                  color: Colors.black,
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupJoinRequestBottomBar(String myUid) {
    final grp = _activeGroupChat!;
    final hasRequested = grp.hasPendingRequestFrom(myUid, _myAliases);

    return Container(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 12,
        bottom: MediaQuery.of(context).padding.bottom + 12,
      ),
      decoration: BoxDecoration(
        color: ThemeService.card,
        border: Border(top: BorderSide(color: ThemeService.border, width: 1)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Join ${grp.name} to send text, voice notes, and images.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: ThemeService.textSecondary,
              fontSize: 12,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: (hasRequested || _isSendingGroupJoinRequest)
                      ? null
                      : _requestToJoinCurrentGroup,
                  style: ElevatedButton.styleFrom(
                    backgroundColor:
                        hasRequested ? ThemeService.cardSecondary : neonBlue,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: Icon(
                    hasRequested
                        ? Icons.hourglass_top_rounded
                        : Icons.group_add_rounded,
                    size: 18,
                  ),
                  label: Text(
                    hasRequested
                        ? 'Join Request Pending Approval'
                        : (_isSendingGroupJoinRequest
                            ? 'Sending Request...'
                            : 'Request to Join Group Chat'),
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13.5,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton(
                onPressed: _openGroupInfoSheet,
                style: OutlinedButton.styleFrom(
                  foregroundColor: neonCyan,
                  side: BorderSide(color: neonCyan.withOpacity(0.45)),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text(
                  'Members',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDmLockIndicatorBanner() {
    final String bannerText;
    if (_iLockedThem && _theyLockedMe) {
      bannerText =
          'Both you and ${widget.otherUserName} have locked Direct Messages for each other.';
    } else if (_theyLockedMe) {
      bannerText = 'Direct messages are locked for this user.';
    } else {
      bannerText =
          'You locked Direct Messages for ${widget.otherUserName}. They cannot send you messages until you unlock.';
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: (_theyLockedMe ? const Color(0xFFFF4655) : const Color(0xFFFF8A00))
            .withOpacity(0.12),
        border: Border(
          bottom: BorderSide(
            color: (_theyLockedMe
                    ? const Color(0xFFFF4655)
                    : const Color(0xFFFF8A00))
                .withOpacity(0.38),
          ),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.lock_outline_rounded,
            size: 16,
            color: _theyLockedMe
                ? const Color(0xFFFF4655)
                : const Color(0xFFFF8A00),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              bannerText,
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (_iLockedThem) ...[
            const SizedBox(width: 8),
            InkWell(
              onTap: _isTogglingMyDmForPartner
                  ? null
                  : () => _toggleMyDmPermissionForPartner(false),
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: const Color(0xFF00C853).withOpacity(0.16),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: const Color(0xFF00C853).withOpacity(0.55),
                  ),
                ),
                child: const Text(
                  'Unlock',
                  style: TextStyle(
                    color: Color(0xFF00C853),
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    final title =
        _isGroupChat ? _activeGroupChat!.name : widget.otherUserName;
    final subtitle = _isGroupChat
        ? '${_activeGroupChat!.memberCount} members • Send text, voice messages & images'
        : 'say_hi_start_chat'.tr();

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            GestureDetector(
              onTap: _openOtherUserProfile,
              child: Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: ThemeService.card,
                  shape: BoxShape.circle,
                  border: Border.all(color: ThemeService.border),
                ),
                child: Icon(
                  _isGroupChat
                      ? Icons.groups_rounded
                      : Icons.chat_bubble_outline_rounded,
                  size: 46,
                  color: neonCyan,
                ),
              ),
            ),
            const SizedBox(height: 16),
            GestureDetector(
              onTap: _openOtherUserProfile,
              child: Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
            ),
            if (_isGroupChat) ...[
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (_isUserAdminOrCreatorOfCurrentGroup())
                    OutlinedButton.icon(
                      onPressed: _openAddGroupFriendsSheet,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: neonCyan,
                        side: BorderSide(color: neonCyan.withOpacity(0.45)),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      icon: const Icon(Icons.person_add_alt_1_rounded, size: 17),
                      label: const Text(
                        'Add Members',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  OutlinedButton.icon(
                    onPressed: _openGroupInfoSheet,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: ThemeService.textPrimary,
                      side: BorderSide(color: ThemeService.border),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(Icons.groups_outlined, size: 17),
                    label: Text(
                      'Members (${_activeGroupChat!.memberCount})',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _openFullScreenImageViewer({String? imageUrl, File? localFile}) {
    final cleanUrl = (imageUrl ?? '').trim();
    if (cleanUrl.isEmpty && localFile == null) return;

    showDialog(
      context: context,
      barrierColor: Colors.black.withOpacity(0.92),
      builder: (dialogCtx) {
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: EdgeInsets.zero,
          child: Stack(
            fit: StackFit.expand,
            children: [
              InteractiveViewer(
                minScale: 0.8,
                maxScale: 4.5,
                child: Center(
                  child: localFile != null
                      ? Image.file(
                          localFile,
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => const Icon(
                            Icons.broken_image_rounded,
                            color: Colors.white54,
                            size: 56,
                          ),
                        )
                      : CachedNetworkImage(
                          imageUrl: cleanUrl,
                          fit: BoxFit.contain,
                          placeholder: (_, __) => const Center(
                            child: CircularProgressIndicator(color: neonCyan),
                          ),
                          errorWidget: (_, __, ___) => const Icon(
                            Icons.broken_image_rounded,
                            color: Colors.white54,
                            size: 56,
                          ),
                        ),
                ),
              ),
              Positioned(
                top: MediaQuery.of(dialogCtx).padding.top + 12,
                right: 16,
                child: Material(
                  color: Colors.black54,
                  shape: const CircleBorder(),
                  child: IconButton(
                    icon: const Icon(
                      Icons.close_rounded,
                      color: Colors.white,
                      size: 24,
                    ),
                    onPressed: () => Navigator.pop(dialogCtx),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildChatImageContent({
    required String imageUrl,
    required File? localFile,
    required bool isUploading,
    required bool hasFailed,
    double? maxWidth,
  }) {
    final resolvedWidth =
        maxWidth ?? (MediaQuery.of(context).size.width * 0.68).clamp(196.0, 308.0);
    const double imageHeight = 210;

    Widget imageChild;
    if (localFile != null) {
      imageChild = Image.file(
        localFile,
        width: double.infinity,
        height: imageHeight,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => _buildImageErrorPlaceholder(resolvedWidth),
      );
    } else {
      imageChild = CachedNetworkImage(
        imageUrl: imageUrl,
        width: double.infinity,
        height: imageHeight,
        fit: BoxFit.cover,
        placeholder: (_, __) => Container(
          width: double.infinity,
          height: imageHeight,
          color: ThemeService.cardSecondary,
          child: const Center(
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: neonCyan,
              ),
            ),
          ),
        ),
        errorWidget: (_, __, ___) => _buildImageErrorPlaceholder(resolvedWidth),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: double.infinity,
        height: imageHeight,
        child: Stack(
          fit: StackFit.expand,
          alignment: Alignment.center,
          children: [
            imageChild,
            if (isUploading)
              Container(
                color: Colors.black45,
                child: const Center(
                  child: SizedBox(
                    width: 28,
                    height: 28,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            if (hasFailed)
              Container(
                color: Colors.black54,
                child: const Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.refresh_rounded, color: Colors.white, size: 32),
                    SizedBox(height: 4),
                    Text(
                      'Tap to retry upload',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildImageErrorPlaceholder(double width) {
    return Container(
      width: width,
      height: 160,
      color: ThemeService.cardSecondary,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.image_not_supported_outlined,
            color: ThemeService.textSecondary,
            size: 30,
          ),
          const SizedBox(height: 6),
          Text(
            'Unable to load image',
            style: TextStyle(color: ThemeService.textSecondary, fontSize: 11.5),
          ),
        ],
      ),
    );
  }

  Widget _buildQuotedReplyBoxInBubble(ChatMessage m, bool isMyMsg) {
    final senderLabel = (m.replyToSenderName ?? '').trim().isNotEmpty
        ? m.replyToSenderName!.trim()
        : ((m.replyToSenderId != null &&
                _isMessageFromMe(m.replyToSenderId!, _effectiveMyId))
            ? 'You'
            : (_isGroupChat ? 'Member' : widget.otherUserName));
    final snippet = (m.replyToText ?? '').trim().isNotEmpty
        ? m.replyToText!.trim()
        : ((m.replyToImageUrl ?? '').trim().isNotEmpty
            ? '📷 Photo'
            : 'Message');
    final replyImg = (m.replyToImageUrl ?? '').trim();

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: isMyMsg
            ? Colors.black.withOpacity(0.22)
            : ThemeService.cardSecondary.withOpacity(0.9),
        borderRadius: BorderRadius.circular(10),
        border: Border(
          left: BorderSide(color: isMyMsg ? neonCyan : neonBlue, width: 3),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  senderLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isMyMsg ? neonCyan : neonBlue,
                    fontWeight: FontWeight.bold,
                    fontSize: 11.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  snippet,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isMyMsg
                        ? Colors.white.withOpacity(0.88)
                        : ThemeService.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          if (replyImg.isNotEmpty &&
              (replyImg.startsWith('http://') ||
                  replyImg.startsWith('https://'))) ...[
            const SizedBox(width: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: CachedNetworkImage(
                imageUrl: replyImg,
                width: 36,
                height: 36,
                fit: BoxFit.cover,
                errorWidget: (_, __, ___) => const SizedBox.shrink(),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildReactionsRow(ChatMessage m, bool isMyMsg) {
    final reactionsMap = _optimisticReactionsByMsgId[m.id] ?? m.reactions;
    if (reactionsMap.isEmpty) return const SizedBox.shrink();

    final nonEmptyEntries =
        reactionsMap.entries.where((e) => e.value.isNotEmpty).toList();
    if (nonEmptyEntries.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 3, bottom: 2),
      child: Wrap(
        spacing: 5,
        runSpacing: 4,
        alignment: isMyMsg ? WrapAlignment.end : WrapAlignment.start,
        children: nonEmptyEntries.map((entry) {
          final emoji = entry.key;
          final count = entry.value.length;
          final iReacted = _hasMyReactionForEmoji(m, emoji);
          return GestureDetector(
            onTap: () => _toggleReaction(m, emoji),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
              decoration: BoxDecoration(
                color: iReacted
                    ? neonBlue.withOpacity(0.28)
                    : ThemeService.cardSecondary,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: iReacted ? neonCyan : ThemeService.border,
                  width: iReacted ? 1.2 : 0.9,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(emoji, style: const TextStyle(fontSize: 13)),
                  if (count > 1) ...[
                    const SizedBox(width: 4),
                    Text(
                      '$count',
                      style: TextStyle(
                        color:
                            iReacted ? Colors.white : ThemeService.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildVoiceMessageContent({
    required ChatMessage m,
    required _OptimisticMessage? opt,
    required bool isMyMsg,
    required bool isUploading,
    required bool hasFailed,
  }) {
    final msgKey = _messageAudioKey(m, opt);
    final isThisActive = _activePlayingMessageKey == msgKey;
    final isThisPlaying = isThisActive && _isAudioPlaying;
    final isThisLoading = isThisActive && _isAudioLoading;

    final totalSec = (isThisActive && _audioDuration.inSeconds > 0)
        ? _audioDuration.inSeconds
        : (m.audioDurationSec ?? opt?.audioDurationSec ?? 0);
    final totalMs = (isThisActive && _audioDuration.inMilliseconds > 0)
        ? _audioDuration.inMilliseconds
        : (totalSec * 1000);
    final currentMs = isThisActive
        ? _audioPosition.inMilliseconds.clamp(0, totalMs > 0 ? totalMs : 1)
        : 0;
    final progress = (totalMs > 0 && isThisActive)
        ? (currentMs / totalMs).clamp(0.0, 1.0)
        : 0.0;

    final displayDuration = isThisActive && (isThisPlaying || currentMs > 0)
        ? '${_formatSecondsAsClock((currentMs / 1000).floor())} / ${_formatSecondsAsClock(totalSec)}'
        : (totalSec > 0 ? _formatSecondsAsClock(totalSec) : '0:01');

    final activeTrackColor = isMyMsg ? Colors.white : neonCyan;
    final inactiveTrackColor = isMyMsg
        ? Colors.white.withOpacity(0.32)
        : ThemeService.textSecondary.withOpacity(0.28);

    const waveformHeights = <double>[
      10, 16, 12, 20, 14, 22, 11, 18, 24, 15, 19, 13, 21, 16, 12, 18, 14, 10
    ];

    return Container(
      width: MediaQuery.of(context).size.width * 0.64,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            onTap: hasFailed
                ? () => _retryFailedMessage(opt!)
                : () => _toggleVoicePlayback(m, opt),
            child: Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isMyMsg
                    ? Colors.white.withOpacity(0.22)
                    : neonCyan.withOpacity(0.16),
                border: Border.all(
                  color: isMyMsg
                      ? Colors.white.withOpacity(0.6)
                      : neonCyan.withOpacity(0.6),
                  width: 1.2,
                ),
              ),
              child: Center(
                child: (isUploading || isThisLoading)
                    ? SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: isMyMsg ? Colors.white : neonCyan,
                        ),
                      )
                    : Icon(
                        hasFailed
                            ? Icons.refresh_rounded
                            : (isThisPlaying
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded),
                        color: isMyMsg ? Colors.white : neonCyan,
                        size: 25,
                      ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: 26,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: List.generate(waveformHeights.length, (idx) {
                          final barRatio = (idx + 1) / waveformHeights.length;
                          final isFilled = isThisActive && barRatio <= progress;
                          return AnimatedContainer(
                            duration: const Duration(milliseconds: 120),
                            width: 3,
                            height: waveformHeights[idx],
                            decoration: BoxDecoration(
                              color:
                                  isFilled ? activeTrackColor : inactiveTrackColor,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          );
                        }),
                      ),
                      Positioned.fill(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 2,
                            activeTrackColor: Colors.transparent,
                            inactiveTrackColor: Colors.transparent,
                            thumbColor: activeTrackColor,
                            overlayColor: activeTrackColor.withOpacity(0.15),
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6,
                            ),
                            overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 12,
                            ),
                          ),
                          child: Slider(
                            value: progress,
                            min: 0.0,
                            max: 1.0,
                            onChanged: (val) {
                              if (isThisActive) {
                                _seekVoicePlayback(m, opt, val);
                              }
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.mic_rounded,
                          size: 12,
                          color: isMyMsg ? Colors.white70 : neonCyan,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          isUploading
                              ? 'Sending'
                              : (hasFailed ? 'Send failed' : displayDuration),
                          style: TextStyle(
                            color: isMyMsg
                                ? Colors.white.withOpacity(0.92)
                                : ThemeService.textSecondary,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMessageBubble(
    ChatMessage m,
    bool isMyMsg, {
    bool isLatestMyMsg = false,
    bool isHighlighted = false,
    bool canReply = true,
    Key? itemKey,
  }) {
    if (m.isSystemMessage) {
      return Center(
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 6, horizontal: 20),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: ThemeService.cardSecondary.withOpacity(0.9),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: ThemeService.border),
          ),
          child: Text(
            m.message,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: ThemeService.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      );
    }

    final opt = isMyMsg ? _findOptimisticForMessage(m) : null;
    final hasFailed = opt != null && opt.hasFailed;
    final isSendingMsg = opt != null && opt.isSending;
    final isUploadingImage =
        opt != null && opt.isSending && opt.isImageMessage;
    final isUploadingAudio =
        opt != null && opt.isSending && opt.isAudioMessage;
    final localFile = opt?.localImageFile ??
        (m.id.isNotEmpty ? _localImageFilesByServerId[m.id] : null);
    final localAudioFile = opt?.localAudioFile ??
        (m.id.isNotEmpty ? _localAudioFilesByServerId[m.id] : null);
    final imageUrl = m.resolvedImageUrl.isNotEmpty
        ? m.resolvedImageUrl
        : (opt?.uploadedImageUrl ?? '');
    final audioUrl = m.resolvedAudioUrl.isNotEmpty
        ? m.resolvedAudioUrl
        : (opt?.uploadedAudioUrl ?? '');
    final isDeletedForAll = _isMessageDeletedForEveryone(m);
    final hasAudio = !isDeletedForAll &&
        (localAudioFile != null ||
            audioUrl.isNotEmpty ||
            m.hasAudio ||
            m.messageType == 'audio');
    final hasImage =
        !isDeletedForAll && !hasAudio && (localFile != null || imageUrl.isNotEmpty);
    final isMessageSeen =
        !isDeletedForAll && isMyMsg && !hasFailed && !isSendingMsg && m.isSeen;

    final rawText = m.message.trim();
    final hasCaption = !isDeletedForAll &&
        !hasAudio &&
        rawText.isNotEmpty &&
        rawText != imageUrl &&
        !(hasImage && ChatMessage.looksLikeStandaloneMediaUrl(rawText));

    final reactionsMap = isDeletedForAll
        ? const <String, List<String>>{}
        : (_optimisticReactionsByMsgId[m.id] ?? m.reactions);
    final hasReactions = reactionsMap.values.any((list) => list.isNotEmpty);

    Map<String, String>? groupSenderProfile;
    if (_isGroupChat && !isMyMsg) {
      groupSenderProfile =
          _groupService.resolveSenderProfileSync(m, _activeGroupChat!);
    }

    final screenWidth = MediaQuery.of(context).size.width;
    final maxBubbleWidth = (screenWidth * 0.76).clamp(210.0, 340.0);
    final imageBubbleWidth = (screenWidth * 0.72).clamp(210.0, 320.0);

    final baseTextStyle = TextStyle(
      color: isMyMsg ? Colors.white : ThemeService.textPrimary,
      fontSize: 13.5,
      height: 1.35,
    );
    final linkTextStyle = baseTextStyle.copyWith(
      color: isMyMsg
          ? const Color(0xFFE0F7FF)
          : (ThemeService.isDarkMode ? neonCyan : neonBlue),
      decoration: TextDecoration.underline,
      decorationColor: isMyMsg
          ? const Color(0xFFE0F7FF)
          : (ThemeService.isDarkMode ? neonCyan : neonBlue),
      fontWeight: FontWeight.w600,
    );

    final canSwipeToReply = canReply && !isDeletedForAll && !hasFailed;

    return SwipeToReplyWrapper(
      key: itemKey,
      enabled: canSwipeToReply,
      accentColor: neonCyan,
      onReply: () => _startReplyToMessage(m),
      child: Align(
        alignment: isMyMsg ? Alignment.centerRight : Alignment.centerLeft,
        child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment:
            isMyMsg ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: hasFailed
                ? () => _retryFailedMessage(opt!)
                : () => _showMessageOptions(m, isMyMsg),
            onLongPress: () => _showMessageOptions(m, isMyMsg),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 350),
              curve: Curves.easeOut,
              width: hasImage ? imageBubbleWidth : null,
              margin: EdgeInsets.only(
                top: 5,
                bottom: hasReactions ? 1 : 5,
              ),
              constraints: BoxConstraints(
                maxWidth: maxBubbleWidth,
              ),
              padding: hasImage
                  ? const EdgeInsets.fromLTRB(6, 6, 6, 8)
                  : const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: isDeletedForAll
                    ? ThemeService.cardSecondary
                    : (isMyMsg ? null : ThemeService.card),
                gradient: (isMyMsg && !isDeletedForAll)
                    ? LinearGradient(
                        colors: hasFailed
                            ? const [Color(0xFFB91C1C), Color(0xFFEF4444)]
                            : const [Color(0xFF1877F2), Color(0xFF00A3FF)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      )
                    : null,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: isHighlighted
                      ? const Color(0xFFFF7A00)
                      : (isDeletedForAll
                          ? ThemeService.border
                          : (hasFailed
                              ? const Color(0xFFFF4655)
                              : (isMyMsg
                                  ? neonCyan.withOpacity(0.5)
                                  : ThemeService.border))),
                  width: isHighlighted ? 2.0 : 1,
                ),
                boxShadow: isDeletedForAll
                    ? const []
                    : [
                        if (isHighlighted)
                          BoxShadow(
                            color: const Color(0xFFFF7A00).withOpacity(0.32),
                            blurRadius: 12,
                            spreadRadius: 1,
                          ),
                        BoxShadow(
                          color: isMyMsg
                              ? (hasFailed
                                  ? const Color(0xFFFF4655).withOpacity(0.22)
                                  : neonCyan.withOpacity(0.18))
                              : Colors.black.withOpacity(
                                  ThemeService.isDarkMode ? 0.2 : 0.04,
                                ),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: hasImage
                    ? CrossAxisAlignment.stretch
                    : CrossAxisAlignment.start,
                children: [
                  if (_isGroupChat &&
                      !isMyMsg &&
                      groupSenderProfile != null) ...[
                    Padding(
                      padding: EdgeInsets.only(
                        left: hasImage ? 6 : 0,
                        right: hasImage ? 6 : 0,
                        bottom: 4,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              groupSenderProfile['name'] ?? 'Gamer',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: neonCyan,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          if (m.senderId.trim().isNotEmpty)
                            UserBlueTickBadge(
                              userId: m.senderId,
                              size: 12,
                              padding: const EdgeInsets.only(left: 3),
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (isDeletedForAll)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.block_rounded,
                          size: 14,
                          color: ThemeService.textSecondary,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            isMyMsg
                                ? 'You deleted this message'
                                : ChatMessage.deletedForEveryoneLabel,
                            softWrap: true,
                            style: TextStyle(
                              color: ThemeService.textSecondary,
                              fontSize: 13,
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ),
                      ],
                    )
                  else ...[
                    if (m.isReply) _buildQuotedReplyBoxInBubble(m, isMyMsg),
                    if (hasAudio)
                      _buildVoiceMessageContent(
                        m: m,
                        opt: opt,
                        isMyMsg: isMyMsg,
                        isUploading: isUploadingAudio,
                        hasFailed: hasFailed,
                      ),
                    if (hasImage)
                      GestureDetector(
                        onTap: hasFailed
                            ? () => _retryFailedMessage(opt!)
                            : () => _openFullScreenImageViewer(
                                  imageUrl: imageUrl,
                                  localFile: localFile,
                                ),
                        child: _buildChatImageContent(
                          imageUrl: imageUrl,
                          localFile: localFile,
                          isUploading: isUploadingImage,
                          hasFailed: hasFailed,
                          maxWidth: imageBubbleWidth - 12,
                        ),
                      ),
                    if (hasCaption)
                      Padding(
                        padding: hasImage
                            ? const EdgeInsets.fromLTRB(8, 8, 8, 4)
                            : EdgeInsets.zero,
                        child: ChatLinkText(
                          text: rawText,
                          style: baseTextStyle,
                          linkStyle: linkTextStyle,
                        ),
                      ),
                  ],
                  const SizedBox(height: 4),
                  Padding(
                    padding: hasImage
                        ? const EdgeInsets.symmetric(horizontal: 6)
                        : EdgeInsets.zero,
                    child: Align(
                      alignment: isMyMsg
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (hasFailed) ...[
                            const Icon(
                              Icons.error_outline_rounded,
                              color: Colors.white,
                              size: 12,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                (opt.errorMessage ?? '').trim().isNotEmpty
                                    ? '${opt.errorMessage!.trim()} • Tap to retry'
                                    : 'Failed • Tap to retry',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ] else ...[
                            Text(
                              _formatTime(m.createdAt),
                              style: TextStyle(
                                color: (isMyMsg && !isDeletedForAll)
                                    ? Colors.white70
                                    : ThemeService.textSecondary
                                        .withOpacity(0.8),
                                fontSize: 10,
                              ),
                            ),
                            if (isMyMsg && !isDeletedForAll) ...[
                              const SizedBox(width: 5),
                              if (isSendingMsg)
                                const Text(
                                  '• Sending...',
                                  style: TextStyle(
                                    color: Colors.white70,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                )
                              else if (isMessageSeen) ...[
                                const Icon(
                                  Icons.done_all_rounded,
                                  color: neonCyan,
                                  size: 13,
                                ),
                                const SizedBox(width: 2),
                                const Text(
                                  'Seen',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ] else ...[
                                const Icon(
                                  Icons.done_rounded,
                                  color: Colors.white70,
                                  size: 12,
                                ),
                                const SizedBox(width: 2),
                                const Text(
                                  'Sent',
                                  style: TextStyle(
                                    color: Colors.white70,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ],
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (hasReactions) _buildReactionsRow(m, isMyMsg),
          if (isLatestMyMsg && isMessageSeen)
            Padding(
              padding: const EdgeInsets.only(top: 1, right: 4, bottom: 3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.done_all_rounded,
                    color: neonCyan,
                    size: 12,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    m.seenAt != null
                        ? 'Seen at ${_formatTime(m.seenAt!)}'
                        : 'Seen',
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
      ),
    );
  }

  Widget _buildReplyingToBanner() {
    final target = _replyingToMessage;
    if (target == null) return const SizedBox.shrink();

    final myAuthUid = _authService.currentUid ?? '';
    final myGamerUid = _authService.currentGamer?.uid ?? '';
    final sourceUid = myGamerUid.isNotEmpty ? myGamerUid : myAuthUid;
    final myUid = _effectiveMyId.isNotEmpty ? _effectiveMyId : sourceUid;

    final senderName = _resolveReplySenderName(target, myUid);
    final snippetText = _resolveReplySnippetText(target);
    final targetOpt = _findOptimisticForMessage(target);
    final replyImgUrl = target.resolvedImageUrl.isNotEmpty
        ? target.resolvedImageUrl
        : (targetOpt?.uploadedImageUrl ?? '');
    final replyLocalFile = targetOpt?.localImageFile;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: neonCyan.withOpacity(0.35)),
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 34,
            decoration: BoxDecoration(
              color: neonCyan,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 10),
          const Icon(Icons.reply_rounded, color: neonCyan, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Replying to $senderName',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: neonCyan,
                    fontWeight: FontWeight.bold,
                    fontSize: 11.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  snippetText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          if (replyLocalFile != null) ...[
            const SizedBox(width: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.file(
                replyLocalFile,
                width: 34,
                height: 34,
                fit: BoxFit.cover,
              ),
            ),
          ] else if (replyImgUrl.isNotEmpty) ...[
            const SizedBox(width: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: CachedNetworkImage(
                imageUrl: replyImgUrl,
                width: 34,
                height: 34,
                fit: BoxFit.cover,
                errorWidget: (_, __, ___) => const SizedBox.shrink(),
              ),
            ),
          ],
          const SizedBox(width: 4),
          InkWell(
            onTap: _cancelReply,
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(
                Icons.close_rounded,
                color: ThemeService.textSecondary,
                size: 18,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLiveRecordingBar() {
    final formattedTimer = _formatSecondsAsClock(_recordingElapsedSec);
    final maxTimer = _formatSecondsAsClock(_maxVoiceDurationSec);

    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: ThemeService.card,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: const Color(0xFFFF4655).withOpacity(0.65),
          width: 1.2,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: const Color(0xFFFF4655),
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFFFF4655).withOpacity(0.65),
                  blurRadius: 6,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          const Icon(
            Icons.graphic_eq_rounded,
            color: Color(0xFFFF4655),
            size: 18,
          ),
          const SizedBox(width: 6),
          Text(
            '$formattedTimer / $maxTimer',
            style: TextStyle(
              color: ThemeService.textPrimary,
              fontWeight: FontWeight.bold,
              fontSize: 13,
            ),
          ),
          const Spacer(),
          TextButton.icon(
            onPressed: () => _cancelVoiceRecording(showToast: true),
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFFFF4655),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
            label: const Text(
              'Cancel',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
            ),
          ),
          const SizedBox(width: 6),
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(
                colors: [Color(0xFF1877F2), Color(0xFF00E5FF)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              boxShadow: [
                BoxShadow(
                  color: neonCyan.withOpacity(0.35),
                  blurRadius: 6,
                ),
              ],
            ),
            child: IconButton(
              padding: EdgeInsets.zero,
              tooltip: 'Send Voice Message',
              icon: const Icon(
                Icons.send_rounded,
                color: Colors.white,
                size: 17,
              ),
              onPressed: _finishAndSendVoiceRecording,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInputBar() {
    return Container(
      padding: EdgeInsets.only(
        left: 14,
        right: 14,
        top: 10,
        bottom: MediaQuery.of(context).padding.bottom + 10,
      ),
      decoration: BoxDecoration(
        color: ThemeService.bg,
        border:
            Border(top: BorderSide(color: ThemeService.border, width: 0.8)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_replyingToMessage != null) _buildReplyingToBanner(),
          if (_isRecordingVoice)
            _buildLiveRecordingBar()
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: ThemeService.card,
                      shape: BoxShape.circle,
                      border: Border.all(color: ThemeService.border),
                    ),
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      tooltip: 'Send Images (Up to 10)',
                      icon: const Icon(
                        Icons.add_photo_alternate_outlined,
                        color: neonCyan,
                        size: 20,
                      ),
                      onPressed: _pickAndSendImage,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: ThemeService.card,
                      shape: BoxShape.circle,
                      border: Border.all(color: ThemeService.border),
                    ),
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      tooltip: 'Record Voice Message',
                      icon: const Icon(
                        Icons.mic_none_rounded,
                        color: neonCyan,
                        size: 21,
                      ),
                      onPressed: _startVoiceRecording,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: ThemeService.card,
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(color: ThemeService.border),
                    ),
                    child: TextField(
                      controller: _messageController,
                      focusNode: _inputFocusNode,
                      keyboardType: TextInputType.multiline,
                      textInputAction: TextInputAction.newline,
                      minLines: 1,
                      maxLines: 5,
                      scrollPhysics: const BouncingScrollPhysics(),
                      textAlignVertical: TextAlignVertical.center,
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 14,
                        height: 1.35,
                      ),
                      textCapitalization: TextCapitalization.sentences,
                      decoration: InputDecoration(
                        hintText: _replyingToMessage != null
                            ? 'Type a reply...'
                            : 'Type message...',
                        hintStyle: TextStyle(
                          color: ThemeService.textSecondary.withOpacity(0.6),
                          fontSize: 13.5,
                        ),
                        filled: false,
                        isDense: true,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        disabledBorder: InputBorder.none,
                        errorBorder: InputBorder.none,
                        focusedErrorBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 11,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: const LinearGradient(
                      colors: [Color(0xFF1877F2), Color(0xFF00E5FF)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: neonCyan.withOpacity(0.35),
                        blurRadius: 8,
                      ),
                    ],
                  ),
                  child: IconButton(
                    icon: const Icon(
                      Icons.send_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                    onPressed: _sendMessage,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildPartnerAvatar(String rawPhotoUrl, String name, double size) {
    final normalized = DirectMessageService.normalizeAvatarUrl(rawPhotoUrl);
    if (normalized.isEmpty) {
      return _buildInitials(name, size);
    }

    if (normalized.startsWith('preset:')) {
      final presetId =
          normalized.replaceFirst('preset:', '').trim().toLowerCase();
      IconData iconData = Icons.sports_esports_rounded;
      List<Color> gradientColors = const [
        Color(0xFF1E3A8A),
        Color(0xFF00E5FF)
      ];

      switch (presetId) {
        case 'helmet':
          iconData = Icons.sports_motorsports_rounded;
          gradientColors = const [Color(0xFF1877F2), Color(0xFF00E5FF)];
          break;
        case 'controller':
        case 'skull':
          iconData = Icons.gamepad_rounded;
          gradientColors = const [Color(0xFF6D28D9), Color(0xFFEC4899)];
          break;
        case 'ninja':
        case 'shield':
          iconData = Icons.shield_rounded;
          gradientColors = const [Color(0xFF047857), Color(0xFF10B981)];
          break;
        case 'crown':
        case 'trophy':
          iconData = Icons.emoji_events_rounded;
          gradientColors = const [Color(0xFFB45309), Color(0xFFFBBF24)];
          break;
        case 'crosshair':
          iconData = Icons.gps_fixed_rounded;
          gradientColors = const [Color(0xFFBE123C), Color(0xFFFB7185)];
          break;
        default:
          iconData = Icons.sports_esports_rounded;
          gradientColors = const [Color(0xFF1E3A8A), Color(0xFF00E5FF)];
      }

      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: gradientColors,
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Center(
          child: Icon(iconData, color: Colors.white, size: size * 0.52),
        ),
      );
    }

    if (normalized.startsWith('data:image')) {
      try {
        final commaIdx = normalized.indexOf(',');
        if (commaIdx != -1) {
          final b64 = normalized.substring(commaIdx + 1).trim();
          final bytes = base64Decode(b64);
          return Image.memory(
            bytes,
            width: size,
            height: size,
            fit: BoxFit.cover,
            errorBuilder: (_, __, ___) => _buildInitials(name, size),
          );
        }
      } catch (_) {
        return _buildInitials(name, size);
      }
    }

    if (normalized.startsWith('http://') || normalized.startsWith('https://')) {
      return CachedNetworkImage(
        imageUrl: normalized,
        width: size,
        height: size,
        fit: BoxFit.cover,
        placeholder: (_, __) => _buildInitials(name, size),
        errorWidget: (_, __, ___) => _buildInitials(name, size),
      );
    }

    return _buildInitials(name, size);
  }

  Widget _buildInitials(String name, double size) {
    final trimmed = name.trim();
    final initials = trimmed.isNotEmpty ? trimmed[0].toUpperCase() : '?';
    return Container(
      width: size,
      height: size,
      color: ThemeService.cardSecondary,
      child: Center(
        child: Text(
          initials,
          style: TextStyle(
            color: neonCyan,
            fontSize: size * 0.4,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }
}

enum AudioEncoder {
  aacLc,
}

class RecordConfig {
  final AudioEncoder encoder;
  final int sampleRate;
  final int bitRate;
  final int numChannels;

  const RecordConfig({
    this.encoder = AudioEncoder.aacLc,
    this.sampleRate = 44100,
    this.bitRate = 128000,
    this.numChannels = 1,
  });
}

class _VoiceNoteRecorder {
  final MethodChannel _channel;
  const _VoiceNoteRecorder(this._channel);

  Future<void> start(
    RecordConfig config, {
    required String path,
  }) async {
    final normalizedPath = path.toLowerCase().endsWith('.m4a')
        ? path
        : '${path.split('.').first}.m4a';
    final started = await _channel.invokeMethod<bool>('startRecording', {
      'path': normalizedPath,
      'filePath': normalizedPath,
      'encoder': config.encoder.name,
      'sampleRate': config.sampleRate,
      'bitRate': config.bitRate,
      'numChannels': config.numChannels,
    });
    if (started != true) {
      throw Exception('Failed to start AAC-LC (.m4a) audio recorder.');
    }
  }

  Future<String?> stop() async {
    return await _channel.invokeMethod<String>('stopRecording');
  }

  Future<void> cancel() async {
    await _channel.invokeMethod('cancelRecording');
  }
}

class _OptimisticMessage {
  final String tempId;
  ChatMessage message;
  final File? localImageFile;
  String? uploadedImageUrl;
  final File? localAudioFile;
  final Uint8List? localAudioBytes;
  String? uploadedAudioUrl;
  final int? audioDurationSec;
  String? serverId;
  bool isSending;
  bool hasFailed;
  String? errorMessage;

  _OptimisticMessage({
    required this.tempId,
    required this.message,
    this.localImageFile,
    this.uploadedImageUrl,
    this.localAudioFile,
    this.localAudioBytes,
    this.uploadedAudioUrl,
    this.audioDurationSec,
    this.serverId,
    this.isSending = true,
    this.hasFailed = false,
    this.errorMessage,
  });

  bool get isImageMessage =>
      localImageFile != null ||
      (uploadedImageUrl != null && uploadedImageUrl!.isNotEmpty) ||
      message.hasImage;

  bool get isAudioMessage =>
      localAudioFile != null ||
      (uploadedAudioUrl != null && uploadedAudioUrl!.isNotEmpty) ||
      message.hasAudio ||
      message.messageType == 'audio';

  ChatMessage get displayMessage =>
      (serverId != null && serverId!.isNotEmpty && message.id != serverId)
          ? message.copyWith(id: serverId)
          : message;
}
