import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'notification_service.dart';
import 'r2_storage_service.dart';
import 'supabase_service.dart';
import 'team_service.dart';

/// Admin payment account details displayed to players inside the
/// tournament entry-fee payment popup (configurable globally in Admin Panel
/// or overridden per tournament).
class TournamentPaymentAccountConfig {
  final String method;
  final String accountTitle;
  final String accountNumber;
  final String bankName;
  final String instructions;
  final bool isActive;

  const TournamentPaymentAccountConfig({
    this.method = 'EasyPaisa',
    this.accountTitle = '',
    this.accountNumber = '',
    this.bankName = '',
    this.instructions = '',
    this.isActive = true,
  });

  bool get isConfigured => accountNumber.trim().isNotEmpty;

  bool get isActiveAndConfigured => isConfigured && isActive;

  String get displayMethod => normalizeMethodName(method);

  String get displayTitle =>
      accountTitle.trim().isNotEmpty ? accountTitle.trim() : 'Gamers ID Admin';

  TournamentPaymentAccountConfig copyWith({
    String? method,
    String? accountTitle,
    String? accountNumber,
    String? bankName,
    String? instructions,
    bool? isActive,
  }) {
    return TournamentPaymentAccountConfig(
      method: method ?? this.method,
      accountTitle: accountTitle ?? this.accountTitle,
      accountNumber: accountNumber ?? this.accountNumber,
      bankName: bankName ?? this.bankName,
      instructions: instructions ?? this.instructions,
      isActive: isActive ?? this.isActive,
    );
  }

  static String normalizeMethodName(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return 'EasyPaisa';
    final compact = clean.toLowerCase().replaceAll(RegExp(r'[\s_\-]+'), '');
    if (compact.contains('easypaisa') || compact == 'ep') return 'EasyPaisa';
    if (compact.contains('jazzcash') || compact == 'jc') return 'JazzCash';
    if (compact.contains('sadapay') || compact == 'sp') return 'SadaPay';
    if (compact.contains('nayapay') || compact == 'np') return 'NayaPay';
    if (compact.contains('bank') || compact.contains('iban')) {
      return 'Bank Transfer';
    }
    return clean;
  }

  static String _firstNonEmptyString(
    Map<String, dynamic> map,
    List<String> keys,
  ) {
    for (final k in keys) {
      final v = map[k];
      if (v != null) {
        final s = v.toString().trim();
        if (s.isNotEmpty && s.toLowerCase() != 'null') return s;
      }
    }
    return '';
  }

  static bool _parseActiveFlag(Map<String, dynamic> map) {
    for (final k in const ['is_active', 'isActive', 'enabled', 'active']) {
      if (!map.containsKey(k) || map[k] == null) continue;
      final v = map[k];
      if (v is bool) return v;
      if (v is num) return v != 0;
      final s = v.toString().trim().toLowerCase();
      if (s == 'false' || s == '0' || s == 'no' || s == 'off') return false;
      if (s == 'true' || s == '1' || s == 'yes' || s == 'on') return true;
    }
    return true;
  }

  static String methodStorageKey(String raw) {
    final normalized = normalizeMethodName(raw).toLowerCase();
    if (normalized == 'easypaisa') return 'easypaisa';
    if (normalized == 'jazzcash') return 'jazzcash';
    if (normalized == 'sadapay') return 'sadapay';
    if (normalized == 'nayapay') return 'nayapay';
    if (normalized == 'bank transfer') return 'bank_transfer';
    return normalized.replaceAll(RegExp(r'[\s\-]+'), '_');
  }

  /// Builds the exact row payload for `public.admin_payment_accounts`.
  Map<String, dynamic> toTableRowJson({String? updatedBy}) => {
        'method_key': methodStorageKey(displayMethod),
        'display_method': displayMethod,
        'account_title': accountTitle.trim(),
        'account_number': accountNumber.trim(),
        'bank_name': bankName.trim(),
        'instructions': instructions.trim(),
        'is_active': isActive,
        if (updatedBy != null && updatedBy.trim().isNotEmpty)
          'updated_by': updatedBy.trim(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };

  /// Builds the JSONB structure stored in `public.app_settings`
  /// under `key = 'payment_accounts'` (mirrored alongside `admin_payment_accounts`).
  static Map<String, dynamic> toAppSettingsJson(
    List<TournamentPaymentAccountConfig> accounts,
  ) {
    final Map<String, TournamentPaymentAccountConfig> byKey = {};
    for (final acc in accounts) {
      byKey[methodStorageKey(acc.displayMethod)] = acc;
    }

    Map<String, dynamic> walletEntry(String key) {
      final acc = byKey[key];
      return {
        'title': acc?.accountTitle.trim() ?? '',
        'number': acc?.accountNumber.trim() ?? '',
        if ((acc?.instructions.trim() ?? '').isNotEmpty)
          'instructions': acc!.instructions.trim(),
        'is_active': acc?.isActive ?? true,
      };
    }

    final bankAcc = byKey['bank_transfer'];
    return {
      'easypaisa': walletEntry('easypaisa'),
      'jazzcash': walletEntry('jazzcash'),
      'sadapay': walletEntry('sadapay'),
      'nayapay': walletEntry('nayapay'),
      'bank_transfer': {
        'title': bankAcc?.accountTitle.trim() ?? '',
        'number': bankAcc?.accountNumber.trim() ?? '',
        'bank_name': bankAcc?.bankName.trim() ?? '',
        if ((bankAcc?.instructions.trim() ?? '').isNotEmpty)
          'instructions': bankAcc!.instructions.trim(),
        'is_active': bankAcc?.isActive ?? true,
      },
    };
  }

  Map<String, dynamic> toJson() => {
        'm': displayMethod,
        't': accountTitle.trim(),
        'n': accountNumber.trim(),
        if (bankName.trim().isNotEmpty) 'b': bankName.trim(),
        if (instructions.trim().isNotEmpty) 'i': instructions.trim(),
        'is_active': isActive,
      };

  Map<String, dynamic> toStorageJson() => {
        'method': displayMethod,
        'account_title': accountTitle.trim(),
        'account_number': accountNumber.trim(),
        'bank_name': bankName.trim(),
        'instructions': instructions.trim(),
        'is_active': isActive,
      };

  static TournamentPaymentAccountConfig? fromJson(
    dynamic raw, {
    String? fallbackMethod,
  }) {
    if (raw == null) return null;
    Map<String, dynamic>? map;
    if (raw is Map) {
      map = Map<String, dynamic>.from(raw);
    } else if (raw is String && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw.trim());
        if (decoded is Map) {
          map = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }
    if (map == null) return null;
    final rawMethod = _firstNonEmptyString(map, const [
      'display_method',
      'method_key',
      'm',
      'method',
      'payment_method',
      'paymentMethod',
      'provider',
      'type',
    ]);
    final method = normalizeMethodName(
      rawMethod.isNotEmpty ? rawMethod : (fallbackMethod ?? 'EasyPaisa'),
    );
    final title = _firstNonEmptyString(map, const [
      'payment_account_title',
      't',
      'account_title',
      'accountTitle',
      'title',
      'holder_name',
      'holderName',
      'account_name',
      'accountName',
      'name',
    ]);
    final number = _firstNonEmptyString(map, const [
      'payment_account_number',
      'n',
      'account_number',
      'accountNumber',
      'account_num',
      'number',
      'account_no',
      'accountNo',
      'wallet_number',
      'walletNumber',
      'bank_account',
      'bankAccount',
      'phone',
      'mobile',
      'iban',
      'account',
    ]);
    final bankName = _firstNonEmptyString(map, const [
      'bank_name',
      'bankName',
      'bank',
      'b',
    ]);
    final instructions = _firstNonEmptyString(map, const [
      'i',
      'instructions',
      'instruction',
      'note',
      'notes',
      'details',
      'description',
    ]);
    final bool isActive = _parseActiveFlag(map);
    if (number.isEmpty &&
        title.isEmpty &&
        bankName.isEmpty &&
        instructions.isEmpty) {
      return null;
    }
    return TournamentPaymentAccountConfig(
      method: method,
      accountTitle: title,
      accountNumber: number,
      bankName: bankName,
      instructions: instructions,
      isActive: isActive,
    );
  }

  /// Parses one or multiple configured admin payment accounts from any JSON
  /// shape stored in `admin_payment_accounts` or `app_settings.value`.
  static List<TournamentPaymentAccountConfig> parseAccountsFromJson(
    dynamic raw, {
    bool includeInactive = false,
  }) {
    if (raw == null) return const [];
    dynamic data = raw;
    if (data is String) {
      final trimmed = data.trim();
      if (trimmed.isEmpty) return const [];
      try {
        data = jsonDecode(trimmed);
      } catch (_) {
        return const [];
      }
    }

    final List<TournamentPaymentAccountConfig> collected = [];
    final Set<String> seenMethods = {};

    void addIfConfigured(TournamentPaymentAccountConfig? cfg) {
      if (cfg == null || !cfg.isConfigured) return;
      if (!includeInactive && !cfg.isActive) return;
      final key = cfg.displayMethod.toLowerCase();
      if (seenMethods.add(key)) {
        collected.add(cfg);
      }
    }

    void collectFromNode(dynamic node, {String? keyHint}) {
      if (node == null) return;
      if (node is List) {
        for (final item in node) {
          addIfConfigured(fromJson(item, fallbackMethod: keyHint));
        }
        return;
      }
      if (node is Map) {
        final map = Map<String, dynamic>.from(node);
        // 0. Unwrap nested wrapper objects (`value`, `data`, `config`, `payload`)
        for (final wrapperKey in const ['value', 'data', 'config', 'payload']) {
          if (map[wrapperKey] != null) {
            collectFromNode(map[wrapperKey], keyHint: keyHint);
          }
        }
        // 1. Explicit nested collections (`accounts`, `methods`, `payment_accounts`)
        for (final containerKey in const [
          'accounts',
          'methods',
          'payment_accounts',
          'paymentAccounts',
        ]) {
          if (map[containerKey] != null) {
            final nested = map[containerKey];
            if (nested is List) {
              for (final item in nested) {
                addIfConfigured(fromJson(item));
              }
            } else if (nested is Map) {
              nested.forEach((k, v) {
                if (v is String && v.trim().isNotEmpty) {
                  addIfConfigured(
                    TournamentPaymentAccountConfig(
                      method: normalizeMethodName(k.toString()),
                      accountNumber: v.trim(),
                    ),
                  );
                } else {
                  addIfConfigured(
                    fromJson(v, fallbackMethod: k.toString()),
                  );
                }
              });
            }
          }
        }
        // 2. Direct method-keyed map entries (e.g., {"easypaisa": {...}, "jazzcash": {...}})
        map.forEach((k, v) {
          final kStr = k.toString();
          final kLower = kStr.toLowerCase();
          if (kLower == 'value' ||
              kLower == 'data' ||
              kLower == 'config' ||
              kLower == 'payload' ||
              kLower == 'accounts' ||
              kLower == 'methods' ||
              kLower == 'payment_accounts' ||
              kLower == 'paymentaccounts') {
            return;
          }
          if (v is Map) {
            addIfConfigured(fromJson(v, fallbackMethod: kStr));
          } else if (v is String && v.trim().isNotEmpty) {
            final compact = kLower.replaceAll(RegExp(r'[\s_\-]+'), '');
            final isKnownMethodKey = compact.contains('easypaisa') ||
                compact.contains('jazzcash') ||
                compact.contains('sadapay') ||
                compact.contains('nayapay') ||
                compact.contains('bank');
            if (isKnownMethodKey) {
              addIfConfigured(
                TournamentPaymentAccountConfig(
                  method: normalizeMethodName(kStr),
                  accountNumber: v.trim(),
                ),
              );
            }
          }
        });
        // 3. Flat single-account fields at this level
        addIfConfigured(fromJson(map, fallbackMethod: keyHint));
      }
    }

    collectFromNode(data);
    return collected;
  }

  String toBase64UrlToken() {
    return base64UrlEncode(utf8.encode(jsonEncode(toJson())));
  }

  static TournamentPaymentAccountConfig? fromBase64UrlToken(String token) {
    final clean = token.trim();
    if (clean.isEmpty) return null;
    try {
      final normalized = base64Url.normalize(clean);
      final decoded = utf8.decode(base64Url.decode(normalized));
      return fromJson(decoded);
    } catch (_) {
      return null;
    }
  }
}

/// Represents a player/squad entry-fee payment submission waiting for Admin
/// verification before confirming tournament registration & slot count.
class TournamentEntryPaymentRequest {
  final String id;
  final String requestCode;
  final String weekKey;
  final String tournamentId;
  final String tournamentTitle;
  final String gameName;
  final String format;
  final bool isSinglePlayerSlot;
  final String userId;
  final String userName;
  final String teamId;
  final String teamName;
  final int amountPkr;
  final String paymentMethod;
  final String transactionId;
  final String proofImageUrl;
  final String status; // 'pending' | 'delivered' | 'rejected'
  final String rejectionReason;
  final String reviewedBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? reviewedAt;

