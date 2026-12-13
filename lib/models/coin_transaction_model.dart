class CoinTransaction {
  final String id;
  final String userId;
  final String type; // 'daily_bonus', 'ad_reward', 'room_host_hold', 'entry_fee', 'win_prize', 'refund', 'admin_bonus', 'referral'
  final int amount; // positive for income, negative for expense/escrow hold
  final String status; // 'completed', 'pending', 'refunded'
  final DateTime timestamp;
  final String title;
  final String description;
  final String? roomId;

  const CoinTransaction({
    required this.id,
    required this.userId,
    required this.type,
    required this.amount,
    this.status = 'completed',
    required this.timestamp,
    required this.title,
    this.description = '',
    this.roomId,
  });

  bool get isCredit => amount > 0;

  factory CoinTransaction.fromFirestore(dynamic doc) => CoinTransaction.fromSupabase(doc);
  factory CoinTransaction.fromSupabase(dynamic doc) {
    if (doc == null) return CoinTransaction.fromMap({}, '');
    try {
      final data = (doc as dynamic).data();
      if (data is Map<String, dynamic>) {
        return CoinTransaction.fromMap(data, (doc as dynamic).id?.toString());
      }
    } catch (_) {}
    if (doc is Map<String, dynamic>) {
      return CoinTransaction.fromMap(doc, doc['id']?.toString());
    }
    return CoinTransaction.fromMap({}, '');
  }

  factory CoinTransaction.fromMap(Map<String, dynamic> data, [String? id]) {
    DateTime time = DateTime.now();
    final rawTime = data['timestamp'] ?? data['createdAt'] ?? data['created_at'];
    if (rawTime is DateTime) {
      time = rawTime;
    } else if (rawTime is String) {
      time = DateTime.tryParse(rawTime) ?? time;
    } else if (rawTime is int) {
      time = DateTime.fromMillisecondsSinceEpoch(rawTime);
    } else {
      try {
        time = (rawTime as dynamic)?.toDate() ?? time;
      } catch (_) {}
    }

    final userId = data['userId'] ?? data['to'] ?? data['from'] ?? '';
    final type = data['type'] ?? 'admin_bonus';
    int amount = (data['amount'] as num?)?.toInt() ?? 0;
    String description = (data['description'] as String?)?.trim() ?? '';

    // Fix for legacy escrow transfer transactions that had amount == 0
    if (amount == 0 && (type == 'escrow_transferred' || type == 'escrow_release')) {
      final match = RegExp(r'(\d+)').firstMatch(description);
      if (match != null) {
        final parsed = int.tryParse(match.group(1) ?? '0') ?? 0;
        if (parsed > 0) {
          amount = -parsed;
        }
      }
    }

    String title = (data['title'] as String?)?.trim() ?? '';
    if (title.isEmpty) {
      switch (type) {
        case 'win_reward':
        case 'win_prize':
          title = 'Match Victory Reward 🏆';
          break;
        case 'escrow_release':
        case 'escrow_transferred':
          title = 'Escrow Released to Winner 🏆';
          break;
        case 'escrow_hold':
          title = 'Entry Fee Escrow 🔒';
          break;
        case 'escrow_refund':
          title = 'Escrow Refund ↩️';
          break;
        case 'room_host_hold':
          title = 'Room Prize Held 🔒';
          break;
        case 'entry_fee':
          title = 'Room Entry Fee 🎮';
          break;
        case 'team_wallet_tournament_entry':
          title = 'Weekly Tournament Entry (Team Wallet) 🏆';
          break;
        case 'team_wallet_tournament_refund':
          title = 'Tournament Entry Refund (Team Wallet) ↩️';
          break;
        case 'refund':
          title = 'Coins Refunded ↩️';
          break;
        case 'ad_reward':
          title = 'Watch Ad Reward 📺';
          break;
        case 'daily_bonus':
        case 'daily_login':
          title = 'Daily Login Bonus 📅';
          break;
        case 'news_read':
          title = 'Gaming News Read 📰';
          break;
        case 'post_created':
          title = 'Community Post ✍️';
          break;
        case 'helpful_received':
          title = 'Helpful Upvote 🌟';
          break;
        case 'referral':
          title = 'Friend Referral 🤝';
          break;
        case 'admin_bonus':
          title = 'Welcome Bonus 🎁';
          break;
        default:
          title = amount >= 0 ? 'Coins Added 🪙' : 'Coins Deducted 🪙';
      }
    }

    if (description.isEmpty) {
      if (type == 'win_reward' || type == 'win_prize') {
        description = 'Won match and claimed reward';
      } else if (type == 'escrow_release' || type == 'escrow_transferred') {
        description = 'Transferred ${amount.abs()} Coins escrow prize to winner';
      } else if (type == 'escrow_hold') {
        description = 'Slot registration escrow hold';
      } else if (type == 'escrow_refund') {
        description = 'Room slot cancelled or refunded';
      } else if (amount > 0) {
        description = '+$amount Coins added to your wallet';
      } else if (amount < 0) {
        description = '${amount.abs()} Coins deducted from your wallet';
      } else {
        description = 'Coin activity recorded';
      }
    }

    return CoinTransaction(
      id: data['id'] ?? id ?? '',
      userId: userId,
      type: type,
      amount: amount,
      status: data['status'] ?? 'completed',
      timestamp: time,
      title: title,
      description: description,
      roomId: data['roomId'] ?? data['squadId'],
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'userId': userId,
      'type': type,
      'amount': amount,
      'status': status,
      'timestamp': timestamp.toIso8601String(),
      'title': title,
      'description': description,
      'roomId': roomId,
    };
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'userId': userId,
      'type': type,
      'amount': amount,
      'status': status,
      'timestamp': timestamp.toIso8601String(),
      'title': title,
      'description': description,
      'roomId': roomId,
    };
  }
}
