// ===============================================================================
// ADMIN REFERRALS TRACKER TAB — Unified Referrals & Rewards Tracker
// Reads & merges `public.users.referred_by`, `public.referrals`, and referral
// `coin_transactions` so the list always matches the dashboard badge count.
// ===============================================================================

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../services/coin_wallet_service.dart';
import '../../services/supabase_service.dart';
import '../../services/theme_service.dart';
import '../../utils/local_time_utils.dart';
import '../gamer_profile_screen.dart';

class _ReferralRecordView {
  final String key;
  final String referrerId;
  final String referrerName;
  final String referrerUsername;
  final String referredId;
  final String referredName;
  final String referredUsername;
  final String referralCode;
  final int rewardCoins;
  final bool isRewardCredited;
  final bool canOpenReferrerProfile;
  final bool canOpenReferredProfile;
  final DateTime? createdAt;

  const _ReferralRecordView({
    required this.key,
    required this.referrerId,
    required this.referrerName,
    required this.referrerUsername,
    required this.referredId,
    required this.referredName,
    required this.referredUsername,
    required this.referralCode,
    required this.rewardCoins,
    required this.isRewardCredited,
    required this.canOpenReferrerProfile,
    required this.canOpenReferredProfile,
    required this.createdAt,
  });

  String get searchableText => [
        referrerId,
        referrerName,
        referrerUsername,
        referredId,
        referredName,
        referredUsername,
        referralCode,
      ].join(' ').toLowerCase();
}

class AdminReferralsTrackerTab extends StatefulWidget {
  const AdminReferralsTrackerTab({super.key});

  @override
  State<AdminReferralsTrackerTab> createState() => AdminReferralsTrackerTabState();
}

class AdminReferralsTrackerTabState extends State<AdminReferralsTrackerTab> {
  final TextEditingController _searchController = TextEditingController();
  final CoinWalletService _walletService = CoinWalletService();

  String _searchQuery = '';
  bool _isLoading = true;
  String? _errorMessage;
  List<_ReferralRecordView> _records = const [];

