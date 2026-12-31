// ===============================================================================
// REUSABLE TOURNAMENT CREATE / EDIT MODAL SHEET
// File: lib/widgets/tournament_create_edit_sheet.dart
//
// Reuses the Admin Panel tournament creation form for Tournament Hosts & Admins,
// always stamping `created_by = currentUser.id` on creation, enforcing live
// `profiles.role` authorization, and handling Supabase RLS errors cleanly.
// ===============================================================================

import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/tournament_prize_distribution.dart';
import '../services/supabase_service.dart';
import '../services/team_service.dart';
import '../services/theme_service.dart';
import '../services/tournament_ad_gate_service.dart';
import '../services/tournament_entry_payment_service.dart';
import '../services/tournament_host_service.dart';
import '../screens/tournaments_screen.dart';
import 'tournament_prize_distribution_widgets.dart';

class TournamentCreateEditSheet {
  static const List<String> gameList = [
    'Free Fire',
    'PUBG Mobile',
    'Call Of Duty',
    'Clash Royale',
    'Candy Crush',
    'Garena Free Fire Max',
    'Clash of Clans',
    'Minecraft',
    'eFootball',
    'Asphalt 9',
    'Brawl Stars',
    'Stumble Guys',
    'Ludo',
    '8 Ball Pool',
  ];

  static const Map<String, List<String>> gameMaps = {
    'Free Fire': ['Bermuda', 'Purgatory', 'Kalahari', 'Alpine', 'NeXTerra'],
    'Garena Free Fire Max': [
      'Bermuda',
      'Purgatory',
      'Kalahari',
      'Alpine',
      'NeXTerra',
    ],
    'PUBG Mobile': ['Erangel', 'Miramar', 'Sanhok', 'Vikendi', 'Livik', 'Nusa'],
    'Call Of Duty': ['Isolated', 'Blackout', 'Alcatraz', 'Rebirth Island'],
    'Clash Royale': ['Arena 1', 'Arena 5', 'Arena 9', 'Legendary Arena'],
    'Candy Crush': [
      'Level 1-50',
      'Level 51-100',
      'Level 101-200',
      'Level 201+',
    ],
    'Clash of Clans': ['Home Village', 'Builder Base', 'Clan Capital'],
    'Minecraft': ['Survival World', 'Creative World', 'Skyblock'],
    'eFootball': ['Camp Nou', 'Old Trafford', 'Allianz Stadium', 'San Siro'],
    'Asphalt 9': ['San Francisco', 'Shanghai', 'Cairo', 'Himalayas'],
    'Brawl Stars': ['Gem Grab', 'Brawl Ball', 'Heist', 'Showdown'],
    'Stumble Guys': [
      'Lost Temple',
      'Super Slide',
      'Over and Under',
      'Rush Hour',
    ],
    'Ludo': ['Classic Board', 'Quick Ludo'],
    '8 Ball Pool': ['London', 'Sydney', 'Moscow', 'Las Vegas'],
  };

  static String _getFormatSlotMeaning(String format) {
    if (TeamService.isDuel1v1Format(format)) {
      return '1 Slot = 1 Player (1v1 Duel)';
    }
    final lower = format.trim().toLowerCase();
    if (lower == 'solo') {
      return '1 Slot = 1 Player';
    } else if (lower == 'duo') {
      return '1 Slot = 1 Team (2 players)';
    } else if (lower.contains('single')) {
      return '1 Slot = 1 Team/Entry in a single match room';
    } else {
      return '1 Slot = 1 Team (4 players)';
    }
  }

  static String _getMaxSlotsHelperText(String format, int maxSlots) {
    if (TeamService.isDuel1v1Format(format)) {
      return 'Locked: 2 Competitors • 1v1 (1 Player/Slot)';
    }
    final safeSlots = maxSlots > 0 ? maxSlots : 1;
    final lower = format.trim().toLowerCase();
    if (lower == 'solo') {
      return '$safeSlots ${safeSlots == 1 ? 'Player' : 'Players'} • 1 Slot = 1 Player';
    } else if (lower == 'duo') {
      return '$safeSlots ${safeSlots == 1 ? 'Team' : 'Teams'} • up to ${safeSlots * 2} players';
    } else if (lower.contains('single')) {
      return '$safeSlots ${safeSlots == 1 ? 'Team/Entry' : 'Teams/Entries'} • 1 Slot = 1 Team/Entry in a single match room';
    } else {
      return '$safeSlots ${safeSlots == 1 ? 'Team' : 'Teams'} • up to ${safeSlots * 4} players';
    }
  }

  static String _matchInitialGame(String? rawGame) {
    if (rawGame == null || rawGame.trim().isEmpty) return gameList.first;
    final clean = rawGame.trim().toLowerCase();
    for (final g in gameList) {
      if (g.toLowerCase() == clean) return g;
    }
    for (final g in gameList) {
      if (clean.contains('max') && g == 'Garena Free Fire Max') return g;
      if (g.toLowerCase().contains(clean) || clean.contains(g.toLowerCase())) {
        return g;
      }
    }
    return gameList.first;
  }

