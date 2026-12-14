import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import '../services/supabase_service.dart';
import '../services/direct_message_service.dart';
import '../services/team_service.dart';
import '../services/gamer_auth_service.dart';
import '../models/team_model.dart';
import '../utils/local_time_utils.dart';

class MatchChatScreen extends StatefulWidget {
  final String matchId;
  final String? team1Id;
  final String? team2Id;
  final String? team1Name;
  final String? team2Name;
  final String? myTeamId;

  const MatchChatScreen({
    super.key,
    required this.matchId,
    this.team1Id,
    this.team2Id,
    this.team1Name,
    this.team2Name,
    this.myTeamId,
  });

  @override
  State<MatchChatScreen> createState() => _MatchChatScreenState();
}

class _MatchChatScreenState extends State<MatchChatScreen> {
  final TextEditingController _textController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final TeamService _teamService = TeamService();

  String _resolvedTeam1Name = '';
  String _resolvedTeam2Name = '';
  String _resolvedMyTeamId = '';

  // Local optimistic cache & per-user soft-hide state
  final List<Map<String, dynamic>> _optimisticMessages = [];
  final Set<String> _locallyDeletedMessageIds = {};
  DateTime? _clearedBeforeUtc;

  // Design Theme Palette
  static const Color darkBg = Color(0xFF0A0F1D);
  static const Color cardBg = Color(0xFF131B2E);
  static const Color cardBorder = Color(0xFF1E293B);
  static const Color neonBlue = Color(0xFF1877F2);
  static const Color neonCyan = Color(0xFF00E5FF);
  static const Color neonGreen = Color(0xFF00FF88);

  @override
  void initState() {
    super.initState();
    _resolvedTeam1Name = widget.team1Name ?? 'Team 1';
    _resolvedTeam2Name = widget.team2Name ?? 'Team 2';
    _resolvedMyTeamId = widget.myTeamId ?? '';
    _loadPerUserVisibilityState();
    _loadMatchDetails();
  }

  Future<void> _loadPerUserVisibilityState() async {
    final key = 'match:${widget.matchId.trim()}';
    final cleared = await DirectMessageService().getConversationClearedBefore(key);
    final hidden = await DirectMessageService().getHiddenMessageIdsForConversation(key);
    if (!mounted) return;
    setState(() {
      _clearedBeforeUtc = cleared;
      _locallyDeletedMessageIds.addAll(hidden);
    });
  }