  @override
  void initState() {
    super.initState();
    // Instant initial render from cachedUsers so admin never sees a false empty flash
    if (SupabaseService.cachedUsers.isNotEmpty) {
      _records = _buildMergedRecords(
        users: SupabaseService.cachedUsers,
        referralTableRows: const [],
        referralTransactions: SupabaseService.cachedCoinTransactions,
      );
      _isLoading = false;
    }
    _loadReferrals();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadReferrals() async {
    if (mounted && _records.isEmpty) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    try {
      // 1. Authoritative users list (same source as Admin Dashboard Referrals badge)
      List<Map<String, dynamic>> users = const [];
      try {
        final fetched = await SupabaseService.query(
          'users',
          select: 'id, uid, username, display_name, referred_by, coins, created_at',
          order: 'created_at.desc',
          limit: 5000,
        );
        if (fetched.isNotEmpty) {
          users = fetched;
        } else {
          users = SupabaseService.cachedUsers;
        }
      } catch (_) {
        users = SupabaseService.cachedUsers;
      }

      // 2. Optional `public.referrals` table rows (best-effort if table exists)
      List<Map<String, dynamic>> referralRows = const [];
      try {
        final rawRows = await SupabaseService.client
            .from('referrals')
            .select()
            .order('created_at', ascending: false)
            .limit(2000)
            .timeout(const Duration(seconds: 6));
        if (rawRows is List) {
          referralRows = rawRows
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList();
        }
      } catch (e) {
        debugPrint('[AdminReferralsTrackerTab] referrals table notice: $e');
      }

      // 3. Referral coin transactions to verify credited coins accurately
      List<Map<String, dynamic>> referralTxs = const [];
      try {
        final rawTx = await SupabaseService.client
            .from('coin_transactions')
            .select('user_id, amount, type, reference_id, created_at')
            .eq('type', 'referral')
            .order('created_at', ascending: false)
            .limit(2000)
            .timeout(const Duration(seconds: 6));
        if (rawTx is List) {
          referralTxs = rawTx
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList();
        }
      } catch (_) {
        referralTxs = SupabaseService.cachedCoinTransactions;
      }

      final merged = _buildMergedRecords(
        users: users,
        referralTableRows: referralRows,
        referralTransactions: referralTxs,
      );

      if (!mounted) return;
      setState(() {
        _records = merged;
        _isLoading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = e.toString();
      });
    }
  }

  DateTime? _parseDate(dynamic raw) {
    return LocalTimeUtils.tryParseLocal(raw);
  }

  bool _isInvalidPlaceholderReferral(String raw) {
    final normalized =
        raw.replaceFirst(RegExp(r'^@+'), '').trim().toLowerCase();
    return normalized == 'hhh';
  }

  bool _isInvalidReferralToken(String raw) {
    final normalized =
        raw.replaceFirst(RegExp(r'^@+'), '').trim().toLowerCase();
    return normalized.isEmpty ||
        normalized == 'null' ||
        normalized == 'none' ||
        normalized == 'n/a' ||
        normalized == 'hhh';
  }

  void _openUserProfile(String userId) {
    final targetId = userId.trim();
    if (targetId.isEmpty) return;
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => GamerProfileScreen(userId: targetId)),
    );
  }

  String _bestUserName(Map<String, dynamic>? row, {String fallback = 'Gamer'}) {
    if (row == null) return fallback;
    final display = (row['display_name'] ?? row['full_name'] ?? '').toString().trim();
    final username = (row['username'] ?? '').toString().trim();
    if (display.isNotEmpty) return display;
    if (username.isNotEmpty) return '@$username';
    return fallback;
  }

  List<_ReferralRecordView> _buildMergedRecords({
    required List<Map<String, dynamic>> users,
    required List<Map<String, dynamic>> referralTableRows,
    required List<Map<String, dynamic>> referralTransactions,
  }) {
    // Index all users by id, uid, username, and generated GK referral code
    final Map<String, Map<String, dynamic>> userIndex = {};
    for (final u in users) {
      final id = (u['id'] ?? '').toString().trim();
      final uid = (u['uid'] ?? '').toString().trim();
      final username = (u['username'] ?? '').toString().trim();
      if (id.isNotEmpty) {
        userIndex[id.toLowerCase()] = u;
        userIndex[_walletService.getReferralCode(id).toLowerCase()] = u;
      }
      if (uid.isNotEmpty) {
        userIndex[uid.toLowerCase()] = u;
        userIndex[_walletService.getReferralCode(uid).toLowerCase()] = u;
      }
      if (username.isNotEmpty) {
        userIndex[username.toLowerCase()] = u;
        userIndex['@${username.toLowerCase()}'] = u;
      }
    }

    // Index referral coin credits by user_id
    final Map<String, int> creditedCoinsByUser = {};
    for (final tx in referralTransactions) {
      final type = (tx['type'] ?? '').toString().trim().toLowerCase();
      if (type != 'referral') continue;
      final txUid = (tx['user_id'] ?? '').toString().trim().toLowerCase();
      final amount = (tx['amount'] as num?)?.toInt() ?? 0;
      if (txUid.isNotEmpty && amount > 0) {
        final existing = creditedCoinsByUser[txUid] ?? 0;
        if (amount > existing) {
          creditedCoinsByUser[txUid] = amount;
        }
      }
    }

    // Index `public.referrals` rows by referred_id for enrichment & deduplication
    final Map<String, Map<String, dynamic>> referralsByReferredId = {};
    for (final row in referralTableRows) {
      final refdId = (row['referred_id'] ?? row['referred_user_id'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      if (refdId.isNotEmpty) {
        referralsByReferredId[refdId] = row;
      }
    }

    final Map<String, _ReferralRecordView> mergedByKey = {};

    // A. Build records from every user with `referred_by` set (matches Dashboard badge 1-to-1)
    for (final u in users) {
      final referredId = (u['id'] ?? u['uid'] ?? '').toString().trim();
      final rawRefBy = (u['referred_by'] ?? '').toString().trim();
      if (referredId.isEmpty || _isInvalidReferralToken(rawRefBy)) {
        continue;
      }
      if (rawRefBy.toLowerCase() == referredId.toLowerCase()) {
        continue;
      }

      final referredKey = referredId.toLowerCase();
      final referrerLookupKey = rawRefBy.replaceFirst(RegExp(r'^@+'), '').trim().toLowerCase();
      final referrerRow = userIndex[referrerLookupKey] ?? userIndex[rawRefBy.toLowerCase()];
      final tableRow = referralsByReferredId[referredKey];

      final resolvedReferrerId =
          (referrerRow?['id'] ?? referrerRow?['uid'] ?? tableRow?['referrer_id'] ?? rawRefBy)
              .toString()
              .trim();
      final referrerUsername =
          (referrerRow?['username'] ?? '').toString().trim();
      final referrerName = referrerRow != null
          ? _bestUserName(referrerRow)
          : ((tableRow?['referrer_name'] ?? tableRow?['referrer'] ?? '').toString().trim().isNotEmpty
              ? (tableRow?['referrer_name'] ?? tableRow?['referrer']).toString().trim()
              : rawRefBy);

      final referredUsername = (u['username'] ?? '').toString().trim();
      final referredName = _bestUserName(
        u,
        fallback: (tableRow?['referred_name'] ?? tableRow?['referred'] ?? 'New User')
            .toString()
            .trim(),
      );

      final tableCode = (tableRow?['referral_code'] ?? '').toString().trim();
      final referralCode = tableCode.isNotEmpty
          ? tableCode.toUpperCase()
          : (referrerRow != null
              ? _walletService.getReferralCode(resolvedReferrerId)
              : rawRefBy.toUpperCase());

      // Remove invalid placeholder/test "HHH" referral records while keeping valid ones intact
      if (_isInvalidPlaceholderReferral(resolvedReferrerId) ||
          _isInvalidPlaceholderReferral(referrerName) ||
          _isInvalidPlaceholderReferral(referrerUsername) ||
          _isInvalidPlaceholderReferral(referredName) ||
          _isInvalidPlaceholderReferral(referredUsername) ||
          _isInvalidPlaceholderReferral(referralCode)) {
        continue;
      }

      final txCoins = creditedCoinsByUser[referredKey] ??
          creditedCoinsByUser[(u['uid'] ?? '').toString().trim().toLowerCase()] ??
          0;
      final tableCoins = (tableRow?['reward_coins'] as num?)?.toInt() ??
          (tableRow?['coins'] as num?)?.toInt() ??
          0;
      final isCredited = txCoins > 0 || tableCoins > 0;
      final displayCoins = txCoins > 0
          ? txCoins
          : (tableCoins > 0 ? tableCoins : CoinWalletService.referralBonusCoins);

      final createdAt = _parseDate(tableRow?['created_at']) ?? _parseDate(u['created_at']);
      final bool hasReferrerProfile =
          referrerRow != null ||
          (tableRow?['referrer_id'] ?? '').toString().trim().isNotEmpty;

      mergedByKey[referredKey] = _ReferralRecordView(
        key: referredKey,
        referrerId: resolvedReferrerId,
        referrerName: referrerName,
        referrerUsername: referrerUsername,
        referredId: referredId,
        referredName: referredName,
        referredUsername: referredUsername,
        referralCode: referralCode,
        rewardCoins: displayCoins,
        isRewardCredited: isCredited,
        canOpenReferrerProfile: hasReferrerProfile && resolvedReferrerId.isNotEmpty,
        canOpenReferredProfile: referredId.isNotEmpty,
        createdAt: createdAt,
      );
    }

    // B. Merge any extra rows present only in `public.referrals`
    for (final row in referralTableRows) {
      final referredId = (row['referred_id'] ?? row['referred_user_id'] ?? row['id'] ?? '')
          .toString()
          .trim();
      if (referredId.isEmpty) continue;
      final key = referredId.toLowerCase();
      if (mergedByKey.containsKey(key)) continue;

      final referrerId = (row['referrer_id'] ?? '').toString().trim();
      final referrerRow = userIndex[referrerId.toLowerCase()];
      final referredRow = userIndex[key];

      final referrerName = referrerRow != null
          ? _bestUserName(referrerRow)
          : (row['referrer_name'] ?? row['referrer'] ?? 'User').toString().trim();
      final referredName = referredRow != null
          ? _bestUserName(referredRow)
          : (row['referred_name'] ?? row['referred'] ?? 'New User').toString().trim();
      final referrerUsername = (referrerRow?['username'] ?? '').toString().trim();
      final referredUsername = (referredRow?['username'] ?? '').toString().trim();
      final referralCode = (row['referral_code'] ?? '').toString().trim().isNotEmpty
          ? row['referral_code'].toString().trim().toUpperCase()
          : (referrerId.isNotEmpty ? _walletService.getReferralCode(referrerId) : 'REFERRAL');

      if (_isInvalidPlaceholderReferral(referrerId) ||
          _isInvalidPlaceholderReferral(referrerName) ||
          _isInvalidPlaceholderReferral(referrerUsername) ||
          _isInvalidPlaceholderReferral(referredId) ||
          _isInvalidPlaceholderReferral(referredName) ||
          _isInvalidPlaceholderReferral(referredUsername) ||
          _isInvalidPlaceholderReferral(referralCode)) {
        continue;
      }

      final rewardCoins = (row['reward_coins'] as num?)?.toInt() ??
          (row['coins'] as num?)?.toInt() ??
          CoinWalletService.referralBonusCoins;

      final String resolvedRefId =
          (referrerRow?['id'] ?? referrerRow?['uid'] ?? referrerId).toString().trim();
      final String resolvedRefdId =
          (referredRow?['id'] ?? referredRow?['uid'] ?? referredId).toString().trim();

      mergedByKey[key] = _ReferralRecordView(
        key: key,
        referrerId: resolvedRefId,
        referrerName: referrerName.isNotEmpty ? referrerName : 'User',
        referrerUsername: referrerUsername,
        referredId: resolvedRefdId,
        referredName: referredName.isNotEmpty ? referredName : 'New User',
        referredUsername: referredUsername,
        referralCode: referralCode,
        rewardCoins: rewardCoins,
        isRewardCredited: true,
        canOpenReferrerProfile: resolvedRefId.isNotEmpty && (referrerRow != null || referrerId.isNotEmpty),
        canOpenReferredProfile: resolvedRefdId.isNotEmpty,
        createdAt: _parseDate(row['created_at']),
      );
    }

    final list = mergedByKey.values.toList();
    list.sort((a, b) {
      final aMs = a.createdAt?.millisecondsSinceEpoch ?? 0;
      final bMs = b.createdAt?.millisecondsSinceEpoch ?? 0;
      return bMs.compareTo(aMs);
    });
    return list;
  }

  String _formatDate(DateTime? dt) {
    if (dt == null) return '';
    return DateFormat('dd MMM yyyy • hh:mm a').format(dt.toLocal());
  }

  Widget _buildClickableUserChip({
    required String label,
    required String userId,
    required bool enabled,
    required Color accentColor,
  }) {
    final child = Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: accentColor.withOpacity(enabled ? 0.12 : 0.06),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
          color: accentColor.withOpacity(enabled ? 0.4 : 0.18),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                color: enabled ? accentColor : ThemeService.textPrimary,
                fontWeight: FontWeight.w800,
                fontSize: 12.2,
                decoration: enabled ? TextDecoration.underline : TextDecoration.none,
                decorationColor: accentColor.withOpacity(0.75),
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (enabled) ...[
            const SizedBox(width: 3),
            Icon(Icons.open_in_new_rounded, size: 11, color: accentColor),
          ],
        ],
      ),
    );

    if (!enabled) return child;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: () => _openUserProfile(userId),
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _records.where((rec) {
      if (_searchQuery.isEmpty) return true;
      return rec.searchableText.contains(_searchQuery);
    }).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchController,
                  onChanged: (val) => setState(() => _searchQuery = val.trim().toLowerCase()),
                  style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: 'Search referrer, referred user, or code...',
                    hintStyle: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
                    prefixIcon: const Icon(Icons.people_alt_rounded, color: Color(0xFF38BDF8), size: 18),
                    suffixIcon: _searchQuery.isNotEmpty
                        ? IconButton(
                            icon: Icon(Icons.clear, color: ThemeService.textSecondary, size: 16),
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _searchQuery = '');
                            },
                          )
                        : null,
                    filled: true,
                    fillColor: ThemeService.card,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: ThemeService.border),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                decoration: BoxDecoration(
                  color: ThemeService.card,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: ThemeService.border),
                ),
                child: IconButton(
                  tooltip: 'Refresh referrals',
                  onPressed: _loadReferrals,
                  icon: const Icon(Icons.refresh_rounded, color: Color(0xFF38BDF8), size: 20),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFF38BDF8).withOpacity(0.14),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: const Color(0xFF38BDF8).withOpacity(0.35)),
                ),
                child: Text(
                  'Total Referrals: ${_records.length}',
                  style: const TextStyle(
                    color: Color(0xFF38BDF8),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              if (_searchQuery.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  'Showing ${filtered.length}',
                  style: TextStyle(color: ThemeService.textSecondary, fontSize: 11.5),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator(color: Color(0xFF38BDF8)))
              : RefreshIndicator(
                  color: const Color(0xFF38BDF8),
                  onRefresh: _loadReferrals,
                  child: filtered.isEmpty
                      ? ListView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          children: [
                            Padding(
                              padding: const EdgeInsets.all(40),
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(18),
                                    decoration: BoxDecoration(
                                      color: ThemeService.card,
                                      shape: BoxShape.circle,
                                      border: Border.all(color: ThemeService.border),
                                    ),
                                    child: const Icon(
                                      Icons.group_outlined,
                                      color: Color(0xFF38BDF8),
                                      size: 40,
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  Text(
                                    _searchQuery.isNotEmpty
                                        ? 'No matching referral records'
                                        : 'No referral records found',
                                    style: TextStyle(
                                      color: ThemeService.textPrimary,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 15,
                                    ),
                                  ),
                                  if (_errorMessage != null) ...[
                                    const SizedBox(height: 6),
                                    Text(
                                      _errorMessage!,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: ThemeService.textSecondary,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        )
                      : ListView.separated(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final ref = filtered[index];
                            final dateLabel = _formatDate(ref.createdAt);
                            final referrerLabel = ref.referrerUsername.isNotEmpty &&
                                    !ref.referrerName.startsWith('@')
                                ? '${ref.referrerName} (@${ref.referrerUsername})'
                                : ref.referrerName;
                            final referredLabel = ref.referredUsername.isNotEmpty &&
                                    !ref.referredName.startsWith('@')
                                ? '${ref.referredName} (@${ref.referredUsername})'
                                : ref.referredName;

                            return Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: ThemeService.card,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: ThemeService.border),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF38BDF8).withOpacity(0.15),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: const Icon(
                                      Icons.person_add_rounded,
                                      color: Color(0xFF38BDF8),
                                      size: 20,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 5,
                                          crossAxisAlignment: WrapCrossAlignment.center,
                                          children: [
                                            _buildClickableUserChip(
                                              label: referrerLabel,
                                              userId: ref.referrerId,
                                              enabled: ref.canOpenReferrerProfile,
                                              accentColor: const Color(0xFF38BDF8),
                                            ),
                                            Text(
                                              '➔',
                                              style: TextStyle(
                                                color: ThemeService.textSecondary,
                                                fontWeight: FontWeight.w900,
                                                fontSize: 12.5,
                                              ),
                                            ),
                                            _buildClickableUserChip(
                                              label: referredLabel,
                                              userId: ref.referredId,
                                              enabled: ref.canOpenReferredProfile,
                                              accentColor: ThemeService.isDarkMode
                                                  ? const Color(0xFF00FF88)
                                                  : const Color(0xFF047857),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 4),
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 4,
                                          crossAxisAlignment: WrapCrossAlignment.center,
                                          children: [
                                            Text(
                                              ref.isRewardCredited
                                                  ? 'Reward: 🪙 +${ref.rewardCoins} Coins'
                                                  : 'Linked (Code: ${ref.referralCode})',
                                              style: TextStyle(
                                                color: ref.isRewardCredited
                                                    ? const Color(0xFFFFD700)
                                                    : ThemeService.textSecondary,
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                            if (ref.isRewardCredited && ref.referralCode.isNotEmpty)
                                              Text(
                                                '• ${ref.referralCode}',
                                                style: TextStyle(
                                                  color: ThemeService.textSecondary,
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                          ],
                                        ),
                                        if (dateLabel.isNotEmpty) ...[
                                          const SizedBox(height: 3),
                                          Text(
                                            dateLabel,
                                            style: TextStyle(
                                              color: ThemeService.textSecondary,
                                              fontSize: 10.5,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: (ref.isRewardCredited
                                              ? const Color(0xFF00FF88)
                                              : const Color(0xFF38BDF8))
                                          .withOpacity(0.15),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      ref.isRewardCredited ? 'CREDITED ✓' : 'LINKED',
                                      style: TextStyle(
                                        color: ref.isRewardCredited
                                            ? const Color(0xFF00FF88)
                                            : const Color(0xFF38BDF8),
                                        fontSize: 10,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
        ),
      ],
    );
  }
}