  const TournamentEntryPaymentRequest({
    required this.id,
    required this.requestCode,
    required this.weekKey,
    required this.tournamentId,
    required this.tournamentTitle,
    required this.gameName,
    required this.format,
    required this.isSinglePlayerSlot,
    required this.userId,
    required this.userName,
    required this.teamId,
    required this.teamName,
    required this.amountPkr,
    required this.paymentMethod,
    required this.transactionId,
    required this.proofImageUrl,
    required this.status,
    this.rejectionReason = '',
    this.reviewedBy = '',
    this.createdAt,
    this.updatedAt,
    this.reviewedAt,
  });

  bool get isPending => status == 'pending';
  bool get isApproved => status == 'delivered';
  bool get isRejected => status == 'rejected';

  TournamentEntryPaymentRequest copyWith({
    String? id,
    String? status,
    String? rejectionReason,
    String? reviewedBy,
    DateTime? updatedAt,
    DateTime? reviewedAt,
  }) {
    return TournamentEntryPaymentRequest(
      id: id ?? this.id,
      requestCode: requestCode,
      weekKey: weekKey,
      tournamentId: tournamentId,
      tournamentTitle: tournamentTitle,
      gameName: gameName,
      format: format,
      isSinglePlayerSlot: isSinglePlayerSlot,
      userId: userId,
      userName: userName,
      teamId: teamId,
      teamName: teamName,
      amountPkr: amountPkr,
      paymentMethod: paymentMethod,
      transactionId: transactionId,
      proofImageUrl: proofImageUrl,
      status: status ?? this.status,
      rejectionReason: rejectionReason ?? this.rejectionReason,
      reviewedBy: reviewedBy ?? this.reviewedBy,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      reviewedAt: reviewedAt ?? this.reviewedAt,
    );
  }
}

/// Manages Tournament Entry Fee Payment account settings, player payment proof
/// submissions (`pending` -> `approved`/`rejected`), persistent Pending
/// Verification state across reloads, and Admin Accept -> Registration slot
/// confirmation.
class TournamentEntryPaymentService {
  TournamentEntryPaymentService._();
  static final TournamentEntryPaymentService instance =
      TournamentEntryPaymentService._();

  static const String entryPayWeekKeyPrefix = 'entry_fee_pay_';
  static const String entryPayNotePrefix = 'ENTRY_FEE_PAY_V1|';
  static const String adminPaymentAccountsTable = 'admin_payment_accounts';
  static const String appSettingsTable = 'app_settings';
  static const String adminPaymentAccountSettingKey = 'payment_accounts';
  static const String legacyAdminPaymentAccountSettingKey =
      'admin_payment_account';
  static const String globalConfigWeekKey = 'entry_pay_account_config_global';
  static const String globalConfigNotePrefix = 'ENTRY_PAY_CFG_V1|';
  static const String _prefsPendingKeyPrefix =
      'cached_pending_entry_tournaments_v1_';
  static const String _prefsGlobalConfigKey =
      'cached_global_entry_pay_account_v2';
  static const String _prefsGlobalAccountsKey =
      'cached_global_entry_pay_accounts_v3';

  static final RegExp paymentAccountMarkerRegex =
      RegExp(r'\[PAY_ACC:([^\]]*)\]', caseSensitive: false);

  static const List<String> paymentMethodOptions = [
    'EasyPaisa',
    'JazzCash',
    'SadaPay',
    'NayaPay',
    'Bank Transfer',
  ];

  /// Cached admin queue requests for Admin Dashboard unseen badge calculation.
  static List<TournamentEntryPaymentRequest> cachedAdminRequests = [];

  /// Cached global admin payment account configs:
  /// - `_cachedGlobalAccounts`: ACTIVE accounts only (shown to players & hosts)
  /// - `_cachedAllGlobalAccounts`: ALL saved accounts including disabled (Admin UI)
  static TournamentPaymentAccountConfig? _cachedGlobalConfig;
  static List<TournamentPaymentAccountConfig> _cachedGlobalAccounts = const [];
  static List<TournamentPaymentAccountConfig> _cachedAllGlobalAccounts =
      const [];

  /// Session + server user entry-payment state, keyed by `tIdLower|u:uidLower`
  /// (and for Squad also indexed by `tIdLower|t:teamIdLower`).
  static final Map<String, TournamentEntryPaymentRequest> _userRequestByKey = {};
  static final Set<String> _optimisticPendingKeys = {};
  static final Map<String, String> _optimisticOriginalTournamentIds = {};
  static String? _cachedUserScopeId;

  static final ValueNotifier<int> revisionNotifier = ValueNotifier<int>(0);

  static void _bumpRevision() {
    revisionNotifier.value = revisionNotifier.value + 1;
  }

  static String _norm(String? raw) => (raw ?? '').trim().toLowerCase();

  /// Returns true if a `reward_claims` row belongs to Tournament Entry Fee
  /// Payments or Admin Payment Account Configuration (so Weekly Rewards /
  /// Milestone Claims / Under Review / Payout tabs cleanly skip it).
  static bool isEntryPaymentOrConfigRow(Map<String, dynamic>? row) {
    if (row == null) return false;
    final wk = (row['week_key'] ?? '').toString().trim().toLowerCase();
    final note = (row['admin_note'] ?? '').toString().trim();
    final pUid = (row['player_uid'] ?? '').toString().trim().toUpperCase();
    final code = (row['claim_code'] ?? '').toString().trim().toUpperCase();
    return wk.startsWith(entryPayWeekKeyPrefix) ||
        wk == globalConfigWeekKey ||
        note.startsWith(entryPayNotePrefix) ||
        note.startsWith(globalConfigNotePrefix) ||
        pUid == 'ENTRY_FEE_PAYMENT' ||
        pUid == 'ENTRY_PAY_CONFIG' ||
        code.startsWith('#ENT-');
  }