  /// Opens the tournament creation/editing bottom sheet.
  /// Returns `true` if a tournament was created or updated.
  static Future<bool> show(
    BuildContext context, {
    Map<String, dynamic>? existingData,
    String? initialGame,
    bool enforceOwnership = true,
    VoidCallback? onSaved,
  }) async {
    final currentUser = SupabaseService.client.auth.currentUser;
    if (currentUser == null || currentUser.id.trim().isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Please sign in first to create or manage tournaments.'),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
      return false;
    }

    // Live role check before opening the form (allows Tournament Hosts & Admins)
    final bool canHost = await TournamentHostService.instance
        .canCurrentUserHostTournaments(forceRefresh: true);
    if (!canHost) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Access denied: Tournament Host permission is required.',
            ),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
      return false;
    }

    final bool isAdminAccount = await TournamentHostService.instance
        .isCurrentUserAdmin(forceRefresh: true);
    final bool isHostAccountOnly = !isAdminAccount;
    List<TournamentPaymentAccountConfig> officialAccounts =
        TournamentEntryPaymentService.instance.cachedGlobalAccounts;
    bool isLoadingOfficialAccounts = isHostAccountOnly && officialAccounts.isEmpty;

    if (!context.mounted) return false;

    final isEdit = existingData != null;
    if (isEdit && enforceOwnership) {
      final ownerId = (existingData['created_by'] ?? '').toString().trim();
      if (ownerId.isNotEmpty && ownerId != currentUser.id.trim()) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Permission denied: You can only edit tournaments you created.',
            ),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
        return false;
      }
    }

    bool isWeeklyRewardMode = isEdit
        ? TeamService.isWeeklyRewardTournament(existingData)
        : false;
    final int existingGCoinsReward = isEdit && !isWeeklyRewardMode
        ? TeamService.parseRegularTournamentGCoinsReward(existingData)
        : 0;
    int requiredAdsToJoin = isEdit && !isWeeklyRewardMode
        ? TournamentAdGateService.resolveRequiredAdsToJoin(existingData)
        : 0;
    final int existingWeeklyFeePerPlayer = isEdit && isWeeklyRewardMode
        ? TeamService.parseTournamentEntryFeePerPlayer(existingData)
            .clamp(0, 100000)
        : 30;
    final String existingCustomBanner = isEdit
        ? TeamService.parseTournamentCustomBanner(existingData)
        : '';

    final titleController =
        TextEditingController(text: (existingData?['title'] ?? '').toString());
    final regularGCoinsController = TextEditingController(
      text: existingGCoinsReward > 0 ? '$existingGCoinsReward' : '0',
    );
    final weeklyEntryFeeController = TextEditingController(
      text: '$existingWeeklyFeePerPlayer',
    );
    final customBannerController = TextEditingController(
      text: existingCustomBanner,
    );
    bool customBannerDirty = false;
    bool didHydrateCustomBanner = false;
    bool didFetchOfficialAccounts = false;
    final TournamentPaymentAccountConfig? existingPayAccount =
        (isEdit && isAdminAccount)
            ? TournamentEntryPaymentService.parsePaymentAccountFromTournament(
                existingData,
              )
            : null;
    String selectedPayMethod = existingPayAccount != null &&
            TournamentEntryPaymentService.paymentMethodOptions
                .contains(existingPayAccount.displayMethod)
        ? existingPayAccount.displayMethod
        : TournamentEntryPaymentService.paymentMethodOptions.first;
    final payAccountTitleController = TextEditingController(
      text: existingPayAccount?.accountTitle ?? '',
    );
    final payAccountNumberController = TextEditingController(
      text: existingPayAccount?.accountNumber ?? '',
    );
    String selectedFormat =
        (existingData?['match_format'] ?? existingData?['format'] ?? 'Squad 4v4')
            .toString()
            .trim();
    if (TeamService.isDuel1v1Format(selectedFormat)) {
      selectedFormat = TeamService.formatDuel1v1;
    } else if (!TeamService.tournamentFormatOptions.contains(selectedFormat)) {
      selectedFormat = 'Squad 4v4';
    }
    final int initialSlotsVal = existingData != null
        ? TeamService.resolveMaxSlotsForTournament(
            existingData,
            formatOverride: selectedFormat,
          )
        : TeamService.defaultMaxSlotsForFormat(selectedFormat);
    final int initialSlotMultiplier =
        TeamService.isSinglePlayerSlotFormat(selectedFormat)
            ? 1
            : (selectedFormat.trim().toLowerCase() == 'duo' ? 2 : 4);
    TournamentPrizeDistribution? configuredPrizeDistribution = isEdit
        ? TeamService.parseTournamentPrizeDistribution(existingData)
        : TournamentPrizeDistribution.smartDefault(
            maxSlots: initialSlotsVal,
            feePerSlot: existingWeeklyFeePerPlayer * initialSlotMultiplier,
          );
    final bool initialPrizeDistEnabled =
        isEdit ? (configuredPrizeDistribution != null || isWeeklyRewardMode) : true;
    final prizeEditorKey = GlobalKey<TournamentPrizeDistributionEditorState>();
    final slotsController = TextEditingController(text: '$initialSlotsVal');
    final rulesController = TextEditingController(
      text: TeamService.resolveTournamentDisplayRules(
        existingData,
        formatOverride: selectedFormat,
      ),
    );
    final roomIdController =
        TextEditingController(text: (existingData?['room_id'] ?? '').toString());
    final roomPassController = TextEditingController(
      text: (existingData?['room_password'] ?? '').toString(),
    );

    String selectedGame = _matchInitialGame(
      (existingData?['game_name'] ?? existingData?['game'] ?? initialGame)
          ?.toString(),
    );
    String selectedMap = (existingData?['map_name'] ?? '').toString().trim();
    if (!(gameMaps[selectedGame] ?? const []).contains(selectedMap)) {
      selectedMap = gameMaps[selectedGame]?.first ?? 'Default';
    }

    DateTime selectedDateTime = DateTime.now().add(const Duration(days: 1));
    if (existingData?['match_time'] != null) {
      final parsed = DateTime.tryParse(existingData!['match_time'].toString());
      if (parsed != null) {
        selectedDateTime = parsed.toLocal();
      }
    }

    bool isSaving = false;
    String? inlineSaveError;
    String? entryFeeNotice;
    bool didSave = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: ThemeService.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (modalContext, setModalState) {
          if (isHostAccountOnly && !didFetchOfficialAccounts) {
            didFetchOfficialAccounts = true;
            TournamentEntryPaymentService.instance
                .fetchGlobalPaymentAccounts(forceRefresh: true)
                .then((fetched) {
              if (!ctx.mounted) return;
              setModalState(() {
                officialAccounts = fetched;
                isLoadingOfficialAccounts = false;
              });
            }).catchError((_) {
              if (!ctx.mounted) return;
              setModalState(() {
                isLoadingOfficialAccounts = false;
              });
            });
          }
          if (isEdit && !didHydrateCustomBanner) {
            didHydrateCustomBanner = true;
            final String editId = (existingData['id'] ?? '').toString().trim();
            if (editId.isNotEmpty) {
              SupabaseService.client
                  .from('tournaments')
                  .select()
                  .eq('id', editId)
                  .maybeSingle()
                  .then((fresh) {
                if (fresh == null || !ctx.mounted) return;
                final freshMap = Map<String, dynamic>.from(fresh);
                if (!customBannerDirty) {
                  final freshBanner = TeamService.parseTournamentCustomBanner(
                    freshMap,
                  );
                  if ((freshMap.containsKey('custom_banner_text') ||
                          freshBanner.isNotEmpty) &&
                      freshBanner != customBannerController.text.trim()) {
                    customBannerController.value = TextEditingValue(
                      text: freshBanner,
                      selection: TextSelection.collapsed(
                        offset: freshBanner.length,
                      ),
                    );
                  }
                }
                if (isAdminAccount) {
                  final freshPayAccount = TournamentEntryPaymentService
                      .parsePaymentAccountFromTournament(freshMap);
                  if (freshPayAccount != null &&
                      freshPayAccount.isConfigured &&
                      payAccountNumberController.text.trim().isEmpty &&
                      payAccountTitleController.text.trim().isEmpty) {
                    setModalState(() {
                      if (TournamentEntryPaymentService.paymentMethodOptions
                          .contains(freshPayAccount.displayMethod)) {
                        selectedPayMethod = freshPayAccount.displayMethod;
                      }
                      payAccountTitleController.text =
                          freshPayAccount.accountTitle;
                      payAccountNumberController.text =
                          freshPayAccount.accountNumber;
                    });
                  }
                }
                if (configuredPrizeDistribution == null ||
                    configuredPrizeDistribution!.activeTopWinners.isEmpty) {
                  final freshDist =
                      TeamService.parseTournamentPrizeDistribution(freshMap);
                  if (freshDist != null &&
                      freshDist.activeTopWinners.isNotEmpty) {
                    configuredPrizeDistribution = freshDist;
                    prizeEditorKey.currentState?.hydrateFromSaved(freshDist);
                  }
                }
              }).catchError((_) {});
            }
          }
          final bool isDuel1v1Selected =
              TeamService.isDuel1v1Format(selectedFormat);
          final bool isSoloSelected =
              selectedFormat.trim().toLowerCase() == 'solo';
          final int parsedMaxSlots = isDuel1v1Selected
              ? 2
              : (int.tryParse(slotsController.text.trim()) ??
                  TeamService.defaultMaxSlotsForFormat(selectedFormat));
          final String dynamicSlotsHelper =
              _getMaxSlotsHelperText(selectedFormat, parsedMaxSlots);
          final String formatSlotRule = _getFormatSlotMeaning(selectedFormat);
          final int parsedRegularCoins =
              (int.tryParse(regularGCoinsController.text.trim()) ?? 0)
                  .clamp(0, 1000000);
          final int parsedWeeklyFeePerPlayer =
              (int.tryParse(weeklyEntryFeeController.text.trim()) ?? 0)
                  .clamp(0, 100000);
          final int weeklyFeeSlotMultiplier =
              TeamService.isSinglePlayerSlotFormat(selectedFormat)
                  ? 1
                  : (selectedFormat.trim().toLowerCase() == 'duo' ? 2 : 4);
          final int parsedWeeklyFeePerTeam =
              parsedWeeklyFeePerPlayer * weeklyFeeSlotMultiplier;

          final bool isDarkModal = ThemeService.isDarkMode;
          final Color regularAccent =
              isDarkModal ? const Color(0xFF00FF88) : const Color(0xFF047857);
          final Color weeklyAccent =
              isDarkModal ? const Color(0xFFFFB800) : const Color(0xFFB45309);

          Future<void> performSave() async {
            if (isSaving) return;
            final title = titleController.text.trim();
            if (title.isEmpty) {
              setModalState(
                () => inlineSaveError = 'Please enter a tournament title!',
              );
              return;
            }
            if (title.length > 120) {
              setModalState(
                () => inlineSaveError =
                    'Tournament title must be 120 characters or fewer.',
              );
              return;
            }

            setModalState(() {
              isSaving = true;
              inlineSaveError = null;
            });

            try {
              // Re-verify live host/admin permission right before mutating `tournaments`
              final bool stillAllowedToHost = await TournamentHostService
                  .instance
                  .canCurrentUserHostTournaments(forceRefresh: true);
              if (!stillAllowedToHost) {
                if (ctx.mounted) {
                  setModalState(() {
                    isSaving = false;
                    inlineSaveError =
                        'Permission denied: Your Tournament Host role was revoked.';
                  });
                }
                return;
              }

              final uid =
                  SupabaseService.client.auth.currentUser?.id.trim() ?? '';
              if (uid.isEmpty) {
                throw PostgrestException(
                  message: 'Not signed in',
                  code: '42501',
                );
              }

              final DateTime matchTimeUtc = selectedDateTime.toUtc();
              final DateTime lockCutoffUtc =
                  matchTimeUtc.subtract(const Duration(minutes: 3));
              final bool isBeforeEntryLock =
                  DateTime.now().toUtc().isBefore(lockCutoffUtc);
              final String existingStatus =
                  (existingData?['status'] ?? 'upcoming')
                      .toString()
                      .trim()
                      .toLowerCase();
              final String resolvedStatus = (!isEdit ||
                      existingStatus.isEmpty ||
                      (existingStatus != 'completed' && isBeforeEntryLock))
                  ? 'upcoming'
                  : existingStatus;
              final int clampedMaxSlots =
                  TeamService.isDuel1v1Format(selectedFormat)
                      ? 2
                      : (int.tryParse(slotsController.text.trim()) ??
                              TeamService.defaultMaxSlotsForFormat(
                                selectedFormat,
                              ))
                          .clamp(2, 100);
              final int regularGCoinsVal = isWeeklyRewardMode
                  ? 0
                  : (int.tryParse(regularGCoinsController.text.trim()) ?? 0)
                      .clamp(0, 1000000);
              final int effectiveRequiredAds = isWeeklyRewardMode
                  ? 0
                  : (isAdminAccount
                      ? requiredAdsToJoin.clamp(
                          TournamentAdGateService.minConfigurableAds,
                          TournamentAdGateService.maxConfigurableAds,
                        )
                      : (isEdit
                          ? TournamentAdGateService.resolveRequiredAdsToJoin(
                              existingData,
                            )
                          : 0));
              final int effectiveWeeklyPerPlayer =
                  (int.tryParse(weeklyEntryFeeController.text.trim()) ?? 0)
                      .clamp(0, 100000);
              final int effectiveWeeklyPerTeam =
                  effectiveWeeklyPerPlayer * weeklyFeeSlotMultiplier;
              final String customBannerVal = customBannerController.text.trim();
              final TournamentPaymentAccountConfig? officialPrimaryAccount =
                  officialAccounts.isNotEmpty
                      ? officialAccounts.first
                      : (TournamentEntryPaymentService
                              .instance.cachedGlobalAccounts.isNotEmpty
                          ? TournamentEntryPaymentService
                              .instance.cachedGlobalAccounts.first
                          : null);
              final String payTitleVal = isHostAccountOnly
                  ? (officialPrimaryAccount?.accountTitle.trim() ?? '')
                  : payAccountTitleController.text.trim();
              final String payNumVal = isHostAccountOnly
                  ? (officialPrimaryAccount?.accountNumber.trim() ?? '')
                  : payAccountNumberController.text.trim();
              final String resolvedPayMethod = isHostAccountOnly
                  ? (officialPrimaryAccount?.displayMethod ?? 'EasyPaisa')
                  : selectedPayMethod;
              final bool hasPerTournamentPay =
                  isWeeklyRewardMode && payNumVal.isNotEmpty;
              // Never allow HOST accounts to embed custom [PAY_ACC:...] tokens
              final String paymentAccountToken =
                  (!isHostAccountOnly && hasPerTournamentPay)
                      ? TournamentPaymentAccountConfig(
                          method: resolvedPayMethod,
                          accountTitle: payTitleVal,
                          accountNumber: payNumVal,
                        ).toBase64UrlToken()
                      : '';
              final TournamentPrizeDistribution? effectivePrizeDistribution =
                  isWeeklyRewardMode
                      ? (prizeEditorKey.currentState?.currentDistribution ??
                          configuredPrizeDistribution)
                      : null;
              final String encodedRules =
                  TeamService.encodeRulesWithTournamentMode(
                rawRules: rulesController.text.trim(),
                isWeeklyReward: isWeeklyRewardMode,
                regularGCoinsReward: regularGCoinsVal,
                requiredAdsToJoin: effectiveRequiredAds,
                matchFormat: selectedFormat,
                customBannerText: '',
                weeklyEntryFeePerPlayer:
                    isWeeklyRewardMode ? effectiveWeeklyPerPlayer : null,
                weeklyEntryFeePerTeam:
                    isWeeklyRewardMode ? effectiveWeeklyPerTeam : null,
                prizeDistribution: effectivePrizeDistribution,
                paymentAccountToken: paymentAccountToken,
              );

              final String? customBannerColumnVal =
                  customBannerVal.isEmpty ? null : customBannerVal;
              final String? payMethodColVal =
                  hasPerTournamentPay ? resolvedPayMethod : null;
              final String? payTitleColVal =
                  hasPerTournamentPay && payTitleVal.isNotEmpty
                      ? payTitleVal
                      : null;
              final String? payNumberColVal =
                  hasPerTournamentPay ? payNumVal : null;
              final payload = <String, dynamic>{
                'title': title,
                'game_name': selectedGame,
                'match_format': selectedFormat,
                'tournament_type': isWeeklyRewardMode
                    ? TeamService.tournamentModeWeeklyReward
                    : TeamService.tournamentModeRegular,
                'is_weekly_reward': isWeeklyRewardMode,
                'prize_pool': isWeeklyRewardMode
                    ? 'Direct Payout'
                    : (regularGCoinsVal > 0 ? '$regularGCoinsVal G-Coins' : '0'),
                'entry_fee': isWeeklyRewardMode
                    ? '$effectiveWeeklyPerTeam'
                    : 'Free',
                'entry_fee_per_player':
                    isWeeklyRewardMode ? effectiveWeeklyPerPlayer : 0,
                'entry_fee_per_team':
                    isWeeklyRewardMode ? effectiveWeeklyPerTeam : 0,
                'reward_g_coins': regularGCoinsVal,
                'required_ads_to_join': effectiveRequiredAds,
                'custom_banner_text': customBannerColumnVal,
                'payment_method': payMethodColVal,
                'payment_account_title': payTitleColVal,
                'payment_account_number': payNumberColVal,
                if (effectivePrizeDistribution != null)
                  'prize_distribution': effectivePrizeDistribution.toJson(),
                'max_slots': clampedMaxSlots,
                'max_teams': clampedMaxSlots,
                'map_name': selectedMap,
                'room_id': roomIdController.text.trim(),
                'room_password': roomPassController.text.trim(),
                'match_time': matchTimeUtc.toIso8601String(),
                'rules': encodedRules,
                'status': resolvedStatus,
                'updated_at': DateTime.now().toUtc().toIso8601String(),
              };

              if (!isEdit) {
                payload['created_by'] = uid;
                payload['host_id'] = uid;
                payload['created_at'] = DateTime.now().toUtc().toIso8601String();
                payload['joined_teams_count'] = 0;
              }

              final savedRow = await TeamService.insertOrUpdateTournamentSafely(
                payload: payload,
                existingId: isEdit ? existingData['id']?.toString() : null,
                enforceCreatedByUserId:
                    (isEdit && enforceOwnership) ? uid : null,
              );

              final String savedId = (savedRow?['id'] ??
                      (isEdit ? existingData['id'] : null) ??
                      '')
                  .toString()
                  .trim();
              if (savedId.isNotEmpty) {
                TeamService.cacheSavedPrizeDistribution(
                  savedId,
                  effectivePrizeDistribution,
                );
                final mergedSaved = <String, dynamic>{
                  if (isEdit) ...existingData,
                  ...payload,
                  if (savedRow != null) ...savedRow,
                  'id': savedId,
                  'rules': encodedRules,
                  'custom_banner_text': customBannerColumnVal,
                  'payment_method':
                      savedRow?['payment_method'] ?? payMethodColVal,
                  'payment_account_title':
                      savedRow?['payment_account_title'] ?? payTitleColVal,
                  'payment_account_number':
                      savedRow?['payment_account_number'] ?? payNumberColVal,
                  if (effectivePrizeDistribution != null)
                    'prize_distribution': effectivePrizeDistribution.toJson(),
                };
                final globalIdx = SupabaseService.cachedTournaments.indexWhere(
                  (t) => (t['id'] ?? '').toString().trim() == savedId,
                );
                if (globalIdx >= 0) {
                  SupabaseService.cachedTournaments[globalIdx] = mergedSaved;
                } else {
                  SupabaseService.cachedTournaments.insert(0, mergedSaved);
                }
              }

              didSave = true;
              TournamentsScreen.invalidateCache();
              onSaved?.call();
              if (ctx.mounted) {
                Navigator.pop(ctx);
              }
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      isEdit
                          ? 'Tournament updated successfully! 🚀'
                          : (isWeeklyRewardMode
                              ? 'Reward Tournament Published! 🏆'
                              : 'Tournament Published Successfully! 🏆'),
                      style: const TextStyle(
                        color: Colors.black,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    backgroundColor: const Color(0xFF00FF88),
                  ),
                );
              }
            } catch (e) {
              if (TournamentHostService.isPermissionOrRlsError(e)) {
                await TournamentHostService.instance
                    .fetchCurrentUserRole(forceRefresh: true);
              }
              final friendlyErr = TournamentHostService.formatRlsOrActionError(
                e,
                fallbackAction:
                    isEdit ? 'update tournament' : 'create tournament',
              );
              if (ctx.mounted) {
                setModalState(() {
                  isSaving = false;
                  inlineSaveError = friendlyErr;
                });
              }
            } finally {
              if (ctx.mounted && isSaving) {
                setModalState(() => isSaving = false);
              }
            }
          }

          return Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              16,
              16,
              MediaQuery.of(ctx).viewInsets.bottom + 20,
            ),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        isEdit ? 'Edit Tournament ⚙️' : 'Create Tournament 🏆',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: isSaving ? null : () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  if (!isAdminAccount) ...[
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF38BDF8).withOpacity(
                          isDarkModal ? 0.12 : 0.1,
                        ),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: const Color(0xFF38BDF8).withOpacity(0.4),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 16,
                            color: isDarkModal
                                ? const Color(0xFF38BDF8)
                                : const Color(0xFF0284C7),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Uploaded win proofs are sent directly to Admin for review. Only Admin can accept or reject win proofs.',
                              style: TextStyle(
                                color: isDarkModal
                                    ? const Color(0xFFE0F2FE)
                                    : const Color(0xFF0C4A6E),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                height: 1.35,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Text(
                    'Tournament Mode',
                    style: TextStyle(
                      color: ThemeService.textSecondary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => setModalState(() {
                            isWeeklyRewardMode = false;
                            inlineSaveError = null;
                          }),
                          child: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: !isWeeklyRewardMode
                                  ? regularAccent.withOpacity(0.14)
                                  : ThemeService.cardSecondary,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: !isWeeklyRewardMode
                                    ? regularAccent
                                    : ThemeService.border,
                                width: !isWeeklyRewardMode ? 1.6 : 1,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      !isWeeklyRewardMode
                                          ? Icons.radio_button_checked_rounded
                                          : Icons.radio_button_off_rounded,
                                      size: 16,
                                      color: !isWeeklyRewardMode
                                          ? regularAccent
                                          : ThemeService.textSecondary,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        'Regular / Daily',
                                        style: TextStyle(
                                          color: ThemeService.textPrimary,
                                          fontWeight: FontWeight.w900,
                                          fontSize: 12.2,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  (isSoloSelected || isDuel1v1Selected)
                                      ? 'Free (PKR 0) • Optional G-Coins'
                                      : 'Free (PKR 0) • +25 Pts / G-Coins',
                                  style: TextStyle(
                                    color: ThemeService.textSecondary,
                                    fontSize: 10.2,
                                    fontWeight: FontWeight.w600,
                                    height: 1.25,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => setModalState(() {
                            isWeeklyRewardMode = true;
                            inlineSaveError = null;
                          }),
                          child: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: isWeeklyRewardMode
                                  ? weeklyAccent.withOpacity(0.16)
                                  : ThemeService.cardSecondary,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: isWeeklyRewardMode
                                    ? weeklyAccent
                                    : ThemeService.border,
                                width: isWeeklyRewardMode ? 1.6 : 1,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      isWeeklyRewardMode
                                          ? Icons.radio_button_checked_rounded
                                          : Icons.radio_button_off_rounded,
                                      size: 16,
                                      color: isWeeklyRewardMode
                                          ? weeklyAccent
                                          : ThemeService.textSecondary,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        'Reward Tournament',
                                        style: TextStyle(
                                          color: ThemeService.textPrimary,
                                          fontWeight: FontWeight.w900,
                                          fontSize: 12.2,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Direct Payout • Custom PKR Fee',
                                  style: TextStyle(
                                    color: ThemeService.textSecondary,
                                    fontSize: 10.2,
                                    fontWeight: FontWeight.w600,
                                    height: 1.25,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: titleController,
                    style:
                        TextStyle(color: ThemeService.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      labelText: isWeeklyRewardMode
                          ? 'Reward Tournament Title'
                          : 'Regular / Daily Tournament Title',
                      filled: true,
                      fillColor: ThemeService.cardSecondary,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          key: ValueKey(
                            'host_game_dropdown_${isWeeklyRewardMode}_$selectedGame',
                          ),
                          value: selectedGame,
                          isExpanded: true,
                          dropdownColor: ThemeService.card,
                          decoration: InputDecoration(
                            labelText: 'Game',
                            filled: true,
                            fillColor: ThemeService.cardSecondary,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          items: gameList
                              .map(
                                (g) => DropdownMenuItem(
                                  value: g,
                                  child: Text(
                                    g,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: (val) {
                            if (val != null) {
                              setModalState(() {
                                selectedGame = val;
                                selectedMap =
                                    gameMaps[selectedGame]?.first ?? 'Default';
                              });
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          key: ValueKey(
                            'host_format_dropdown_${isWeeklyRewardMode}_$selectedFormat',
                          ),
                          value: selectedFormat,
                          isExpanded: true,
                          dropdownColor: ThemeService.card,
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                          decoration: InputDecoration(
                            labelText: 'Format',
                            helperText: formatSlotRule,
                            helperMaxLines: 2,
                            helperStyle: TextStyle(
                              color: regularAccent,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 14,
                            ),
                            filled: true,
                            fillColor: ThemeService.cardSecondary,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          selectedItemBuilder: (ctx) {
                            return TeamService.tournamentFormatOptions.map((f) {
                              return Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  f,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              );
                            }).toList();
                          },
                          items: const [
                            DropdownMenuItem(
                              value: 'Solo',
                              child: Text(
                                'Solo (1 Player/Slot)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: '1vs1 Duel',
                              child: Text(
                                '1vs1 Duel (1v1 / 2 Slots)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: 'Duo',
                              child: Text(
                                'Duo (2 Players/Slot)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: 'Squad 4v4',
                              child: Text(
                                'Squad 4v4 (4 Players/Slot)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: 'Single Match',
                              child: Text(
                                'Single Match (1 Team/Slot)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                          onChanged: (val) {
                            if (val == null) return;
                            setModalState(() {
                              final bool wasDuel1v1 =
                                  TeamService.isDuel1v1Format(selectedFormat);
                              selectedFormat = val;
                              if (TeamService.isDuel1v1Format(val)) {
                                slotsController.text = '2';
                                final currentRules =
                                    rulesController.text.trim();
                                if (currentRules.isEmpty ||
                                    TeamService.isAutoFormatConversionRules(
                                      currentRules,
                                    )) {
                                  rulesController.text =
                                      TeamService.defaultDuel1v1Rules;
                                }
                              } else {
                                if (!isEdit || wasDuel1v1) {
                                  slotsController.text =
                                      '${TeamService.defaultMaxSlotsForFormat(val)}';
                                }
                                if (rulesController.text.trim() ==
                                    TeamService.defaultDuel1v1Rules) {
                                  rulesController.text =
                                      TeamService.defaultTournamentRules;
                                }
                              }
                            });
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: customBannerController,
                    maxLines: 2,
                    minLines: 1,
                    onChanged: (_) {
                      customBannerDirty = true;
                    },
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                    decoration: InputDecoration(
                      labelText: 'Custom Tournament Banner Text (Optional)',
                      hintText:
                          'e.g., Direct Payout to Winner • Verified by Admin',
                      prefixIcon: Icon(
                        Icons.campaign_rounded,
                        color: isWeeklyRewardMode ? weeklyAccent : regularAccent,
                        size: 18,
                      ),
                      helperText:
                          'Shown inside the tournament card & banner for players.',
                      helperStyle: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                      filled: true,
                      fillColor: ThemeService.cardSecondary,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (isWeeklyRewardMode) ...[
                    TextField(
                      controller: weeklyEntryFeeController,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setModalState(() {
                        entryFeeNotice = null;
                      }),
                      style: TextStyle(
                        color: ThemeService.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                      decoration: InputDecoration(
                        labelText: 'Entry Fee (PKR / Player)',
                        hintText: '30',
                        prefixIcon: Icon(
                          Icons.payments_rounded,
                          color: weeklyAccent,
                          size: 18,
                        ),
                        suffixText: 'PKR',
                        suffixStyle: TextStyle(
                          color: weeklyAccent,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                        ),
                        helperText:
                            '${(isSoloSelected || isDuel1v1Selected) ? 'Entry Total' : 'Squad Total'}: PKR ${TeamService.formatCoinCount(parsedWeeklyFeePerTeam)} (PKR ${TeamService.formatCoinCount(parsedWeeklyFeePerPlayer)}/player)',
                        helperStyle: TextStyle(
                          color: weeklyAccent,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                        ),
                        filled: true,
                        fillColor: ThemeService.cardSecondary,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TournamentPrizeDistributionEditor(
                      key: prizeEditorKey,
                      initialDistribution: configuredPrizeDistribution,
                      initialEnabled: initialPrizeDistEnabled,
                      maxSlots: parsedMaxSlots,
                      feePerSlot: (isSoloSelected || isDuel1v1Selected)
                          ? parsedWeeklyFeePerPlayer
                          : parsedWeeklyFeePerTeam,
                      isSinglePlayer: isSoloSelected || isDuel1v1Selected,
                      autoSyncUntilEdited: !isEdit,
                      onChanged: (dist) {
                        configuredPrizeDistribution = dist;
                      },
                    ),
                    const SizedBox(height: 10),
                    if (isHostAccountOnly)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: ThemeService.cardSecondary,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: weeklyAccent.withOpacity(0.55),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.lock_rounded,
                                  color: weeklyAccent,
                                  size: 16,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Gamers ID Official Payment Account',
                                    style: TextStyle(
                                      color: ThemeService.textPrimary,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: weeklyAccent.withOpacity(0.16),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    'LOCKED',
                                    style: TextStyle(
                                      color: weeklyAccent,
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.4,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            if (isLoadingOfficialAccounts)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 6),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: weeklyAccent,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      'Loading official payment account...',
                                      style: TextStyle(
                                        color: ThemeService.textSecondary,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            else if (officialAccounts.isNotEmpty)
                              Column(
                                children: officialAccounts.map((acc) {
                                  return Container(
                                    width: double.infinity,
                                    margin: const EdgeInsets.only(bottom: 6),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: ThemeService.card,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: ThemeService.border,
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 7,
                                            vertical: 2,
                                          ),
                                          decoration: BoxDecoration(
                                            color: weeklyAccent.withOpacity(0.14),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            acc.bankName.isNotEmpty
                                                ? '${acc.displayMethod} • ${acc.bankName}'
                                                : acc.displayMethod,
                                            style: TextStyle(
                                              color: weeklyAccent,
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w900,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                acc.displayTitle,
                                                style: TextStyle(
                                                  color:
                                                      ThemeService.textSecondary,
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                              Text(
                                                acc.accountNumber,
                                                style: TextStyle(
                                                  color:
                                                      ThemeService.textPrimary,
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w900,
                                                  fontFamily: 'monospace',
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                }).toList(),
                              )
                            else
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: ThemeService.card,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: ThemeService.border,
                                  ),
                                ),
                                child: Text(
                                  'Gamers ID Official Account (Managed by Admin)',
                                  style: TextStyle(
                                    color: ThemeService.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            const SizedBox(height: 6),
                            Text(
                              'All entry fees are collected by Gamers ID Official Account. Host commissions/rewards are settled after the match.',
                              style: TextStyle(
                                color: ThemeService.textSecondary,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                height: 1.35,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: ThemeService.cardSecondary,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: ThemeService.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.account_balance_wallet_outlined,
                                  color: weeklyAccent,
                                  size: 16,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Entry Payment Account (Optional Override)',
                                    style: TextStyle(
                                      color: ThemeService.textPrimary,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                                if (payAccountNumberController.text
                                        .trim()
                                        .isNotEmpty ||
                                    payAccountTitleController.text
                                        .trim()
                                        .isNotEmpty)
                                  TextButton(
                                    style: TextButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      minimumSize: Size.zero,
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                    onPressed: () {
                                      setModalState(() {
                                        payAccountTitleController.clear();
                                        payAccountNumberController.clear();
                                      });
                                    },
                                    child: const Text(
                                      'Clear Override',
                                      style: TextStyle(
                                        color: Color(0xFFFF4655),
                                        fontSize: 11,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'Optional: Leave blank to automatically use your Global Admin Payment Account(s) from Entry Payments across all tournaments.',
                              style: TextStyle(
                                color: ThemeService.textSecondary,
                                fontSize: 10.5,
                              ),
                            ),
                            const SizedBox(height: 8),
                            DropdownButtonFormField<String>(
                              value: selectedPayMethod,
                              dropdownColor: ThemeService.card,
                              decoration: InputDecoration(
                                labelText: 'Payment Method',
                                filled: true,
                                fillColor: ThemeService.card,
                                isDense: true,
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              items: TournamentEntryPaymentService
                                  .paymentMethodOptions
                                  .map(
                                    (m) => DropdownMenuItem<String>(
                                      value: m,
                                      child: Text(
                                        m,
                                        style: TextStyle(
                                          color: ThemeService.textPrimary,
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  )
                                  .toList(),
                              onChanged: (val) {
                                if (val != null) {
                                  setModalState(() => selectedPayMethod = val);
                                }
                              },
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: payAccountTitleController,
                                    style: TextStyle(
                                      color: ThemeService.textPrimary,
                                      fontSize: 12.5,
                                    ),
                                    decoration: InputDecoration(
                                      labelText: 'Account Title',
                                      hintText: 'Holder Name',
                                      filled: true,
                                      fillColor: ThemeService.card,
                                      isDense: true,
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TextField(
                                    controller: payAccountNumberController,
                                    keyboardType: TextInputType.phone,
                                    style: TextStyle(
                                      color: ThemeService.textPrimary,
                                      fontSize: 12.5,
                                    ),
                                    decoration: InputDecoration(
                                      labelText: 'Account Number',
                                      hintText: '03XX-XXXXXXX',
                                      filled: true,
                                      fillColor: ThemeService.card,
                                      isDense: true,
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                  ] else ...[
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: regularGCoinsController,
                            keyboardType: TextInputType.number,
                            onChanged: (_) => setModalState(() {}),
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontSize: 13,
                            ),
                            decoration: InputDecoration(
                              labelText: 'Optional G-Coins Reward',
                              helperText: (isSoloSelected || isDuel1v1Selected)
                                  ? (parsedRegularCoins > 0
                                      ? '+$parsedRegularCoins G-Coins'
                                      : 'Optional G-Coins (No Team Leaderboard Pts in Solo)')
                                  : (parsedRegularCoins > 0
                                      ? '+$parsedRegularCoins G-Coins + 25 Pts'
                                      : '+25 Leaderboard Pts Only'),
                              helperMaxLines: 2,
                              helperStyle: TextStyle(
                                color: regularAccent,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                              ),
                              filled: true,
                              fillColor: ThemeService.cardSecondary,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () {
                              setModalState(() {
                                entryFeeNotice =
                                    'Regular / Daily tournaments are Free Entry (PKR 0). Switch to Reward Tournament mode above to set a PKR entry fee.';
                              });
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 11,
                              ),
                              decoration: BoxDecoration(
                                color: ThemeService.cardSecondary,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: entryFeeNotice != null
                                      ? regularAccent
                                      : ThemeService.border,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Entry Fee',
                                    style: TextStyle(
                                      color: ThemeService.textSecondary,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Free (PKR 0)',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: regularAccent,
                                      fontSize: 12.8,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (entryFeeNotice != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        entryFeeNotice!,
                        style: TextStyle(
                          color: regularAccent,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                    if (isAdminAccount) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          color: requiredAdsToJoin > 0
                              ? const Color(0xFF38BDF8).withOpacity(0.10)
                              : ThemeService.cardSecondary,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: requiredAdsToJoin > 0
                                ? const Color(0xFF38BDF8).withOpacity(0.50)
                                : ThemeService.border,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.ondemand_video_rounded,
                                  size: 16,
                                  color: requiredAdsToJoin > 0
                                      ? (isDarkModal
                                          ? const Color(0xFF38BDF8)
                                          : const Color(0xFF0369A1))
                                      : ThemeService.textSecondary,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Optional Ad-Gate (Required Ads to Join)',
                                    style: TextStyle(
                                      color: ThemeService.textPrimary,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: requiredAdsToJoin > 0
                                        ? const Color(0xFF38BDF8)
                                            .withOpacity(0.18)
                                        : ThemeService.card,
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(
                                      color: requiredAdsToJoin > 0
                                          ? const Color(0xFF38BDF8)
                                              .withOpacity(0.45)
                                          : ThemeService.border,
                                    ),
                                  ),
                                  child: Text(
                                    requiredAdsToJoin == 0
                                        ? 'Off (0)'
                                        : '$requiredAdsToJoin ${requiredAdsToJoin == 1 ? 'Ad' : 'Ads'}',
                                    style: TextStyle(
                                      color: requiredAdsToJoin > 0
                                          ? (isDarkModal
                                              ? const Color(0xFF38BDF8)
                                              : const Color(0xFF0369A1))
                                          : ThemeService.textSecondary,
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              requiredAdsToJoin == 0
                                  ? 'Direct Free join without watching ads.'
                                  : 'Players must complete $requiredAdsToJoin rewarded ${requiredAdsToJoin == 1 ? 'ad' : 'ads'} before joining.',
                              style: TextStyle(
                                color: ThemeService.textSecondary,
                                fontSize: 10.8,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                for (final count
                                    in TournamentAdGateService.adminPresetCounts)
                                  InkWell(
                                    borderRadius: BorderRadius.circular(8),
                                    onTap: () => setModalState(() {
                                      requiredAdsToJoin = count;
                                    }),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        color: requiredAdsToJoin == count
                                            ? const Color(0xFF38BDF8)
                                                .withOpacity(0.22)
                                            : ThemeService.card,
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: requiredAdsToJoin == count
                                              ? const Color(0xFF38BDF8)
                                              : ThemeService.border,
                                          width: requiredAdsToJoin == count
                                              ? 1.4
                                              : 1.0,
                                        ),
                                      ),
                                      child: Text(
                                        count == 0 ? '0 (Off)' : '$count',
                                        style: TextStyle(
                                          color: requiredAdsToJoin == count
                                              ? (isDarkModal
                                                  ? const Color(0xFF38BDF8)
                                                  : const Color(0xFF0369A1))
                                              : ThemeService.textPrimary,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: slotsController,
                          readOnly: isDuel1v1Selected,
                          keyboardType: TextInputType.number,
                          onChanged: (_) {
                            if (isDuel1v1Selected) return;
                            setModalState(() {});
                          },
                          style: TextStyle(
                            color: isDuel1v1Selected
                                ? ThemeService.textSecondary
                                : ThemeService.textPrimary,
                            fontSize: 13,
                            fontWeight: isDuel1v1Selected
                                ? FontWeight.w800
                                : FontWeight.w500,
                          ),
                          decoration: InputDecoration(
                            labelText: isDuel1v1Selected
                                ? 'Max Slots (Locked)'
                                : 'Max Slots',
                            suffixIcon: isDuel1v1Selected
                                ? Icon(
                                    Icons.lock_outline_rounded,
                                    size: 16,
                                    color: regularAccent,
                                  )
                                : null,
                            helperText: dynamicSlotsHelper,
                            helperMaxLines: 2,
                            helperStyle: TextStyle(
                              color: isDuel1v1Selected
                                  ? regularAccent
                                  : (isDarkModal
                                      ? const Color(0xFFFFD700)
                                      : const Color(0xFFB45309)),
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                            ),
                            filled: true,
                            fillColor: ThemeService.cardSecondary,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          key: ValueKey(
                            'host_map_dropdown_${selectedGame}_$selectedMap',
                          ),
                          value: selectedMap,
                          isExpanded: true,
                          dropdownColor: ThemeService.card,
                          decoration: InputDecoration(
                            labelText: 'Map Name',
                            filled: true,
                            fillColor: ThemeService.cardSecondary,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          items: (gameMaps[selectedGame] ?? const ['Default'])
                              .map(
                                (m) => DropdownMenuItem(
                                  value: m,
                                  child: Text(
                                    m,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              )
                              .toList(),
                          onChanged: (val) {
                            if (val != null) {
                              setModalState(() => selectedMap = val);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  if (isSoloSelected) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Solo Slots:',
                          style: TextStyle(
                            color: ThemeService.textSecondary,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        for (final preset in const [48, 50, 16, 8, 4, 2])
                          InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () => setModalState(() {
                              slotsController.text = '$preset';
                            }),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: parsedMaxSlots == preset
                                    ? regularAccent.withOpacity(0.18)
                                    : ThemeService.cardSecondary,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: parsedMaxSlots == preset
                                      ? regularAccent
                                      : ThemeService.border,
                                ),
                              ),
                              child: Text(
                                preset == 48 || preset == 50
                                    ? '$preset'
                                    : '$preset (Test)',
                                style: TextStyle(
                                  color: parsedMaxSlots == preset
                                      ? regularAccent
                                      : ThemeService.textPrimary,
                                  fontSize: 10.8,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: roomIdController,
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: 13,
                          ),
                          decoration: InputDecoration(
                            labelText: 'Room ID (Optional)',
                            filled: true,
                            fillColor: ThemeService.cardSecondary,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: roomPassController,
                          style: TextStyle(
                            color: ThemeService.textPrimary,
                            fontSize: 13,
                          ),
                          decoration: InputDecoration(
                            labelText: 'Room Password',
                            filled: true,
                            fillColor: ThemeService.cardSecondary,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  InkWell(
                    onTap: () async {
                      final pickedDate = await showDatePicker(
                        context: ctx,
                        initialDate: selectedDateTime,
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(const Duration(days: 365)),
                      );
                      if (pickedDate != null && ctx.mounted) {
                        final pickedTime = await showTimePicker(
                          context: ctx,
                          initialTime: TimeOfDay.fromDateTime(selectedDateTime),
                        );
                        if (pickedTime != null) {
                          setModalState(() {
                            selectedDateTime = DateTime(
                              pickedDate.year,
                              pickedDate.month,
                              pickedDate.day,
                              pickedTime.hour,
                              pickedTime.minute,
                            );
                          });
                        }
                      }
                    },
                    child: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: ThemeService.cardSecondary,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: ThemeService.border),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.access_time_filled_rounded,
                            color: regularAccent,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Match Time: ${DateFormat('dd MMM yyyy, hh:mm a').format(selectedDateTime)}',
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontSize: 12.2,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: ThemeService.cardSecondary,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: regularAccent.withOpacity(0.4),
                      ),
                    ),
                    child: Builder(
                      builder: (context) {
                        final String previewRules =
                            TeamService.resolveTournamentDisplayRules(
                          null,
                          rawRulesOverride: rulesController.text.trim(),
                          formatOverride: selectedFormat,
                        );
                        final bool isRtl =
                            TeamService.containsRtlScript(previewRules);
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '🏆 Tournament Rules ($formatSlotRule • $dynamicSlotsHelper)',
                              style: TextStyle(
                                color: regularAccent,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Directionality(
                              textDirection: isRtl
                                  ? ui.TextDirection.rtl
                                  : ui.TextDirection.ltr,
                              child: Text(
                                previewRules,
                                textAlign:
                                    isRtl ? TextAlign.right : TextAlign.left,
                                style: TextStyle(
                                  color: ThemeService.textPrimary,
                                  fontSize: isRtl ? 11.5 : 11,
                                  height: isRtl ? 1.55 : 1.38,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  if (inlineSaveError != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFF4655).withOpacity(0.12),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: const Color(0xFFFF4655).withOpacity(0.6),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.error_outline_rounded,
                            color: Color(0xFFFF4655),
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              inlineSaveError!,
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton.icon(
                      onPressed: isSaving ? null : performSave,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF00FF88),
                        foregroundColor: const Color(0xFF0B0F14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      icon: isSaving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Color(0xFF0B0F14),
                              ),
                            )
                          : const Icon(
                              Icons.rocket_launch_rounded,
                              size: 17,
                              color: Color(0xFF0B0F14),
                            ),
                      label: Text(
                        isSaving
                            ? 'Saving...'
                            : (isEdit
                                ? 'Save Changes'
                                : 'Publish Tournament 🚀'),
                        style: const TextStyle(
                          color: Color(0xFF0B0F14),
                          fontWeight: FontWeight.w900,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    return didSave;
  }
}