  @override
  void dispose() {
    _textController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadMatchDetails() async {
    try {
      final res = await SupabaseService.client
          .from('active_matches')
          .select('team1_id, team2_id')
          .eq('id', widget.matchId)
          .maybeSingle();

      if (res != null) {
        final t1 = res['team1_id']?.toString() ?? '';
        final t2 = res['team2_id']?.toString() ?? '';

        final t1Data = await _teamService.getTeam(t1);
        final t2Data = await _teamService.getTeam(t2);

        if (mounted) {
          setState(() {
            if (t1Data != null) _resolvedTeam1Name = t1Data.name;
            if (t2Data != null) _resolvedTeam2Name = t2Data.name;
          });
        }
      }
    } catch (e) {
      debugPrint('[MatchChat] Error loading match details: $e');
    }
  }

  /// Instant message sending with Optimistic UI updates
  Future<void> _sendMessage({required String message, String messageType = 'text'}) async {
    final text = message.trim();
    if (text.isEmpty) return;

    _textController.clear();

    final myUuid = _resolvedMyTeamId.isNotEmpty ? SupabaseService.toUuid(_resolvedMyTeamId) : null;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final tempId = 'temp_${DateTime.now().microsecondsSinceEpoch}';

    // 1. Optimistic Local Injection (Appears on screen instantly)
    final localMsg = {
      'id': tempId,
      'match_id': widget.matchId,
      'sender_team_id': myUuid ?? _resolvedMyTeamId,
      'sender_id': myUuid ?? 'team',
      'sender_name': _resolvedTeam1Name,
      'message': text,
      'message_type': messageType,
      'created_at': nowIso,
      'is_optimistic': true,
    };

    setState(() {
      _optimisticMessages.add(localMsg);
    });

    _scrollToBottom();

    // 2. Background Asynchronous Network Request
    try {
      try {
        await SupabaseService.client.from('match_messages').insert({
          'match_id': widget.matchId,
          if (myUuid != null) 'sender_team_id': myUuid,
          'message': text,
          'message_type': messageType,
        });
      } catch (e) {
        debugPrint('[MatchChat] fallback match_chat: $e');
        await SupabaseService.client.from('match_chat').insert({
          'match_id': widget.matchId,
          'sender_id': myUuid ?? 'team',
          'sender_name': _resolvedTeam1Name,
          'message': text,
          'message_type': messageType,
        });
      }
    } catch (e) {
      debugPrint('[MatchChat] Error sending message: $e');
      if (mounted) {
        setState(() {
          _optimisticMessages.removeWhere((m) => m['id'] == tempId);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('err_message_send_failed'.tr(args: [e.toString()])),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    }
  }

  Future<void> _deleteSingleMessage(String msgId) async {
    if (msgId.isEmpty) return;
    final lowerId = msgId.trim().toLowerCase();

    setState(() {
      _locallyDeletedMessageIds.add(msgId);
      _locallyDeletedMessageIds.add(lowerId);
      _optimisticMessages.removeWhere((m) => m['id']?.toString() == msgId);
    });

    try {
      // Strictly per-user soft hide — never hard-delete shared match messages for opponents
      await DirectMessageService().hideGenericMessageForMe(
        conversationKey: 'match:${widget.matchId.trim()}',
        messageId: msgId,
      );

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
      debugPrint('[MatchChat] Error hiding message: $e');
    }
  }

  Future<void> _confirmClearChat() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: cardBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: cardBorder),
        ),
        title: const Row(
          children: [
            Icon(Icons.delete_sweep_rounded, color: Color(0xFFFF4655), size: 24),
            SizedBox(width: 8),
            Text(
              'Clear Match Chat for You?',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16),
            ),
          ],
        ),
        content: const Text(
          'This clears the match chat from your view only. Other participants will still keep their messages.',
          style: TextStyle(color: Colors.white70, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear for Me', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    final nowUtc = DateTime.now().toUtc();
    setState(() {
      _optimisticMessages.clear();
      _clearedBeforeUtc = nowUtc.add(const Duration(seconds: 2));
    });

    try {
      // Strictly per-user soft clear — never hard-delete shared match_messages or match_chat rows
      await DirectMessageService().clearGenericConversationForMe(
        conversationKey: 'match:${widget.matchId.trim()}',
        beforeUtc: nowUtc,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Match chat cleared for you'),
            backgroundColor: Color(0xFF2E7D32),
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      debugPrint('[MatchChat] Error clearing chat for user: $e');
    }
  }

  void _showMessageOptions(Map<String, dynamic> msg) {
    final msgId = msg['id']?.toString() ?? '';
    final text = msg['message']?.toString() ?? '';

    showModalBottomSheet(
      context: context,
      backgroundColor: cardBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: cardBorder,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 10),
            ListTile(
              leading: const Icon(Icons.copy_rounded, color: neonCyan),
              title: const Text('Copy Text', style: TextStyle(color: Colors.white, fontSize: 14)),
              onTap: () {
                Navigator.pop(ctx);
                Clipboard.setData(ClipboardData(text: text));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Copied to clipboard'), duration: Duration(seconds: 1)),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded, color: Color(0xFFFF4655)),
              title: const Text(
                'Delete Message',
                style: TextStyle(color: Color(0xFFFF4655), fontWeight: FontWeight.bold, fontSize: 14),
              ),
              onTap: () {
                Navigator.pop(ctx);
                _deleteSingleMessage(msgId);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent + 120,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  /// Merges stream data with optimistic items to eliminate duplicates
  List<Map<String, dynamic>> _mergeMessages(List<Map<String, dynamic>> streamMessages) {
    final myAuthUid = (SupabaseService.client.auth.currentUser?.id ?? '').trim().toLowerCase();
    final filteredStream = streamMessages.where((sm) {
      final id = sm['id']?.toString() ?? '';
      if (_locallyDeletedMessageIds.contains(id) ||
          _locallyDeletedMessageIds.contains(id.toLowerCase())) {
        return false;
      }
      final deletedFor = sm['deleted_for'];
      if (deletedFor is List &&
          myAuthUid.isNotEmpty &&
          deletedFor.any((e) => e.toString().trim().toLowerCase() == myAuthUid)) {
        return false;
      }
      if (_clearedBeforeUtc != null) {
        final createdUtc = DirectMessageService.parseToUtc(sm['created_at']);
        if (createdUtc != null && !createdUtc.isAfter(_clearedBeforeUtc!)) {
          return false;
        }
      }
      return true;
    }).toList();

    final merged = List<Map<String, dynamic>>.from(filteredStream);

    for (final opt in _optimisticMessages) {
      final optId = opt['id']?.toString() ?? '';
      if (_locallyDeletedMessageIds.contains(optId) ||
          _locallyDeletedMessageIds.contains(optId.toLowerCase())) continue;

      final alreadyPresent = filteredStream.any((sm) {
        final sameMsg = (sm['message'] ?? '') == opt['message'];
        final sameType = (sm['message_type'] ?? 'text') == opt['message_type'];
        final smTime = DateTime.tryParse(sm['created_at']?.toString() ?? '');
        final optTime = DateTime.tryParse(opt['created_at']?.toString() ?? '');

        if (sameMsg && sameType && smTime != null && optTime != null) {
          return smTime.difference(optTime).inSeconds.abs() <= 10;
        }
        return false;
      });

      if (!alreadyPresent) {
        merged.add(opt);
      }
    }

    merged.sort((a, b) {
      final aD = a['created_at']?.toString() ?? '';
      final bD = b['created_at']?.toString() ?? '';
      return aD.compareTo(bD);
    });

    return merged;
  }

  void _showUidShareDialog() {
    final roomIdController = TextEditingController();
    final passController = TextEditingController();
    String selectedMode = 'TDM 4v4';

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: cardBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: cardBorder),
          ),
          title: Row(
            children: [
              const Text('🔑', style: TextStyle(fontSize: 22)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'dialog_share_room_uid_title'.tr(),
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16),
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
                  'label_send_room_details'.tr(),
                  style: const TextStyle(color: Colors.white60, fontSize: 12),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: roomIdController,
                  keyboardType: TextInputType.number,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                  decoration: InputDecoration(
                    labelText: 'label_room_id'.tr(),
                    labelStyle: const TextStyle(color: Colors.white54),
                    hintText: 'e.g. 1234567',
                    hintStyle: const TextStyle(color: Colors.white24),
                    filled: true,
                    fillColor: darkBg,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: const BorderSide(color: cardBorder),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: passController,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                  decoration: InputDecoration(
                    labelText: 'label_password'.tr(),
                    labelStyle: const TextStyle(color: Colors.white54),
                    hintText: 'e.g. 1234',
                    hintStyle: const TextStyle(color: Colors.white24),
                    filled: true,
                    fillColor: darkBg,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: const BorderSide(color: cardBorder),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Text('label_game_mode'.tr(), style: const TextStyle(color: Colors.white60, fontSize: 12)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: ['TDM 4v4', 'Classic Squad', 'Gun Game', 'Sniper Training'].map((m) {
                    final isSel = selectedMode == m;
                    return ChoiceChip(
                      label: Text(
                        m,
                        style: TextStyle(
                          color: isSel ? Colors.black : Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      selected: isSel,
                      selectedColor: const Color(0xFFFFD700),
                      backgroundColor: darkBg,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                      side: BorderSide(color: isSel ? const Color(0xFFFFD700) : cardBorder),
                      onSelected: (_) => setDialogState(() => selectedMode = m),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text('cancel'.tr(), style: const TextStyle(color: Colors.white54)),
            ),
            ElevatedButton.icon(
              onPressed: () {
                final rId = roomIdController.text.trim();
                final pass = passController.text.trim();
                if (rId.isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('err_room_id_mandatory'.tr()), backgroundColor: const Color(0xFFFF4655)),
                  );
                  return;
                }
                Navigator.pop(ctx);
                final formattedMsg = "ROOM ID: $rId | PASS: ${pass.isNotEmpty ? pass : 'None'} | $selectedMode";
                _sendMessage(message: formattedMsg, messageType: 'uid_share');
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFFFFD700),
                foregroundColor: Colors.black,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              icon: const Icon(Icons.send_rounded, size: 16),
              label: Text('btn_share_kara'.tr(), style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDateSeparator(String text) {
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 14),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: neonBlue.withOpacity(0.4), width: 1),
        ),
        child: Text(
          text,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: 12,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final opponentName = _resolvedTeam2Name.isNotEmpty ? _resolvedTeam2Name : 'Opponent';

    return Scaffold(
      backgroundColor: darkBg,
      appBar: AppBar(
        backgroundColor: darkBg,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: neonCyan, size: 22),
          onPressed: () => Navigator.pop(context),
        ),
        titleSpacing: 0,
        title: Row(
          children: [
            Stack(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: neonBlue.withOpacity(0.6), width: 1.5),
                  ),
                  child: const Center(
                    child: Icon(Icons.shield_rounded, color: neonCyan, size: 24),
                  ),
                ),
                Positioned(
                  bottom: 0,
                  right: 0,
                  child: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: neonGreen,
                      shape: BoxShape.circle,
                      border: Border.all(color: darkBg, width: 2),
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
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  opponentName,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 2),
                const Text(
                  'PUBG • Online',
                  style: TextStyle(
                    color: neonGreen,
                    fontWeight: FontWeight.w600,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Share Room Credentials',
            icon: const Icon(Icons.vpn_key_rounded, color: Color(0xFFFFD700), size: 22),
            onPressed: _showUidShareDialog,
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert, color: Colors.white70),
            color: cardBg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: cardBorder),
            ),
            onSelected: (val) {
              if (val == 'clear_chat') {
                _confirmClearChat();
              }
            },
            itemBuilder: (context) => [
              const PopupMenuItem(
                value: 'clear_chat',
                child: Row(
                  children: [
                    Icon(Icons.delete_sweep_rounded, color: Color(0xFFFF4655), size: 18),
                    SizedBox(width: 8),
                    Text('Clear Chat', style: TextStyle(color: Color(0xFFFF4655), fontWeight: FontWeight.bold)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
          // Real-time Messages Stream + Optimistic Cache
          Expanded(
            child: StreamBuilder<List<Map<String, dynamic>>>(
              stream: SupabaseService.client
                  .from('match_messages')
                  .stream(primaryKey: ['id'])
                  .eq('match_id', widget.matchId),
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return _buildFallbackChatStream();
                }

                if (snapshot.connectionState == ConnectionState.waiting &&
                    !snapshot.hasData &&
                    _optimisticMessages.isEmpty) {
                  return const Center(child: CircularProgressIndicator(color: neonCyan));
                }

                final rawStream = snapshot.data ?? [];
                final messages = _mergeMessages(rawStream);

                if (messages.isEmpty) {
                  return _buildEmptyChatPlaceholder();
                }

                return ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  itemCount: messages.length + 1,
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return _buildDateSeparator('Today');
                    }
                    final msg = messages[index - 1];
                    return _buildMessageBubble(msg);
                  },
                );
              },
            ),
          ),

          _buildBottomInputArea(),
        ],
      ),
    );
  }

  Widget _buildFallbackChatStream() {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: SupabaseService.client
          .from('match_chat')
          .stream(primaryKey: ['id'])
          .eq('match_id', widget.matchId),
      builder: (context, snap) {
        final rawStream = snap.data ?? [];
        final messages = _mergeMessages(rawStream);

        if (messages.isEmpty) return _buildEmptyChatPlaceholder();

        return ListView.builder(
          controller: _scrollController,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          itemCount: messages.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) return _buildDateSeparator('Today');
            return _buildMessageBubble(messages[index - 1]);
          },
        );
      },
    );
  }

  Widget _buildEmptyChatPlaceholder() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: cardBg,
              shape: BoxShape.circle,
              border: Border.all(color: cardBorder),
            ),
            child: const Icon(Icons.forum_outlined, color: neonCyan, size: 36),
          ),
          const SizedBox(height: 12),
          const Text(
            'Private Match Room',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16),
          ),
          const SizedBox(height: 6),
          Text(
            'match_empty_chat_desc'.tr(),
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white54, fontSize: 12.5),
          ),
        ],
      ),
    );
  }

  Widget _buildMessageBubble(Map<String, dynamic> msg) {
    final text = msg['message']?.toString() ?? '';
    final type = (msg['message_type'] ?? 'text').toString();
    final senderTeamId = (msg['sender_team_id'] ?? msg['sender_id'])?.toString() ?? '';
    final createdAtRaw = msg['created_at'];

    final myUuid = _resolvedMyTeamId.isNotEmpty ? SupabaseService.toUuid(_resolvedMyTeamId).toLowerCase() : '';
    final isMe = senderTeamId.toLowerCase() == myUuid || senderTeamId.toLowerCase() == _resolvedMyTeamId.toLowerCase();

    String timeStr = '';
    if (createdAtRaw != null) {
      final dt = LocalTimeUtils.tryParseLocal(createdAtRaw);
      if (dt != null) {
        timeStr = DateFormat('hh:mm a').format(dt);
      }
    } else {
      timeStr = DateFormat('hh:mm a').format(DateTime.now());
    }

    final bool isUidShare = type == 'uid_share' || text.toUpperCase().contains('ROOM ID:');

    if (isUidShare) {
      return GestureDetector(
        onLongPress: () => _showMessageOptions(msg),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 8),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xFFFFD700), width: 1.5),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFFFD700).withOpacity(0.12),
                blurRadius: 10,
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.vpn_key_rounded, color: Color(0xFFFFD700), size: 18),
                      const SizedBox(width: 6),
                      Text(
                        'match_credentials_title'.tr(),
                        style: const TextStyle(
                          color: Color(0xFFFFD700),
                          fontWeight: FontWeight.w900,
                          fontSize: 12,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                  InkWell(
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: text));
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('msg_room_info_copied'.tr()),
                          backgroundColor: neonGreen,
                        ),
                      );
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFD700),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.copy_rounded, size: 12, color: Colors.black),
                          const SizedBox(width: 3),
                          Text('btn_copy'.tr(), style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 10.5)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                text,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                  fontFamily: 'monospace',
                ),
              ),
              if (timeStr.isNotEmpty) ...[
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.bottomRight,
                  child: Text(timeStr, style: const TextStyle(color: Colors.white38, fontSize: 10)),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return GestureDetector(
      onLongPress: () => _showMessageOptions(msg),
      child: Align(
        alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 6),
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.75,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: isMe ? null : cardBg,
            gradient: isMe
                ? const LinearGradient(
                    colors: [Color(0xFF1877F2), Color(0xFF00A3FF)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  )
                : null,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isMe ? neonCyan.withOpacity(0.5) : cardBorder,
              width: 1.2,
            ),
            boxShadow: [
              if (isMe)
                BoxShadow(
                  color: neonCyan.withOpacity(0.2),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                text,
                style: const TextStyle(color: Colors.white, fontSize: 13.5, height: 1.3),
              ),
              const SizedBox(height: 4),
              Align(
                alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
                child: Text(
                  timeStr,
                  style: TextStyle(
                    color: isMe ? Colors.white70 : Colors.white38,
                    fontSize: 10.5,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBottomInputArea() {
    return Container(
      padding: EdgeInsets.only(
        left: 14,
        right: 14,
        top: 10,
        bottom: MediaQuery.of(context).padding.bottom + 10,
      ),
      decoration: const BoxDecoration(
        color: darkBg,
        border: Border(top: BorderSide(color: cardBorder, width: 0.8)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Container(
              height: 44,
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: cardBorder),
              ),
              child: TextField(
                controller: _textController,
                style: const TextStyle(color: Colors.white, fontSize: 13.5),
                textInputAction: TextInputAction.send,
                onSubmitted: (val) => _sendMessage(message: val),
                decoration: const InputDecoration(
                  hintText: 'Type message...',
                  hintStyle: TextStyle(color: Colors.white38, fontSize: 13),
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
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
              icon: const Icon(Icons.send_rounded, color: Colors.white, size: 18),
              onPressed: () => _sendMessage(message: _textController.text),
            ),
          ),
        ],
      ),
    );
  }
}