  /// Parses an optional per-tournament payment account override from direct
  /// `public.tournaments` columns (`payment_method`, `payment_account_title`,
  /// `payment_account_number`), a JSON column (`payment_account` /
  /// `entry_payment_account`), or `[PAY_ACC:<base64url>]` in `tournaments.rules`.
  static TournamentPaymentAccountConfig? parsePaymentAccountFromTournament(
    Map<String, dynamic>? tournament,
  ) {
    if (tournament == null) return null;

    String cleanField(String key) {
      final raw = tournament[key];
      if (raw == null) return '';
      final s = raw.toString().trim();
      return s.toLowerCase() == 'null' ? '' : s;
    }

    // 1. Direct flat columns on `public.tournaments` (highest priority)
    final String colNumber = cleanField('payment_account_number');
    if (colNumber.isNotEmpty) {
      final String colMethod = cleanField('payment_method');
      final String colTitle = cleanField('payment_account_title');
      final String colBank = cleanField('payment_bank_name');
      final String colInstructions = cleanField('payment_instructions');
      return TournamentPaymentAccountConfig(
        method: TournamentPaymentAccountConfig.normalizeMethodName(
          colMethod.isNotEmpty ? colMethod : 'EasyPaisa',
        ),
        accountTitle: colTitle,
        accountNumber: colNumber,
        bankName: colBank,
        instructions: colInstructions,
      );
    }

    // 2. Direct JSON column if present
    for (final key in const ['payment_account', 'entry_payment_account']) {
      if (tournament[key] != null) {
        final parsed = TournamentPaymentAccountConfig.fromJson(tournament[key]);
        if (parsed != null && parsed.isConfigured) return parsed;
      }
    }

    // 3. Legacy `[PAY_ACC:...]` marker inside `rules`
    final String rules = (tournament['rules'] ?? '').toString();
    final match = paymentAccountMarkerRegex.firstMatch(rules);
    if (match != null) {
      final token = (match.group(1) ?? '').trim();
      final parsed = TournamentPaymentAccountConfig.fromBase64UrlToken(token);
      if (parsed != null && parsed.isConfigured) return parsed;
    }
    return null;
  }

  /// Fetches fresh per-tournament payment override columns directly from
  /// `public.tournaments` (`payment_method`, `payment_account_title`,
  /// `payment_account_number`, `rules`) so the Entry Fee Payment modal never
  /// misses DB values due to stale list caches or partial selects.
  Future<({
    TournamentPaymentAccountConfig? account,
    Map<String, dynamic>? rawRow,
    String? error,
  })> fetchTournamentPaymentOverride(String tournamentId) async {
    final cleanId = tournamentId.trim();
    if (cleanId.isEmpty) {
      return (account: null, rawRow: null, error: 'Missing tournament id');
    }
    try {
      final res = await SupabaseService.client
          .from('tournaments')
          .select(
            'id, payment_method, payment_account_title, payment_account_number, rules',
          )
          .eq('id', cleanId)
          .maybeSingle();
      if (res == null) {
        debugPrint(
          '[EntryPayment] tournaments lookup returned null for id=$cleanId',
        );
        return (
          account: null,
          rawRow: null,
          error: 'No tournament row returned for id=$cleanId',
        );
      }
      final row = Map<String, dynamic>.from(res);
      final parsed = parsePaymentAccountFromTournament(row);
      debugPrint(
        '[EntryPayment] tournament($cleanId) payment cols => '
        'payment_method=${row['payment_method']}, '
        'payment_account_title=${row['payment_account_title']}, '
        'payment_account_number=${row['payment_account_number']}, '
        'parsed=${parsed?.displayMethod ?? 'none'}:${parsed?.accountNumber ?? ''}',
      );
      return (account: parsed, rawRow: row, error: null);
    } catch (e) {
      debugPrint(
        '[EntryPayment] tournaments payment columns fetch error (id=$cleanId): $e',
      );
      return (account: null, rawRow: null, error: e.toString());
    }
  }

  /// Returns true when tapping Join on [tournament] should open the manual PKR
  /// Entry Fee Payment & Admin Verification flow rather than immediate join.
  static bool requiresEntryFeePaymentFlow(Map<String, dynamic>? tournament) {
    if (tournament == null) return false;
    if (!TeamService.isWeeklyRewardTournament(tournament)) return false;
    return resolveRequiredEntryFeePkr(tournament) > 0;
  }

  /// Returns the exact PKR entry fee required for a single registration slot
  /// (per-player for Solo/1v1 Duel, squad total for Duo/Squad).
  static int resolveRequiredEntryFeePkr(Map<String, dynamic>? tournament) {
    if (tournament == null) return 0;
    final String format = TeamService.resolveTournamentFormat(tournament);
    final bool isSinglePlayer = TeamService.isSinglePlayerSlotFormat(format);
    if (isSinglePlayer) {
      final perPlayer = TeamService.parseTournamentEntryFeePerPlayer(tournament);
      if (perPlayer > 0) return perPlayer;
      return TeamService.parseTournamentEntryFeeTotal(tournament);
    }
    final total = TeamService.parseTournamentEntryFeeTotal(tournament);
    if (total > 0) return total;
    return TeamService.parseTournamentEntryFeePerPlayer(tournament);
  }

  static String buildWeekKey(String tournamentId, String userId) {
    return '$entryPayWeekKeyPrefix${tournamentId.trim()}_u_${userId.trim()}';
  }

  static String _userKey(String tournamentId, String userId) =>
      '${_norm(tournamentId)}|u:${_norm(userId)}';

  static String _teamKey(String tournamentId, String teamId) =>
      '${_norm(tournamentId)}|t:${_norm(teamId)}';

  /// Resets in-memory user cache when account switches or signs out.
  static void clearUserSessionCache() {
    _userRequestByKey.clear();
    _optimisticPendingKeys.clear();
    _optimisticOriginalTournamentIds.clear();
    _cachedUserScopeId = null;
    _bumpRevision();
  }

  static void _ensureUserScope(String userId) {
    final cleanUid = userId.trim();
    if (_cachedUserScopeId != null && _cachedUserScopeId != cleanUid) {
      _userRequestByKey.clear();
      _optimisticPendingKeys.clear();
      _optimisticOriginalTournamentIds.clear();
    }
    _cachedUserScopeId = cleanUid;
  }

  /// Loads persisted pending tournament IDs for [userId] from SharedPreferences
  /// so the "Pending Verification" button state renders immediately on cold start.
  Future<void> hydratePendingFromPrefs(String userId) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return;
    _ensureUserScope(cleanUid);
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList('$_prefsPendingKeyPrefix$cleanUid');
      if (saved != null && saved.isNotEmpty) {
        bool changed = false;
        for (final entry in saved) {
          final parts = entry.split('|');
          final tId = parts.isNotEmpty ? parts[0].trim() : '';
          final teamId = parts.length > 1 ? parts[1].trim() : '';
          if (tId.isEmpty) continue;
          final uKey = _userKey(tId, cleanUid);
          if (_optimisticPendingKeys.add(uKey)) changed = true;
          _optimisticOriginalTournamentIds[_norm(tId)] = tId;
          if (teamId.isNotEmpty) {
            final tKey = _teamKey(tId, teamId);
            if (_optimisticPendingKeys.add(tKey)) changed = true;
          }
        }
        if (changed) _bumpRevision();
      }
    } catch (_) {}
  }

  Future<void> _persistPendingToPrefs(String userId) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final List<String> rows = [];
      final Set<String> seenTIds = {};
      for (final key in _optimisticPendingKeys) {
        final idx = key.indexOf('|u:');
        if (idx <= 0) continue;
        final tNorm = key.substring(0, idx);
        final uNorm = key.substring(idx + 3);
        if (uNorm != _norm(cleanUid)) continue;
        final origTId = _optimisticOriginalTournamentIds[tNorm] ?? tNorm;
        if (!seenTIds.add(origTId)) continue;
        final req = _userRequestByKey[key];
        final teamId = (req?.teamId ?? '').trim();
        rows.add(teamId.isNotEmpty ? '$origTId|$teamId' : origTId);
      }
      await prefs.setStringList('$_prefsPendingKeyPrefix$cleanUid', rows);
    } catch (_) {}
  }

  /// Synchronous snapshot of cached active global Admin payment accounts (if
  /// already loaded in this session), used to avoid loading flashes in popups.
  List<TournamentPaymentAccountConfig> get cachedGlobalAccounts =>
      List<TournamentPaymentAccountConfig>.from(_cachedGlobalAccounts);

  /// Synchronous snapshot of ALL saved Admin payment accounts (active + disabled).
  List<TournamentPaymentAccountConfig> get cachedAllGlobalAccounts =>
      List<TournamentPaymentAccountConfig>.from(_cachedAllGlobalAccounts);

  static List<TournamentPaymentAccountConfig> _sortAccountsByStandardOrder(
    List<TournamentPaymentAccountConfig> list,
  ) {
    int rankOf(String displayMethod) {
      final idx = paymentMethodOptions.indexWhere(
        (m) => m.toLowerCase() == displayMethod.toLowerCase(),
      );
      return idx >= 0 ? idx : 99;
    }

    final sorted = List<TournamentPaymentAccountConfig>.from(list);
    sorted.sort((a, b) => rankOf(a.displayMethod).compareTo(rankOf(b.displayMethod)));
    return sorted;
  }

  Future<void> _updateCachedGlobalAccounts(
    List<TournamentPaymentAccountConfig> allAccounts,
  ) async {
    final sortedAll = _sortAccountsByStandardOrder(allAccounts);
    final activeOnly =
        sortedAll.where((a) => a.isConfigured && a.isActive).toList();
    _cachedAllGlobalAccounts = sortedAll;
    _cachedGlobalAccounts = activeOnly;
    _cachedGlobalConfig = activeOnly.isNotEmpty
        ? activeOnly.first
        : const TournamentPaymentAccountConfig();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefsGlobalAccountsKey,
        jsonEncode(
          TournamentPaymentAccountConfig.toAppSettingsJson(sortedAll),
        ),
      );
      if (activeOnly.isNotEmpty) {
        await prefs.setString(
          _prefsGlobalConfigKey,
          jsonEncode(activeOnly.first.toJson()),
        );
      } else {
        await prefs.remove(_prefsGlobalConfigKey);
      }
    } catch (_) {}
  }

  /// Fetches persistent global Admin Payment Accounts:
  /// 1. Primary store: `public.admin_payment_accounts` (decoupled from tournaments)
  /// 2. Fallback store: `public.app_settings` (`key = 'payment_accounts'`, then
  ///    legacy `key = 'admin_payment_account'`)
  /// 3. Offline fallback: SharedPreferences cache
  ///
  /// By default (`includeInactive = false`) returns only active/enabled accounts
  /// for player/host UI. Pass `includeInactive: true` in Admin Panel management.
  Future<List<TournamentPaymentAccountConfig>> fetchGlobalPaymentAccounts({
    bool forceRefresh = false,
    bool includeInactive = false,
  }) async {
    if (!forceRefresh) {
      final cached = includeInactive
          ? _cachedAllGlobalAccounts
          : _cachedGlobalAccounts;
      if (cached.isNotEmpty) {
        return List<TournamentPaymentAccountConfig>.from(cached);
      }
    }

    bool serverResponded = false;
    List<TournamentPaymentAccountConfig> allLoaded = [];

    // 1. Primary persistent table: public.admin_payment_accounts
    try {
      final res = await SupabaseService.client
          .from(adminPaymentAccountsTable)
          .select();
      serverResponded = true;
      if (res is List && res.isNotEmpty) {
        allLoaded = TournamentPaymentAccountConfig.parseAccountsFromJson(
          res,
          includeInactive: true,
        );
      }
    } catch (e) {
      debugPrint(
        '[EntryPayment] admin_payment_accounts fetch fallback -> app_settings: $e',
      );
    }

    // 2. Fallback to public.app_settings (`payment_accounts` -> `admin_payment_account`)
    if (allLoaded.isEmpty) {
      Future<Map<String, dynamic>?> fetchRowByKey(String settingKey) async {
        try {
          final res = await SupabaseService.client
              .from(appSettingsTable)
              .select('value')
              .eq('key', settingKey)
              .maybeSingle();
          serverResponded = true;
          if (res != null) {
            return Map<String, dynamic>.from(res);
          }
        } catch (e) {
          debugPrint(
            '[EntryPayment] app_settings select(value) [$settingKey] warning: $e',
          );
          try {
            final fallbackRes = await SupabaseService.client
                .from(appSettingsTable)
                .select()
                .eq('key', settingKey)
                .maybeSingle();
            serverResponded = true;
            if (fallbackRes != null) {
              return Map<String, dynamic>.from(fallbackRes);
            }
          } catch (e2) {
            debugPrint(
              '[EntryPayment] app_settings select() [$settingKey] warning: $e2',
            );
          }
        }
        return null;
      }

      Map<String, dynamic>? row =
          await fetchRowByKey(adminPaymentAccountSettingKey);
      if (row == null || row['value'] == null) {
        row = await fetchRowByKey(legacyAdminPaymentAccountSettingKey);
      }
      if (row != null && row['value'] != null) {
        allLoaded = TournamentPaymentAccountConfig.parseAccountsFromJson(
          row['value'],
          includeInactive: true,
        );
      }
    }

    if (allLoaded.isNotEmpty) {
      await _updateCachedGlobalAccounts(allLoaded);
      return List<TournamentPaymentAccountConfig>.from(
        includeInactive ? _cachedAllGlobalAccounts : _cachedGlobalAccounts,
      );
    }

    if (serverResponded) {
      await _updateCachedGlobalAccounts(const []);
      return const [];
    }

    // 3. Offline fallback to SharedPreferences cache when Supabase is unreachable
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawList = prefs.getString(_prefsGlobalAccountsKey);
      if (rawList != null && rawList.trim().isNotEmpty) {
        final parsedAll = TournamentPaymentAccountConfig.parseAccountsFromJson(
          rawList,
          includeInactive: true,
        );
        if (parsedAll.isNotEmpty) {
          await _updateCachedGlobalAccounts(parsedAll);
          return List<TournamentPaymentAccountConfig>.from(
            includeInactive ? _cachedAllGlobalAccounts : _cachedGlobalAccounts,
          );
        }
      }
      final rawSingle = prefs.getString(_prefsGlobalConfigKey);
      if (rawSingle != null && rawSingle.trim().isNotEmpty) {
        final parsed = TournamentPaymentAccountConfig.parseAccountsFromJson(
          rawSingle,
          includeInactive: true,
        );
        if (parsed.isNotEmpty) {
          await _updateCachedGlobalAccounts(parsed);
          return List<TournamentPaymentAccountConfig>.from(
            includeInactive ? _cachedAllGlobalAccounts : _cachedGlobalAccounts,
          );
        }
      }
    } catch (_) {}

    return List<TournamentPaymentAccountConfig>.from(
      includeInactive ? _cachedAllGlobalAccounts : _cachedGlobalAccounts,
    );
  }

  /// Fetches the primary active global Admin Payment Account config.
  Future<TournamentPaymentAccountConfig> fetchGlobalPaymentAccountConfig({
    bool forceRefresh = false,
  }) async {
    final accounts =
        await fetchGlobalPaymentAccounts(forceRefresh: forceRefresh);
    if (accounts.isNotEmpty) {
      return accounts.first;
    }
    return _cachedGlobalConfig ?? const TournamentPaymentAccountConfig();
  }

  Future<void> _mirrorAccountsToAppSettings(
    List<TournamentPaymentAccountConfig> allAccounts,
  ) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final valuePayload =
        TournamentPaymentAccountConfig.toAppSettingsJson(allAccounts);
    await SupabaseService.client.from(appSettingsTable).upsert(
      {
        'key': adminPaymentAccountSettingKey,
        'value': valuePayload,
        'updated_at': nowIso,
      },
      onConflict: 'key',
    );
  }

  /// Saves ALL configured Admin Payment Accounts cleanly into both
  /// `public.admin_payment_accounts` (if present) and `public.app_settings`
  /// (`key = 'payment_accounts'`).
  Future<void> saveGlobalPaymentAccounts(
    List<TournamentPaymentAccountConfig> accounts,
  ) async {
    final List<TournamentPaymentAccountConfig> cleanList = [];
    final Set<String> seen = {};
    for (final a in accounts) {
      if (!a.isConfigured) continue;
      final normalized = TournamentPaymentAccountConfig(
        method: a.displayMethod,
        accountTitle: a.accountTitle.trim(),
        accountNumber: a.accountNumber.trim(),
        bankName: a.bankName.trim(),
        instructions: a.instructions.trim(),
        isActive: a.isActive,
      );
      if (seen.add(normalized.displayMethod.toLowerCase())) {
        cleanList.add(normalized);
      }
    }

    final uid = SupabaseService.client.auth.currentUser?.id.trim();
    bool wroteDedicatedTable = false;
    try {
      for (final acc in cleanList) {
        await SupabaseService.client
            .from(adminPaymentAccountsTable)
            .upsert(
              acc.toTableRowJson(updatedBy: uid),
              onConflict: 'method_key',
            );
      }
      wroteDedicatedTable = true;
    } catch (e) {
      debugPrint(
        '[EntryPayment] admin_payment_accounts batch upsert skipped: $e',
      );
    }

    try {
      await _mirrorAccountsToAppSettings(cleanList);
    } catch (e) {
      if (!wroteDedicatedTable) rethrow;
      debugPrint('[EntryPayment] app_settings mirror warning: $e');
    }

    await _updateCachedGlobalAccounts(cleanList);
    _bumpRevision();
  }

  /// Adds or updates a SINGLE persistent Admin Payment Account without touching
  /// or deleting any other saved payment accounts.
  Future<List<TournamentPaymentAccountConfig>> upsertAdminPaymentAccount(
    TournamentPaymentAccountConfig account,
  ) async {
    final normalized = TournamentPaymentAccountConfig(
      method: account.displayMethod,
      accountTitle: account.accountTitle.trim(),
      accountNumber: account.accountNumber.trim(),
      bankName: account.bankName.trim(),
      instructions: account.instructions.trim(),
      isActive: account.isActive,
    );
    if (!normalized.isConfigured) {
      throw Exception('Please enter a valid account number.');
    }

    final existingAll = await fetchGlobalPaymentAccounts(
      forceRefresh: true,
      includeInactive: true,
    );
    final merged = _sortAccountsByStandardOrder([
      ...existingAll.where(
        (a) =>
            a.displayMethod.toLowerCase() !=
            normalized.displayMethod.toLowerCase(),
      ),
      normalized,
    ]);

    final uid = SupabaseService.client.auth.currentUser?.id.trim();
    bool wroteDedicatedTable = false;
    try {
      await SupabaseService.client
          .from(adminPaymentAccountsTable)
          .upsert(
            normalized.toTableRowJson(updatedBy: uid),
            onConflict: 'method_key',
          );
      wroteDedicatedTable = true;
    } catch (e) {
      debugPrint('[EntryPayment] admin_payment_accounts upsert warning: $e');
    }

    try {
      await _mirrorAccountsToAppSettings(merged);
    } catch (e) {
      if (!wroteDedicatedTable) rethrow;
      debugPrint('[EntryPayment] app_settings mirror warning: $e');
    }

    await _updateCachedGlobalAccounts(merged);
    _bumpRevision();
    return List<TournamentPaymentAccountConfig>.from(_cachedAllGlobalAccounts);
  }

  /// Enables or disables a saved Admin Payment Account without deleting it.
  Future<List<TournamentPaymentAccountConfig>> setAdminPaymentAccountActive(
    String method,
    bool isActive,
  ) async {
    final targetDisplay =
        TournamentPaymentAccountConfig.normalizeMethodName(method);
    final targetKey =
        TournamentPaymentAccountConfig.methodStorageKey(targetDisplay);
    final existingAll = await fetchGlobalPaymentAccounts(
      forceRefresh: true,
      includeInactive: true,
    );
    final idx = existingAll.indexWhere(
      (a) => a.displayMethod.toLowerCase() == targetDisplay.toLowerCase(),
    );
    if (idx < 0) {
      return existingAll;
    }

    final updatedItem = existingAll[idx].copyWith(isActive: isActive);
    final updatedAll = List<TournamentPaymentAccountConfig>.from(existingAll);
    updatedAll[idx] = updatedItem;

    final uid = SupabaseService.client.auth.currentUser?.id.trim();
    bool wroteDedicatedTable = false;
    try {
      await SupabaseService.client
          .from(adminPaymentAccountsTable)
          .upsert(
            updatedItem.toTableRowJson(updatedBy: uid),
            onConflict: 'method_key',
          );
      wroteDedicatedTable = true;
    } catch (e) {
      debugPrint(
        '[EntryPayment] admin_payment_accounts toggle ($targetKey) warning: $e',
      );
    }

    try {
      await _mirrorAccountsToAppSettings(updatedAll);
    } catch (e) {
      if (!wroteDedicatedTable) rethrow;
      debugPrint('[EntryPayment] app_settings mirror warning: $e');
    }

    await _updateCachedGlobalAccounts(updatedAll);
    _bumpRevision();
    return List<TournamentPaymentAccountConfig>.from(_cachedAllGlobalAccounts);
  }

  /// Explicitly deletes a SINGLE saved Admin Payment Account ONLY when Admin
  /// clicks Delete on that account. Never triggered by tournament deletion.
  Future<List<TournamentPaymentAccountConfig>> deleteAdminPaymentAccount(
    String method,
  ) async {
    final targetDisplay =
        TournamentPaymentAccountConfig.normalizeMethodName(method);
    final targetKey =
        TournamentPaymentAccountConfig.methodStorageKey(targetDisplay);
    final existingAll = await fetchGlobalPaymentAccounts(
      forceRefresh: true,
      includeInactive: true,
    );
    final remaining = existingAll
        .where(
          (a) => a.displayMethod.toLowerCase() != targetDisplay.toLowerCase(),
        )
        .toList();

    bool deletedFromDedicatedTable = false;
    try {
      await SupabaseService.client
          .from(adminPaymentAccountsTable)
          .delete()
          .eq('method_key', targetKey);
      deletedFromDedicatedTable = true;
    } catch (e) {
      debugPrint(
        '[EntryPayment] admin_payment_accounts delete ($targetKey) warning: $e',
      );
    }

    try {
      await _mirrorAccountsToAppSettings(remaining);
    } catch (e) {
      if (!deletedFromDedicatedTable) rethrow;
      debugPrint('[EntryPayment] app_settings delete mirror warning: $e');
    }

    await _updateCachedGlobalAccounts(remaining);
    _bumpRevision();
    return List<TournamentPaymentAccountConfig>.from(_cachedAllGlobalAccounts);
  }

  /// Saves a single global Admin Payment Account config, preserving all other
  /// configured payment methods.
  Future<void> saveGlobalPaymentAccountConfig(
    TournamentPaymentAccountConfig config,
  ) async {
    await upsertAdminPaymentAccount(config);
  }

  /// Resolves ALL available payment accounts for [tournament]:
  /// 1. Always resolves persistent active Global/Admin payment accounts FIRST
  ///    (`public.admin_payment_accounts` -> `public.app_settings`), so Hosted
  ///    tournaments continue working even after Official tournaments are deleted.
  /// 2. Falls back to optional per-tournament columns (`payment_method`,
  ///    `payment_account_title`, `payment_account_number`) or `[PAY_ACC:...]`
  ///    only for methods not already covered by persistent active Admin accounts
  ///    (or when no global accounts exist).
  Future<List<TournamentPaymentAccountConfig>>
      resolvePaymentAccountsForTournament(
    Map<String, dynamic>? tournament, {
    bool forceRefreshGlobal = false,
  }) async {
    final globalList =
        await fetchGlobalPaymentAccounts(forceRefresh: forceRefreshGlobal);
    TournamentPaymentAccountConfig? override =
        parsePaymentAccountFromTournament(tournament);
    final String tId = (tournament?['id'] ?? '').toString().trim();
    if (tId.isNotEmpty && override == null && globalList.isEmpty) {
      final live = await fetchTournamentPaymentOverride(tId);
      if (live.account != null && live.account!.isConfigured) {
        override = live.account;
      }
    }

    final List<TournamentPaymentAccountConfig> result = [];
    final Set<String> seen = {};
    for (final acc in globalList) {
      if (acc.isActiveAndConfigured &&
          seen.add(acc.displayMethod.toLowerCase())) {
        result.add(acc);
      }
    }
    if (override != null &&
        override.isConfigured &&
        seen.add(override.displayMethod.toLowerCase())) {
      result.add(override);
    }
    return result;
  }

  /// Resolves the primary payment account for [tournament], prioritizing
  /// persistent active global Admin Payment Accounts with tournament fallback.
  Future<TournamentPaymentAccountConfig> resolvePaymentAccountForTournament(
    Map<String, dynamic>? tournament, {
    bool forceRefreshGlobal = false,
  }) async {
    final accounts = await resolvePaymentAccountsForTournament(
      tournament,
      forceRefreshGlobal: forceRefreshGlobal,
    );
    if (accounts.isNotEmpty) {
      return accounts.first;
    }
    return const TournamentPaymentAccountConfig();
  }

  /// Uploads a payment proof screenshot to Cloudflare R2 (with Supabase fallback).
  Future<String> uploadEntryPaymentProofImage({
    required File imageFile,
    required String userId,
  }) async {
    return R2StorageService().uploadImage(
      file: imageFile,
      userId: 'entrypay_${userId.trim()}',
      maxDimension: 1280,
      quality: 82,
    );
  }

  static TournamentEntryPaymentRequest? _parseRow(Map<String, dynamic> row) {
    if (!isEntryPaymentOrConfigRow(row)) return null;
    final wk = (row['week_key'] ?? '').toString().trim();
    if (wk == globalConfigWeekKey) return null;

    Map<String, dynamic> meta = {};
    final note = (row['admin_note'] ?? '').toString().trim();
    if (note.startsWith(entryPayNotePrefix)) {
      try {
        final decoded =
            jsonDecode(note.substring(entryPayNotePrefix.length).trim());
        if (decoded is Map) {
          meta = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }

    String tournamentId = (meta['tournament_id'] ?? '').toString().trim();
    if (tournamentId.isEmpty && wk.startsWith(entryPayWeekKeyPrefix)) {
      final rest = wk.substring(entryPayWeekKeyPrefix.length);
      final uIdx = rest.indexOf('_u_');
      if (uIdx > 0) {
        tournamentId = rest.substring(0, uIdx).trim();
      }
    }
    if (tournamentId.isEmpty) return null;

    final String userId =
        (meta['user_id'] ?? row['user_id'] ?? '').toString().trim();
    final String rawDbStatus =
        (row['status'] ?? '').toString().trim().toLowerCase();
    final String rawMetaStatus =
        (meta['status'] ?? '').toString().trim().toLowerCase();
    final String rawStatus =
        rawDbStatus.isNotEmpty ? rawDbStatus : (rawMetaStatus.isNotEmpty ? rawMetaStatus : 'pending');
    final String status = (rawStatus == 'delivered' ||
            rawStatus == 'approved' ||
            rawStatus == 'accepted' ||
            rawStatus == 'paid')
        ? 'delivered'
        : (rawStatus == 'rejected' || rawStatus == 'declined')
            ? 'rejected'
            : 'pending';

    final int amountPkr = int.tryParse(
          (meta['amount_pkr'] ?? row['share_amount_pkr'] ?? '0').toString(),
        ) ??
        0;

    return TournamentEntryPaymentRequest(
      id: (row['id'] ?? '').toString().trim(),
      requestCode: (row['claim_code'] ?? meta['request_code'] ?? '#ENT-000000')
          .toString()
          .trim(),
      weekKey: wk,
      tournamentId: tournamentId,
      tournamentTitle:
          (meta['tournament_title'] ?? row['reward_label'] ?? 'Tournament')
              .toString()
              .replaceFirst(RegExp(r'^Entry Fee Payment:\s*', caseSensitive: false), '')
              .trim(),
      gameName:
          (meta['game_name'] ?? row['game_name'] ?? 'Free Fire').toString().trim(),
      format: (meta['format'] ?? 'Solo').toString().trim(),
      isSinglePlayerSlot: meta['is_single_player'] == true ||
          TeamService.isSinglePlayerSlotFormat(
            (meta['format'] ?? '').toString(),
          ),
      userId: userId,
      userName: (meta['user_name'] ?? row['player_ign'] ?? 'Player')
          .toString()
          .trim(),
      teamId: (meta['team_id'] ?? row['team_id'] ?? '').toString().trim(),
      teamName: (meta['team_name'] ?? row['team_name'] ?? '').toString().trim(),
      amountPkr: amountPkr,
      paymentMethod:
          (meta['payment_method'] ?? 'EasyPaisa').toString().trim(),
      transactionId: (meta['transaction_id'] ?? '').toString().trim(),
      proofImageUrl: (meta['proof_image_url'] ?? '').toString().trim(),
      status: status,
      rejectionReason: (meta['rejection_reason'] ?? '').toString().trim(),
      reviewedBy: (meta['reviewed_by'] ?? '').toString().trim(),
      createdAt: DateTime.tryParse(
        (meta['created_at'] ?? row['created_at'] ?? '').toString(),
      ),
      updatedAt: DateTime.tryParse(
        (meta['updated_at'] ?? row['updated_at'] ?? '').toString(),
      ),
      reviewedAt: DateTime.tryParse((meta['reviewed_at'] ?? '').toString()),
    );
  }

  static Map<String, dynamic> _buildMetaMap({
    required String requestCode,
    required String tournamentId,
    required String tournamentTitle,
    required String gameName,
    required String format,
    required bool isSinglePlayerSlot,
    required String userId,
    required String userName,
    required String teamId,
    required String teamName,
    required int amountPkr,
    required String paymentMethod,
    required String transactionId,
    required String proofImageUrl,
    required String status,
    String rejectionReason = '',
    String reviewedBy = '',
    required String createdAtIso,
    required String updatedAtIso,
    String reviewedAtIso = '',
  }) {
    return {
      'request_code': requestCode,
      'tournament_id': tournamentId,
      'tournament_title': tournamentTitle,
      'game_name': gameName,
      'format': format,
      'is_single_player': isSinglePlayerSlot,
      'user_id': userId,
      'user_name': userName,
      'team_id': teamId,
      'team_name': teamName,
      'amount_pkr': amountPkr,
      'payment_method': paymentMethod,
      'transaction_id': transactionId,
      'proof_image_url': proofImageUrl,
      'status': status,
      if (rejectionReason.isNotEmpty) 'rejection_reason': rejectionReason,
      if (reviewedBy.isNotEmpty) 'reviewed_by': reviewedBy,
      'created_at': createdAtIso,
      'updated_at': updatedAtIso,
      if (reviewedAtIso.isNotEmpty) 'reviewed_at': reviewedAtIso,
    };
  }

  /// Submits a player/squad entry fee payment proof. Marks entry as
  /// `Pending Verification` without registering the user or counting a slot.
  Future<TournamentEntryPaymentRequest> submitEntryPayment({
    required Map<String, dynamic> tournament,
    required String userId,
    required String userName,
    String teamId = '',
    String teamName = '',
    required int amountPkr,
    required String paymentMethod,
    String transactionId = '',
    File? proofImageFile,
  }) async {
    final cleanTId = (tournament['id'] ?? '').toString().trim();
    final cleanUid = userId.trim();
    final cleanTeamId = teamId.trim();
    final cleanTxn = transactionId.trim();
    if (cleanTId.isEmpty || cleanUid.isEmpty) {
      throw Exception('Missing tournament or user information.');
    }
    if (cleanTxn.isEmpty && proofImageFile == null) {
      throw Exception(
        'Please attach a payment screenshot or enter your Transaction ID.',
      );
    }

    _ensureUserScope(cleanUid);

    String uploadedProofUrl = '';
    if (proofImageFile != null) {
      uploadedProofUrl = await uploadEntryPaymentProofImage(
        imageFile: proofImageFile,
        userId: cleanUid,
      );
    }

    final format = TeamService.resolveTournamentFormat(tournament);
    final bool isSinglePlayerSlot =
        TeamService.isSinglePlayerSlotFormat(format);
    final String tournamentTitle =
        (tournament['title'] ?? tournament['name'] ?? 'Reward Tournament')
            .toString()
            .trim();
    final String rawGame =
        (tournament['game'] ?? tournament['game_name'] ?? 'Free Fire')
            .toString()
            .trim();
    final String cleanDisplayName =
        userName.trim().isNotEmpty ? userName.trim() : 'Player';
    final String cleanTeamName = teamName.trim().isNotEmpty
        ? teamName.trim()
        : (isSinglePlayerSlot ? cleanDisplayName : 'Squad');
    final String weekKey = buildWeekKey(cleanTId, cleanUid);
    final String nowIso = DateTime.now().toUtc().toIso8601String();
    final String userUuid = SupabaseService.toUuid(cleanUid);
    final String? teamUuid = (!isSinglePlayerSlot && cleanTeamId.isNotEmpty)
        ? SupabaseService.toUuid(cleanTeamId)
        : null;

    // Check if user already has a prior row (e.g., rejected and re-submitting)
    Map<String, dynamic>? existing;
    try {
      existing = await SupabaseService.client
          .from('reward_claims')
          .select('id, claim_code, status, created_at')
          .eq('week_key', weekKey)
          .maybeSingle();
    } catch (_) {}

    final int rand = 100000 + Random().nextInt(899999);
    final String requestCode =
        (existing?['claim_code'] ?? '').toString().trim().isNotEmpty
            ? existing!['claim_code'].toString().trim()
            : '#ENT-$rand';
    final String createdAtIso =
        (existing?['created_at'] ?? '').toString().trim().isNotEmpty
            ? existing!['created_at'].toString().trim()
            : nowIso;

    final meta = _buildMetaMap(
      requestCode: requestCode,
      tournamentId: cleanTId,
      tournamentTitle: tournamentTitle,
      gameName: rawGame,
      format: format,
      isSinglePlayerSlot: isSinglePlayerSlot,
      userId: cleanUid,
      userName: cleanDisplayName,
      teamId: isSinglePlayerSlot ? '' : cleanTeamId,
      teamName: cleanTeamName,
      amountPkr: amountPkr,
      paymentMethod: paymentMethod.trim().isNotEmpty
          ? paymentMethod.trim()
          : 'EasyPaisa',
      transactionId: cleanTxn,
      proofImageUrl: uploadedProofUrl,
      status: 'pending',
      createdAtIso: createdAtIso,
      updatedAtIso: nowIso,
    );

    final String adminNotePayload = '$entryPayNotePrefix${jsonEncode(meta)}';
    String savedRowId = (existing?['id'] ?? '').toString().trim();

    if (existing != null && existing['id'] != null) {
      await SupabaseService.client.from('reward_claims').update({
        'team_id': teamUuid,
        'team_name': cleanTeamName,
        'player_ign': cleanDisplayName,
        'share_amount_pkr': amountPkr,
        'status': 'pending',
        'admin_note': adminNotePayload,
      }).eq('id', existing['id']);
    } else {
      final inserted = await SupabaseService.client
          .from('reward_claims')
          .insert({
            'claim_code': requestCode,
            'user_id': userUuid,
            'team_id': teamUuid,
            'team_name': cleanTeamName,
            'week_key': weekKey,
            'game_name':
                rawGame.toLowerCase().contains('pubg') ? 'pubg_mobile' : 'free_fire',
            'player_uid': 'ENTRY_FEE_PAYMENT',
            'player_ign': cleanDisplayName,
            'reward_label': 'Entry Fee Payment: $tournamentTitle',
            'share_amount_pkr': amountPkr,
            'status': 'pending',
            'admin_note': adminNotePayload,
            'created_at': nowIso,
          })
          .select('id')
          .maybeSingle();
      savedRowId = (inserted?['id'] ?? requestCode).toString().trim();
    }

    final req = TournamentEntryPaymentRequest(
      id: savedRowId,
      requestCode: requestCode,
      weekKey: weekKey,
      tournamentId: cleanTId,
      tournamentTitle: tournamentTitle,
      gameName: rawGame,
      format: format,
      isSinglePlayerSlot: isSinglePlayerSlot,
      userId: cleanUid,
      userName: cleanDisplayName,
      teamId: isSinglePlayerSlot ? '' : cleanTeamId,
      teamName: cleanTeamName,
      amountPkr: amountPkr,
      paymentMethod: paymentMethod.trim().isNotEmpty
          ? paymentMethod.trim()
          : 'EasyPaisa',
      transactionId: cleanTxn,
      proofImageUrl: uploadedProofUrl,
      status: 'pending',
      createdAt: DateTime.tryParse(createdAtIso) ?? DateTime.now().toUtc(),
      updatedAt: DateTime.now().toUtc(),
    );

    _recordUserRequestInMemory(req, markOptimisticPending: true);
    await _persistPendingToPrefs(cleanUid);
    _bumpRevision();
    return req;
  }

  static void _recordUserRequestInMemory(
    TournamentEntryPaymentRequest req, {
    required bool markOptimisticPending,
  }) {
    final uKey = _userKey(req.tournamentId, req.userId);
    _userRequestByKey[uKey] = req;
    _optimisticOriginalTournamentIds[_norm(req.tournamentId)] =
        req.tournamentId;
    if (!req.isSinglePlayerSlot && req.teamId.isNotEmpty) {
      final tKey = _teamKey(req.tournamentId, req.teamId);
      _userRequestByKey[tKey] = req;
    }
    if (req.isPending && markOptimisticPending) {
      _optimisticPendingKeys.add(uKey);
      if (!req.isSinglePlayerSlot && req.teamId.isNotEmpty) {
        _optimisticPendingKeys.add(_teamKey(req.tournamentId, req.teamId));
      }
    } else if (!req.isPending) {
      _optimisticPendingKeys.remove(uKey);
      if (!req.isSinglePlayerSlot && req.teamId.isNotEmpty) {
        _optimisticPendingKeys.remove(_teamKey(req.tournamentId, req.teamId));
      }
    }
  }

  /// Fetches the current user's (and their teams') entry-fee payment requests
  /// from Supabase and reconciles with optimistic pending state.
  Future<void> fetchUserEntryPayments({
    required String userId,
    Iterable<String> teamIds = const <String>[],
  }) async {
    final cleanUid = userId.trim();
    if (cleanUid.isEmpty) {
      clearUserSessionCache();
      return;
    }
    _ensureUserScope(cleanUid);
    await hydratePendingFromPrefs(cleanUid);

    try {
      final userUuid = SupabaseService.toUuid(cleanUid);
      final List<Map<String, dynamic>> rawRows = [];

      final userRes = await SupabaseService.client
          .from('reward_claims')
          .select()
          .eq('user_id', userUuid)
          .like('week_key', '$entryPayWeekKeyPrefix%')
          .order('created_at', ascending: false)
          .limit(100);
      if (userRes is Iterable) {
        for (final r in userRes) {
          if (r is Map) rawRows.add(Map<String, dynamic>.from(r));
        }
      }

      final cleanTeamUuids = teamIds
          .map((id) => id.trim())
          .where((id) => id.isNotEmpty)
          .map(SupabaseService.toUuid)
          .toSet()
          .toList();
      if (cleanTeamUuids.isNotEmpty) {
        try {
          final teamRes = await SupabaseService.client
              .from('reward_claims')
              .select()
              .inFilter('team_id', cleanTeamUuids)
              .like('week_key', '$entryPayWeekKeyPrefix%')
              .order('created_at', ascending: false)
              .limit(100);
          if (teamRes is Iterable) {
            for (final r in teamRes) {
              if (r is Map) rawRows.add(Map<String, dynamic>.from(r));
            }
          }
        } catch (_) {}
      }

      for (final row in rawRows) {
        final parsed = _parseRow(row);
        if (parsed == null) continue;
        _recordUserRequestInMemory(
          parsed,
          markOptimisticPending: parsed.isPending,
        );
      }

      await _persistPendingToPrefs(cleanUid);
      _bumpRevision();
    } catch (e) {
      debugPrint('[EntryPayment] fetchUserEntryPayments warning: $e');
    }
  }

  /// Synchronously looks up a user/team entry-fee payment request for [tournamentId].
  TournamentEntryPaymentRequest? getRequestForTournament({
    required String tournamentId,
    required String userId,
    Iterable<String> teamIds = const <String>[],
    required bool isSinglePlayerSlot,
  }) {
    final cleanTId = tournamentId.trim();
    final cleanUid = userId.trim();
    if (cleanTId.isEmpty) return null;
    if (cleanUid.isNotEmpty) {
      final byUser = _userRequestByKey[_userKey(cleanTId, cleanUid)];
      if (byUser != null) return byUser;
    }
    if (!isSinglePlayerSlot) {
      for (final tid in teamIds) {
        final cleanTeam = tid.trim();
        if (cleanTeam.isEmpty) continue;
        final byTeam = _userRequestByKey[_teamKey(cleanTId, cleanTeam)];
        if (byTeam != null) return byTeam;
      }
    }
    return null;
  }

  /// Returns true if this tournament entry is currently Pending Verification
  /// (derived from BOTH optimistic submission and server-fetched rows).
  bool isPendingVerification({
    required String tournamentId,
    required String userId,
    Iterable<String> teamIds = const <String>[],
    required bool isSinglePlayerSlot,
  }) {
    final cleanTId = tournamentId.trim();
    final cleanUid = userId.trim();
    if (cleanTId.isEmpty) return false;
    final req = getRequestForTournament(
      tournamentId: cleanTId,
      userId: cleanUid,
      teamIds: teamIds,
      isSinglePlayerSlot: isSinglePlayerSlot,
    );
    if (req != null) {
      return req.isPending;
    }
    if (cleanUid.isNotEmpty &&
        _optimisticPendingKeys.contains(_userKey(cleanTId, cleanUid))) {
      return true;
    }
    if (!isSinglePlayerSlot) {
      for (final tid in teamIds) {
        if (tid.trim().isNotEmpty &&
            _optimisticPendingKeys.contains(_teamKey(cleanTId, tid))) {
          return true;
        }
      }
    }
    return false;
  }

  /// Synchronously returns true if this user/team already has an Admin-approved
  /// (`status == 'delivered'`) entry payment request cached for [tournamentId].
  bool isEntryApprovedForTournament({
    required String tournamentId,
    required String userId,
    Iterable<String> teamIds = const <String>[],
    required bool isSinglePlayerSlot,
  }) {
    final cleanTId = tournamentId.trim();
    final cleanUid = userId.trim();
    if (cleanTId.isEmpty) return false;
    final req = getRequestForTournament(
      tournamentId: cleanTId,
      userId: cleanUid,
      teamIds: teamIds,
      isSinglePlayerSlot: isSinglePlayerSlot,
    );
    return req != null && req.isApproved;
  }

  /// Clears any stale optimistic pending state for [tournamentId] once an
  /// Entry Approved notification or server confirmation arrives.
  void markOptimisticApprovedForTournament({
    required String tournamentId,
    required String userId,
    Iterable<String> teamIds = const <String>[],
    required bool isSinglePlayerSlot,
  }) {
    final cleanTId = tournamentId.trim();
    final cleanUid = userId.trim();
    if (cleanTId.isEmpty) return;
    bool changed = false;
    if (cleanUid.isNotEmpty) {
      final uKey = _userKey(cleanTId, cleanUid);
      if (_optimisticPendingKeys.remove(uKey)) {
        changed = true;
      }
      final existing = _userRequestByKey[uKey];
      if (existing != null && !existing.isApproved) {
        _userRequestByKey[uKey] = existing.copyWith(status: 'delivered');
        changed = true;
      }
    }
    if (!isSinglePlayerSlot) {
      for (final tid in teamIds) {
        final cleanTeam = tid.trim();
        if (cleanTeam.isEmpty) continue;
        final tKey = _teamKey(cleanTId, cleanTeam);
        if (_optimisticPendingKeys.remove(tKey)) {
          changed = true;
        }
        final existing = _userRequestByKey[tKey];
        if (existing != null && !existing.isApproved) {
          _userRequestByKey[tKey] = existing.copyWith(status: 'delivered');
          changed = true;
        }
      }
    }
    if (changed) {
      if (cleanUid.isNotEmpty) {
        unawaited(_persistPendingToPrefs(cleanUid));
      }
      _bumpRevision();
    }
  }

  /// Direct server lookup to confirm whether the user (or any of their teams)
  /// has an Admin-approved (`status == 'delivered'`) entry-fee payment row in
  /// `reward_claims` for [tournamentId].
  Future<bool> checkApprovedEntryOnServer({
    required String tournamentId,
    required String userId,
    Iterable<String> teamIds = const <String>[],
    required bool isSinglePlayerSlot,
  }) async {
    final cleanTId = tournamentId.trim();
    final cleanUid = userId.trim();
    if (cleanTId.isEmpty || cleanUid.isEmpty) return false;
    if (isEntryApprovedForTournament(
      tournamentId: cleanTId,
      userId: cleanUid,
      teamIds: teamIds,
      isSinglePlayerSlot: isSinglePlayerSlot,
    )) {
      return true;
    }
    try {
      final String weekKey = buildWeekKey(cleanTId, cleanUid);
      final row = await SupabaseService.client
          .from('reward_claims')
          .select()
          .eq('week_key', weekKey)
          .maybeSingle();
      if (row != null) {
        final parsed = _parseRow(Map<String, dynamic>.from(row));
        if (parsed != null) {
          _recordUserRequestInMemory(
            parsed,
            markOptimisticPending: parsed.isPending,
          );
          if (parsed.isApproved) {
            _bumpRevision();
            return true;
          }
        }
      }

      if (!isSinglePlayerSlot) {
        final cleanTeamUuids = teamIds
            .map((id) => id.trim())
            .where((id) => id.isNotEmpty)
            .map(SupabaseService.toUuid)
            .toSet()
            .toList();
        if (cleanTeamUuids.isNotEmpty) {
          final teamRows = await SupabaseService.client
              .from('reward_claims')
              .select()
              .inFilter('team_id', cleanTeamUuids)
              .like('week_key', '$entryPayWeekKeyPrefix${cleanTId}_%')
              .eq('status', 'delivered')
              .limit(10);
          if (teamRows is Iterable) {
            for (final r in teamRows) {
              if (r is Map) {
                final parsed = _parseRow(Map<String, dynamic>.from(r));
                if (parsed != null && parsed.isApproved) {
                  _recordUserRequestInMemory(
                    parsed,
                    markOptimisticPending: false,
                  );
                  _bumpRevision();
                  return true;
                }
              }
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[EntryPayment] checkApprovedEntryOnServer warning: $e');
    }
    return false;
  }

  /// Fetches tournament entry-fee payment requests for Admin verification.
  /// When [statusFilter] is provided (`'pending'`, `'delivered'`, or `'rejected'`),
  /// queries only rows matching that exact `reward_claims.status`.
  Future<List<TournamentEntryPaymentRequest>> fetchAllAdminEntryPayments({
    bool forceRefresh = true,
    String? statusFilter,
  }) async {
    final cleanFilter = (statusFilter ?? '').trim().toLowerCase();
    if (!forceRefresh && cleanFilter.isEmpty && cachedAdminRequests.isNotEmpty) {
      return cachedAdminRequests;
    }
    try {
      var query = SupabaseService.client
          .from('reward_claims')
          .select()
          .like('week_key', '$entryPayWeekKeyPrefix%');
      if (cleanFilter == 'pending' ||
          cleanFilter == 'delivered' ||
          cleanFilter == 'rejected') {
        query = query.eq('status', cleanFilter);
      }
      final res = await query
          .order('created_at', ascending: false)
          .limit(200);
      final List<TournamentEntryPaymentRequest> parsed = [];
      if (res is Iterable) {
        for (final row in res) {
          if (row is Map) {
            final item = _parseRow(Map<String, dynamic>.from(row));
            if (item != null) parsed.add(item);
          }
        }
      }
      if (cleanFilter.isEmpty) {
        cachedAdminRequests = parsed;
        _bumpRevision();
      }
      return parsed;
    } catch (e) {
      debugPrint('[EntryPayment] fetchAllAdminEntryPayments error: $e');
      if (cleanFilter.isNotEmpty) {
        return cachedAdminRequests
            .where((r) => r.status == cleanFilter)
            .toList();
      }
      return cachedAdminRequests;
    }
  }

  /// Admin Accept: transitions the pending entry to **Registered**, inserts the
  /// confirmed `tournament_registrations` row, increments confirmed slot count,
  /// updates the payment request status to `'delivered'` (matching
  /// `reward_claims_status_check`), and notifies the user.
  Future<void> approveEntryPayment(
    TournamentEntryPaymentRequest request,
  ) async {
    final adminUid = SupabaseService.client.auth.currentUser?.id ?? 'admin';
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final tId = request.tournamentId.trim();
    final applicantUid = request.userId.trim();
    final applicantTeamId = request.teamId.trim();
    if (tId.isEmpty || applicantUid.isEmpty) {
      throw Exception('Invalid entry payment request.');
    }

    // 1. Check if already registered so Admin double-click never double-counts a slot
    bool alreadyRegistered = false;
    try {
      if (request.isSinglePlayerSlot || applicantTeamId.isEmpty) {
        final existingReg = await SupabaseService.client
            .from('tournament_registrations')
            .select('id')
            .eq('tournament_id', tId)
            .eq('leader_id', applicantUid)
            .limit(1)
            .maybeSingle();
        alreadyRegistered = existingReg != null;
      } else {
        final existingReg = await SupabaseService.client
            .from('tournament_registrations')
            .select('id')
            .eq('tournament_id', tId)
            .eq('team_id', applicantTeamId)
            .limit(1)
            .maybeSingle();
        alreadyRegistered = existingReg != null;
      }
    } catch (_) {}

    // 2. Insert confirmed tournament_registrations row ONLY on Admin Accept
    if (!alreadyRegistered) {
      try {
        if (request.isSinglePlayerSlot || applicantTeamId.isEmpty) {
          await SupabaseService.client.from('tournament_registrations').insert({
            'tournament_id': tId,
            'leader_id': applicantUid,
          });
        } else {
          await SupabaseService.client.from('tournament_registrations').insert({
            'tournament_id': tId,
            'team_id': applicantTeamId,
            'leader_id': applicantUid,
          });
        }
      } catch (e) {
        final lower = e.toString().toLowerCase();
        if (lower.contains('23505') || lower.contains('duplicate key')) {
          alreadyRegistered = true;
        } else {
          rethrow;
        }
      }
    }

    // 3. Increment confirmed tournament slot count ONLY when newly confirmed
    if (!alreadyRegistered) {
      try {
        await SupabaseService.client
            .rpc('increment_tournament_teams', params: {'t_id': tId});
      } catch (_) {
        try {
          final fresh = await SupabaseService.client
              .from('tournaments')
              .select('current_teams, joined_teams_count')
              .eq('id', tId)
              .maybeSingle();
          final cur = int.tryParse(
                (fresh?['current_teams'] ?? fresh?['joined_teams_count'] ?? '0')
                    .toString(),
              ) ??
              0;
          await SupabaseService.client.from('tournaments').update({
            'current_teams': cur + 1,
            'joined_teams_count': cur + 1,
          }).eq('id', tId);
        } catch (_) {}
      }
    }

    // 4. Mark entry payment row as delivered (matches reward_claims_status_check)
    final updatedMeta = _buildMetaMap(
      requestCode: request.requestCode,
      tournamentId: tId,
      tournamentTitle: request.tournamentTitle,
      gameName: request.gameName,
      format: request.format,
      isSinglePlayerSlot: request.isSinglePlayerSlot,
      userId: applicantUid,
      userName: request.userName,
      teamId: applicantTeamId,
      teamName: request.teamName,
      amountPkr: request.amountPkr,
      paymentMethod: request.paymentMethod,
      transactionId: request.transactionId,
      proofImageUrl: request.proofImageUrl,
      status: 'delivered',
      reviewedBy: adminUid,
      createdAtIso:
          (request.createdAt ?? DateTime.now().toUtc()).toIso8601String(),
      updatedAtIso: nowIso,
      reviewedAtIso: nowIso,
    );

    await SupabaseService.client.from('reward_claims').update({
      'status': 'delivered',
      'admin_note': '$entryPayNotePrefix${jsonEncode(updatedMeta)}',
    }).eq('week_key', request.weekKey);

    final approvedReq = request.copyWith(
      status: 'delivered',
      reviewedBy: adminUid,
      updatedAt: DateTime.now().toUtc(),
      reviewedAt: DateTime.now().toUtc(),
    );
    _recordUserRequestInMemory(approvedReq, markOptimisticPending: false);
    cachedAdminRequests = cachedAdminRequests
        .map((r) => r.weekKey == request.weekKey ? approvedReq : r)
        .toList();
    if (_cachedUserScopeId != null && _cachedUserScopeId == applicantUid) {
      await _persistPendingToPrefs(applicantUid);
    }
    _bumpRevision();

    // 5. Notify the player in-app
    try {
      await NotificationService().createNotification(
        userId: applicantUid,
        title: '✅ Entry Approved! You Are Registered',
        body:
            'Your PKR ${TeamService.formatCoinCount(request.amountPkr)} entry payment for "${request.tournamentTitle}" was verified by Admin. Your slot is now confirmed!',
        type: 'tournament',
        additionalData: {
          'tournament_id': tId,
          'entry_approved': true,
          'is_registered': true,
          if (!request.isSinglePlayerSlot && applicantTeamId.isNotEmpty)
            'team_id': applicantTeamId,
        },
      );
    } catch (_) {}
  }

  /// Admin Reject: declines the pending entry payment, does NOT register the
  /// user or consume a slot, and notifies the player with the reason.
  Future<void> rejectEntryPayment(
    TournamentEntryPaymentRequest request, {
    String reason = '',
  }) async {
    final adminUid = SupabaseService.client.auth.currentUser?.id ?? 'admin';
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final cleanReason = reason.trim().isNotEmpty
        ? reason.trim()
        : 'Payment proof could not be verified. Please re-submit valid proof.';

    final updatedMeta = _buildMetaMap(
      requestCode: request.requestCode,
      tournamentId: request.tournamentId,
      tournamentTitle: request.tournamentTitle,
      gameName: request.gameName,
      format: request.format,
      isSinglePlayerSlot: request.isSinglePlayerSlot,
      userId: request.userId,
      userName: request.userName,
      teamId: request.teamId,
      teamName: request.teamName,
      amountPkr: request.amountPkr,
      paymentMethod: request.paymentMethod,
      transactionId: request.transactionId,
      proofImageUrl: request.proofImageUrl,
      status: 'rejected',
      rejectionReason: cleanReason,
      reviewedBy: adminUid,
      createdAtIso:
          (request.createdAt ?? DateTime.now().toUtc()).toIso8601String(),
      updatedAtIso: nowIso,
      reviewedAtIso: nowIso,
    );

    await SupabaseService.client.from('reward_claims').update({
      'status': 'rejected',
      'admin_note': '$entryPayNotePrefix${jsonEncode(updatedMeta)}',
    }).eq('week_key', request.weekKey);

    final rejectedReq = request.copyWith(
      status: 'rejected',
      rejectionReason: cleanReason,
      reviewedBy: adminUid,
      updatedAt: DateTime.now().toUtc(),
      reviewedAt: DateTime.now().toUtc(),
    );
    _recordUserRequestInMemory(rejectedReq, markOptimisticPending: false);
    cachedAdminRequests = cachedAdminRequests
        .map((r) => r.weekKey == request.weekKey ? rejectedReq : r)
        .toList();
    if (_cachedUserScopeId != null && _cachedUserScopeId == request.userId) {
      await _persistPendingToPrefs(request.userId);
    }
    _bumpRevision();

    try {
      await NotificationService().createNotification(
        userId: request.userId,
        title: '❌ Entry Payment Rejected',
        body:
            'Your entry payment for "${request.tournamentTitle}" was rejected: $cleanReason',
        type: 'tournament',
        additionalData: {'tournament_id': request.tournamentId},
      );
    } catch (_) {}
  }
}
