// ═══════════════════════════════════════════════════════════════════════════════
// CREATE / EDIT GAMER ID SCREEN — Exact Mockup Design + Referral Code System
// File: lib/screens/create_gamer_id_screen.dart
// ═══════════════════════════════════════════════════════════════════════════════
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/cupertino.dart'
    show
        CupertinoDatePicker,
        CupertinoDatePickerMode,
        CupertinoTextThemeData,
        CupertinoTheme,
        CupertinoThemeData,
        DatePickerDateOrder;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:image_picker/image_picker.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../constants/game_ranks_data.dart';
import '../constants/gamer_theme.dart';
import '../models/gamer_user_model.dart';
import '../services/coin_wallet_service.dart';
import '../services/gamer_auth_service.dart';
import '../services/image_compression_service.dart';
import '../services/supabase_service.dart';
import '../services/theme_service.dart';
import '../services/language_service.dart';
import '../widgets/gamer_avatar.dart';
import 'gamer_auth_screen.dart';
import 'gamer_main_navigation_screen.dart';

class CreateGamerIdScreen extends StatefulWidget {
  final bool isEditing;
  final GamerUser? existingUser;

  const CreateGamerIdScreen({
    super.key,
    this.isEditing = false,
    this.existingUser,
  });

  @override
  State<CreateGamerIdScreen> createState() => _CreateGamerIdScreenState();
}

class _CreateGamerIdScreenState extends State<CreateGamerIdScreen> {
  final _usernameController = TextEditingController();
  final _displayNameController = TextEditingController();
  final _ignController = TextEditingController();
  final _bioController = TextEditingController();
  final _rankController = TextEditingController();
  final _gameIdController = TextEditingController();
  final _referralCodeController = TextEditingController();
  final _usernameFocusNode = FocusNode();
  final _ignFocusNode = FocusNode();
  final _gameIdFocusNode = FocusNode();

  DateTime? _selectedDob;
  int? _legacyAge;

  String? _selectedGame = GameRanksData.defaultGame;
  String? _selectedRank;
  Map<String, String> _gameRanks = <String, String>{};
  bool _hasUserEditedGameOrRank = false;
  String _selectedRole = 'All-Rounder';
  String _selectedGender = '';
  String _photoUrl = '';
  String _coverUrl = '';
  File? _pickedImageFile;
  File? _pickedCoverFile;
  bool _isSaving = false;
  Timer? _usernameDebounce;
  bool _isCheckingUsername = false;
  bool? _isUsernameAvailable;
  String? _usernameStatusText;
  String _lastCheckedUsername = '';

  static const String _defaultBgmiCoverUrl =
      'https://images.unsplash.com/photo-1542751371-adc38448a05e?w=1200&auto=format&fit=crop&q=80';

  final List<Map<String, dynamic>> _gamingPresets = [
    {'id': 'preset:helmet', 'icon': Icons.sports_motorsports_rounded},
    {'id': 'preset:skull', 'icon': Icons.sports_esports_rounded},
    {'id': 'preset:ninja', 'icon': Icons.shield_rounded},
    {'id': 'preset:crown', 'icon': Icons.emoji_events_rounded},
    {'id': 'preset:crosshair', 'icon': Icons.gps_fixed_rounded},
  ];

  static const List<Map<String, dynamic>> _esportsRoles = [
    {'label': 'Rusher', 'icon': Icons.flash_on_rounded},
    {'label': 'IGL', 'icon': Icons.campaign_rounded},
    {'label': 'Sniper', 'icon': Icons.gps_fixed_rounded},
    {'label': 'Support', 'icon': Icons.shield_rounded},
    {'label': 'All-Rounder', 'icon': Icons.stars_rounded},
  ];

  static const List<Map<String, dynamic>> _genderOptions = [
    {'label': 'Male', 'icon': Icons.male_rounded},
    {'label': 'Female', 'icon': Icons.female_rounded},
  ];

  String _normalizeGender(String? raw) {
    final s = (raw ?? '').trim().toLowerCase();
    if (s == 'male' || s == 'm') return 'Male';
    if (s == 'female' || s == 'f') return 'Female';
    return '';
  }

  @override
  void initState() {
    super.initState();
    final sourceUser = widget.existingUser ?? GamerAuthService().currentGamer;
    final fbUser = GamerAuthService().currentUser;
    final meta = fbUser?.userMetadata ?? {};
    final authName = (meta['full_name'] ?? meta['name'] ?? meta['display_name'] ?? '').toString();
    final authAvatar = (meta['avatar_url'] ?? meta['picture'] ?? '').toString();
    final authGender = _normalizeGender(meta['gender']?.toString());

    if (sourceUser != null) {
      final existingUsername = sourceUser.username.trim();
      _usernameController.text = existingUsername;
      if (existingUsername.isNotEmpty) {
        _isUsernameAvailable = true;
      }
      _displayNameController.text = sourceUser.displayName.trim().isNotEmpty
          ? sourceUser.displayName
          : authName;
      _ignController.text = sourceUser.inGameName.trim();
      _selectedRole = sourceUser.preferredRole.trim().isNotEmpty
          ? sourceUser.preferredRole.trim()
          : 'All-Rounder';
      final normalizedSourceGender = _normalizeGender(sourceUser.gender);
      _selectedGender = normalizedSourceGender.isNotEmpty
          ? normalizedSourceGender
          : authGender;
      _bioController.text = sourceUser.bio;
      _gameRanks = Map<String, String>.from(
        GameRanksData.sanitizeGameRanks(sourceUser.gameRanks),
      );
      final rawInitialGame = sourceUser.primaryGame.trim().isNotEmpty
          ? sourceUser.primaryGame.trim()
          : (sourceUser.selectedGame.trim().isNotEmpty
              ? sourceUser.selectedGame.trim()
              : sourceUser.favoriteGame.trim());
      _selectedGame = GameRanksData.resolveCanonicalGame(rawInitialGame) ??
          GameRanksData.defaultGame;

      final rawUserRank = sourceUser.primaryRank.trim().isNotEmpty
          ? sourceUser.primaryRank.trim()
          : (sourceUser.selectedRank.trim().isNotEmpty
              ? sourceUser.selectedRank.trim()
              : sourceUser.rank.trim());
      final savedFromMap =
          GameRanksData.resolveValidRank(_selectedGame, _gameRanks[_selectedGame]);
      final savedFromPrimary =
          GameRanksData.resolveValidRank(_selectedGame, rawUserRank);
      final resolvedInitialRank = savedFromMap ?? savedFromPrimary;
      if (resolvedInitialRank != null) {
        _selectedRank = resolvedInitialRank;
        _gameRanks[_selectedGame!] = resolvedInitialRank;
      } else {
        _selectedRank = _selectedGame == GameRanksData.otherGame
            ? GameRanksData.unrankedLabel
            : null;
      }
      _rankController.text = _selectedRank ?? '';
      final rawGameId = sourceUser.gameId.trim();
      _gameIdController.text =
          (!widget.isEditing && rawGameId == '12345') ? '' : rawGameId;
      _selectedDob = sourceUser.dateOfBirth != null
          ? DateTime(
              sourceUser.dateOfBirth!.year,
              sourceUser.dateOfBirth!.month,
              sourceUser.dateOfBirth!.day,
            )
          : null;
      _legacyAge = _selectedDob != null
          ? _calculateAge(_selectedDob!)
          : ((sourceUser.age != null && sourceUser.age! > 0) ? sourceUser.age : null);
      _photoUrl = sourceUser.photoUrl.trim().isNotEmpty ? sourceUser.photoUrl : authAvatar;
      _coverUrl = sourceUser.coverUrl;
    } else {
      if (fbUser != null) {
        _displayNameController.text = authName;
        if (authAvatar.isNotEmpty) _photoUrl = authAvatar;
      }
      _selectedGame = GameRanksData.defaultGame;
      _selectedRank = null;
      _gameRanks = <String, String>{};
      _rankController.text = '';
      _gameIdController.text = '';
      _ignController.text = '';
      _selectedRole = 'All-Rounder';
      _selectedGender = authGender;
      _selectedDob = null;
      _legacyAge = null;
    }
    _loadSavedProfileMetadata();
  }

  Future<void> _loadSavedProfileMetadata() async {
    final uid = widget.existingUser?.uid ?? GamerAuthService().currentUid;
    if (uid == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final localAge = prefs.getInt('user_age_$uid');
      final rawLocalDob = prefs.getString('user_dob_$uid');
      final localDob = (rawLocalDob != null && rawLocalDob.isNotEmpty)
          ? DateTime.tryParse(rawLocalDob)
          : null;
      final localIgn = prefs.getString('user_ign_$uid');
      final localRole = prefs.getString('user_role_$uid');
      final localGender = prefs.getString('user_gender_$uid');
      final localPrimaryGame = prefs.getString('user_primary_game_$uid');
      final localPrimaryRank = prefs.getString('user_primary_rank_$uid');
      final rawLocalGameRanks = prefs.getString('user_game_ranks_$uid');
      Map<String, String> localGameRanks = <String, String>{};
      if (rawLocalGameRanks != null && rawLocalGameRanks.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawLocalGameRanks);
          if (decoded is Map) {
            localGameRanks = GameRanksData.sanitizeGameRanks(decoded);
          }
        } catch (_) {}
      }
      final data = await SupabaseService.getUser(uid);
      Map<String, String> dbGameRanks = <String, String>{};
      final rawDbGameRanks = data?['game_ranks'] ?? data?['gameRanks'];
      if (rawDbGameRanks is Map) {
        dbGameRanks = GameRanksData.sanitizeGameRanks(rawDbGameRanks);
      } else if (rawDbGameRanks is String && rawDbGameRanks.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawDbGameRanks);
          if (decoded is Map) {
            dbGameRanks = GameRanksData.sanitizeGameRanks(decoded);
          }
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          if (_ignController.text.trim().isEmpty) {
            final dbIgn = (data?['in_game_name'] ?? data?['inGameName'] ?? data?['ign'] ?? '').toString().trim();
            final resolvedIgn = dbIgn.isNotEmpty ? dbIgn : (localIgn?.trim() ?? '');
            if (resolvedIgn.isNotEmpty) {
              _ignController.text = resolvedIgn;
            }
          }
          final dbRole = (data?['preferred_role'] ?? data?['preferredRole'] ?? '').toString().trim();
          final resolvedRole = dbRole.isNotEmpty ? dbRole : (localRole?.trim() ?? '');
          if (resolvedRole.isNotEmpty) {
            _selectedRole = resolvedRole;
          }
          final dbGender = _normalizeGender((data?['gender'] ?? data?['sex'] ?? '').toString());
          final resolvedGender = dbGender.isNotEmpty
              ? dbGender
              : _normalizeGender(localGender);
          if (resolvedGender.isNotEmpty) {
            _selectedGender = resolvedGender;
          }

          // Merge persisted per-game ranks without clobbering in-session edits.
          if (_hasUserEditedGameOrRank) {
            final mergedRanks = <String, String>{
              ...localGameRanks,
              ...dbGameRanks,
              ..._gameRanks,
            };
            _gameRanks = mergedRanks;
          } else {
            final mergedRanks = <String, String>{
              ...localGameRanks,
              ..._gameRanks,
              ...dbGameRanks,
            };
            final rawDbGame = (data?['primary_game'] ??
                    data?['primaryGame'] ??
                    data?['selected_game'] ??
                    data?['favorite_game'] ??
                    data?['game_name'] ??
                    '')
                .toString()
                .trim();
            final resolvedGame = GameRanksData.resolveCanonicalGame(
                  rawDbGame.isNotEmpty ? rawDbGame : localPrimaryGame,
                ) ??
                _selectedGame;

            final rawDbRank = (data?['primary_rank'] ??
                    data?['primaryRank'] ??
                    data?['selected_rank'] ??
                    data?['gamer_rank'] ??
                    data?['rank'] ??
                    '')
                .toString()
                .trim();
            final candidatePrimaryRank =
                rawDbRank.isNotEmpty ? rawDbRank : (localPrimaryRank ?? '').trim();

            if (resolvedGame != null) {
              final validPrimary =
                  GameRanksData.resolveValidRank(resolvedGame, candidatePrimaryRank);
              if (validPrimary != null && !mergedRanks.containsKey(resolvedGame)) {
                mergedRanks[resolvedGame] = validPrimary;
              }
              _gameRanks = mergedRanks;
              _selectedGame = resolvedGame;
              final activeRank = GameRanksData.resolveValidRank(
                resolvedGame,
                _gameRanks[resolvedGame] ?? candidatePrimaryRank,
              );
              _selectedRank = activeRank ??
                  (resolvedGame == GameRanksData.otherGame
                      ? GameRanksData.unrankedLabel
                      : null);
              _rankController.text = _selectedRank ?? '';
            } else {
              _gameRanks = mergedRanks;
            }
          }

          if (_selectedDob == null) {
            final rawDbDob = data?['date_of_birth'] ?? data?['dateOfBirth'] ?? data?['dob'];
            DateTime? parsedDbDob;
            if (rawDbDob is DateTime) {
              parsedDbDob = rawDbDob;
            } else if (rawDbDob != null) {
              parsedDbDob = DateTime.tryParse(rawDbDob.toString());
            }
            final resolvedDob = parsedDbDob ?? localDob;
            if (resolvedDob != null) {
              _selectedDob = DateTime(resolvedDob.year, resolvedDob.month, resolvedDob.day);
              _legacyAge = _calculateAge(_selectedDob!);
            } else if (_legacyAge == null) {
              final dbAge = data?['age'];
              final parsedDbAge = dbAge is num
                  ? dbAge.toInt()
                  : int.tryParse(dbAge?.toString() ?? '');
              final resolvedAge = (parsedDbAge != null && parsedDbAge > 0)
                  ? parsedDbAge
                  : localAge;
              if (resolvedAge != null && resolvedAge > 0) {
                _legacyAge = resolvedAge;
              }
            }
          }
        });
      }
      if (!widget.isEditing) {
        final pendingRef = await CoinWalletService.getPendingReferralCode();
        if (mounted &&
            pendingRef.isNotEmpty &&
            _referralCodeController.text.trim().isEmpty) {
          setState(() {
            _referralCodeController.text = pendingRef;
          });
        }
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _usernameDebounce?.cancel();
    _usernameFocusNode.dispose();
    _ignFocusNode.dispose();
    _gameIdFocusNode.dispose();
    _usernameController.dispose();
    _displayNameController.dispose();
    _ignController.dispose();
    _bioController.dispose();
    _rankController.dispose();
    _gameIdController.dispose();
    _referralCodeController.dispose();
    super.dispose();
  }

  void _onUsernameChanged(String value) {
    _usernameDebounce?.cancel();
    final noAt = value.replaceFirst(RegExp(r'^@+'), '').trim();
    final clean = noAt.toLowerCase();
    _lastCheckedUsername = clean;

    if (clean.isEmpty) {
      setState(() {
        _isCheckingUsername = false;
        _isUsernameAvailable = null;
        _usernameStatusText = null;
      });
      return;
    }

    if (noAt.contains(RegExp(r'\s'))) {
      setState(() {
        _isCheckingUsername = false;
        _isUsernameAvailable = false;
        _usernameStatusText = 'Spaces are not allowed — use letters, numbers & _ only';
      });
      return;
    }

    if (!RegExp(r'^[a-z0-9_]+$').hasMatch(clean)) {
      setState(() {
        _isCheckingUsername = false;
        _isUsernameAvailable = false;
        _usernameStatusText = 'Only English letters (a-z), numbers (0-9) & underscores (_) allowed';
      });
      return;
    }

    if (clean.length < 3) {
      setState(() {
        _isCheckingUsername = false;
        _isUsernameAvailable = false;
        _usernameStatusText = 'Username must be at least 3 characters';
      });
      return;
    }

    if (clean.length > 15) {
      setState(() {
        _isCheckingUsername = false;
        _isUsernameAvailable = false;
        _usernameStatusText = 'Username cannot exceed 15 characters';
      });
      return;
    }

    final currentUid = widget.existingUser?.uid ?? GamerAuthService().currentUid;
    final existingOwnUsername = widget.existingUser?.username.trim().toLowerCase() ?? '';
    if (widget.isEditing && existingOwnUsername.isNotEmpty && clean == existingOwnUsername) {
      setState(() {
        _isCheckingUsername = false;
        _isUsernameAvailable = true;
        _usernameStatusText = null;
      });
      return;
    }

    setState(() {
      _isCheckingUsername = true;
      _isUsernameAvailable = null;
      _usernameStatusText = 'Checking availability...';
    });

    _usernameDebounce = Timer(const Duration(milliseconds: 400), () async {
      final available = await GamerAuthService().isUsernameAvailable(
        clean,
        currentUid: currentUid,
      );
      if (!mounted || _lastCheckedUsername != clean) return;
      setState(() {
        _isCheckingUsername = false;
        _isUsernameAvailable = available;
        _usernameStatusText = available
            ? '@$clean is available'
            : '@$clean is already taken! Try another name.';
      });
    });
  }

  Future<void> _pickImageFromGallery() async {
    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 400,
        maxHeight: 400,
        imageQuality: 78,
      );
      if (picked != null) {
        final compressed = await ImageCompressionService.compressAvatarOrLogo(
          File(picked.path),
        );
        if (!mounted) return;
        setState(() => _pickedImageFile = compressed);
      }
    } catch (_) {}
  }

  Future<void> _pickCoverFromGallery() async {
    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1080,
        maxHeight: 600,
        imageQuality: 78,
      );
      if (picked != null) {
        final compressed = await ImageCompressionService.compressPostImage(
          File(picked.path),
        );
        if (!mounted) return;
        setState(() => _pickedCoverFile = compressed);
      }
    } catch (_) {}
  }

  Future<ReferralClaimResult?> _processReferralBonus(
    String newUid,
    String inputCode, {
    String? newUserName,
  }) async {
    final cleanCode = inputCode.trim();
    if (cleanCode.isEmpty) return null;

    try {
      final result = await CoinWalletService().claimReferralBonusWithResult(
        userId: newUid,
        explicitCode: cleanCode,
        newUserName: newUserName,
        allowClearPendingOnFailure: true,
        requireCompletedProfile: false,
      );
      debugPrint(
        '[CreateGamerIdScreen] Referral RPC result -> ${result.formatSummary()}',
      );
      return result;
    } catch (e, st) {
      debugPrint('[CreateGamerIdScreen] Referral bonus error: $e\n$st');
      return ReferralClaimResult(
        ok: false,
        status: 'client_error',
        coinsAwarded: 0,
        balanceAfter: null,
        message: e.toString().replaceFirst('Exception:', '').trim(),
        errorDetails: e.toString(),
      );
    }
  }

  Future<void> _saveGamerId() async {
    final rawUsername = _usernameController.text
        .trim()
        .replaceFirst(RegExp(r'^@+'), '')
        .toLowerCase();
    final enteredGameId = _gameIdController.text.trim();
    final int? parsedAge =
        _selectedDob != null ? _calculateAge(_selectedDob!) : _legacyAge;
    if (parsedAge != null && (parsedAge < 13 || parsedAge > 100)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please select a valid date of birth (13+ years)'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }
    final uid = GamerAuthService().currentUid;
    if (uid == null) return;

    if (rawUsername.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter a gamer username'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    final isSameExistingUsername = widget.isEditing &&
        widget.existingUser != null &&
        rawUsername == widget.existingUser!.username.trim().toLowerCase();

    if (!isSameExistingUsername && !RegExp(r'^[a-z0-9_]{3,15}$').hasMatch(rawUsername)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Username must be 3-15 characters (letters, numbers, _ only)'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    final String? validatedPrimaryGame =
        GameRanksData.resolveCanonicalGame(_selectedGame);
    if (validatedPrimaryGame == null ||
        !GAME_RANKS.containsKey(validatedPrimaryGame)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please select your primary game before saving.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    setState(() => _isSaving = true);
    try {
      if (!isSameExistingUsername) {
        final available = await GamerAuthService().isUsernameAvailable(
          rawUsername,
          currentUid: uid,
        );
        if (!available) {
          if (mounted) {
            setState(() {
              _isUsernameAvailable = false;
              _usernameStatusText = '@$rawUsername is already taken! Try another name.';
            });
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Username @$rawUsername is already taken. Please choose an available name.'),
                backgroundColor: Colors.redAccent,
              ),
            );
          }
          return;
        }
      }

      String finalPhotoUrl = _photoUrl;
      if (_pickedImageFile != null) {
        final uploaded = await GamerAuthService().uploadProfilePhoto(_pickedImageFile!, uid);
        if (uploaded.isNotEmpty) finalPhotoUrl = uploaded;
      }

      String finalCoverUrl = _coverUrl;
      if (_pickedCoverFile != null) {
        final uploaded = await GamerAuthService().uploadCoverPhoto(_pickedCoverFile!, uid);
        if (uploaded.isNotEmpty) finalCoverUrl = uploaded;
      }

      final String primaryGame = validatedPrimaryGame;
      final Map<String, String> finalGameRanks = Map<String, String>.from(
        GameRanksData.sanitizeGameRanks(_gameRanks),
      );
      final String? validSelectedRank =
          GameRanksData.resolveValidRank(primaryGame, _selectedRank);
      final String primaryRank = validSelectedRank ?? GameRanksData.unrankedLabel;
      if (validSelectedRank != null) {
        finalGameRanks[primaryGame] = validSelectedRank;
      } else if (primaryGame == GameRanksData.otherGame) {
        finalGameRanks[primaryGame] = GameRanksData.unrankedLabel;
      } else {
        finalGameRanks.remove(primaryGame);
      }

      final enteredIgn = _ignController.text.trim();
      final existing = widget.existingUser ?? GamerAuthService().currentGamer;
      final gamerUser = GamerUser(
        uid: uid,
        username: rawUsername,
        displayName: _displayNameController.text.trim().isNotEmpty
            ? _displayNameController.text.trim()
            : (enteredIgn.isNotEmpty ? enteredIgn : rawUsername),
        photoUrl: finalPhotoUrl,
        coverUrl: finalCoverUrl.isNotEmpty ? finalCoverUrl : (existing?.coverUrl ?? ''),
        bio: _bioController.text.trim(),
        favoriteGame: primaryGame,
        selectedGame: primaryGame,
        primaryGame: primaryGame,
        selectedRank: primaryRank,
        rank: primaryRank,
        primaryRank: primaryRank,
        gameRanks: finalGameRanks,
        games: existing?.games ?? const [],
        rankScreenshot: existing?.rankScreenshot ?? '',
        rankStatus: existing?.rankStatus ?? 'None',
        isRankVerified: existing?.isRankVerified ?? false,
        followersCount: existing?.followersCount ?? 0,
        followingCount: existing?.followingCount ?? 0,
        postsCount: existing?.postsCount ?? 0,
        likesReceived: existing?.likesReceived ?? 0,
        reportsCount: existing?.reportsCount ?? 0,
        isVerified: existing?.isVerified ?? false,
        verificationStatus: existing?.verificationStatus ?? 'none',
        isVerifiedBlue: existing?.isVerifiedBlue ?? false,
        isBlueTickVerified: existing?.isBlueTickVerified ?? false,
        blueTickStatus: existing?.blueTickStatus ?? 'none',
        gameId: enteredGameId,
        inGameName: enteredIgn,
        preferredRole: _selectedRole,
        gender: _selectedGender,
        age: parsedAge,
        dateOfBirth: _selectedDob,
        coins: existing?.coins ?? 0,
        createdAt: existing?.createdAt ?? DateTime.now(),
        isPrivate: existing?.isPrivate ?? false,
        showGameUid: existing?.showGameUid ?? true,
        showMatchStats: existing?.showMatchStats ?? true,
        showSquad: existing?.showSquad ?? true,
        showAllies: existing?.showAllies ?? true,
        allowChallenges: existing?.allowChallenges ?? true,
        showGcoinsBalance: existing?.showGcoinsBalance ?? true,
        showMainGameRank: existing?.showMainGameRank ?? true,
        showOnlineLastSeen: existing?.showOnlineLastSeen ?? true,
        allowDirectMessages: existing?.allowDirectMessages ?? true,
        isRankPublic: existing?.isRankPublic ?? true,
        isUidPublic: existing?.isUidPublic ?? true,
        isCoinsPublic: existing?.isCoinsPublic ?? true,
        isMemberSincePublic: existing?.isMemberSincePublic ?? true,
        isFollowingPublic: existing?.isFollowingPublic ?? true,
        isFollowersPublic: existing?.isFollowersPublic ?? true,
        isBioPublic: existing?.isBioPublic ?? true,
        isGamePublic: existing?.isGamePublic ?? true,
      );

      final saved = await GamerAuthService().saveGamerProfile(gamerUser);
      if (!saved) {
        throw Exception('Could not save profile to database. Please try again.');
      }

      // Apply referral bonus if entered on login screen OR during initial account setup
      ReferralClaimResult? referralResult;
      if (!widget.isEditing) {
        final typedRef = _referralCodeController.text.trim();
        final pendingRef = typedRef.isNotEmpty
            ? typedRef
            : await CoinWalletService.getPendingReferralCode();
        if (pendingRef.isNotEmpty) {
          referralResult = await _processReferralBonus(
            uid,
            pendingRef,
            newUserName: gamerUser.displayName.trim().isNotEmpty
                ? gamerUser.displayName.trim()
                : gamerUser.username.trim(),
          );
        }
      }

      if (mounted) {
        if (referralResult != null) {
          final Color refBg = referralResult.ok
              ? const Color(0xFF00C853)
              : (referralResult.isBlockedDuplicateDevice ||
                      referralResult.errorDetails != null
                  ? Colors.redAccent
                  : Colors.orangeAccent);
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                content: Text(
                  'Profile saved!\n${referralResult.formatSummary()}',
                ),
                backgroundColor: refBg,
                behavior: SnackBarBehavior.floating,
                duration: const Duration(seconds: 6),
              ),
            );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Profile updated successfully!'),
              backgroundColor: Color(0xFF00C853),
            ),
          );
        }
        if (widget.isEditing && Navigator.of(context).canPop()) {
          Navigator.of(context).pop(true);
        } else {
          Navigator.of(context).pushAndRemoveUntil(
            MaterialPageRoute(builder: (_) => const GamerMainNavigationScreen()),
            (route) => false,
          );
        }
      }
    } catch (e) {
      if (mounted) {
        final errStr = e.toString();
        final isDuplicate = errStr.contains('23505') ||
            errStr.toLowerCase().contains('duplicate key') ||
            errStr.toLowerCase().contains('users_username_key');
        final friendlyMessage = isDuplicate
            ? 'Username @$rawUsername is already taken! Try another name.'
            : 'Error: ${errStr.replaceFirst("Exception:", "").trim()}';
        if (isDuplicate) {
          setState(() {
            _isUsernameAvailable = false;
            _usernameStatusText = '@$rawUsername is already taken! Try another name.';
          });
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(friendlyMessage), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _handleBackNavigation() async {
    FocusScope.of(context).unfocus();
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
      return;
    }

    final existingGamer = GamerAuthService().currentGamer;
    if (existingGamer != null && existingGamer.username.trim().isNotEmpty) {
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const GamerMainNavigationScreen()),
        (route) => false,
      );
      return;
    }

    if (!mounted) return;
    final shouldReturnToLogin = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel Profile Setup?'),
        content: const Text(
          'Your Gamer ID is not complete yet. Do you want to stay or return to Sign In?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Stay'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF7A00),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Go Back'),
          ),
        ],
      ),
    );

    if (shouldReturnToLogin == true && mounted) {
      await GamerAuthService().signOut();
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const GamerAuthScreen()),
        (route) => false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        final isDark = ThemeService.isDarkMode;

        final bgColor = isDark ? const Color(0xFF0D1117) : const Color(0xFFF8FAFC);
        final cardColor = isDark ? const Color(0xFF161B22) : Colors.white;
        final secondaryCard = isDark ? const Color(0xFF21262D) : const Color(0xFFF1F5F9);
        final borderColor = isDark ? const Color(0xFF30363D) : const Color(0xFFE2E8F0);
        final primaryTextColor = isDark ? Colors.white : const Color(0xFF0F172A);
        final subTextColor = isDark ? const Color(0xFF8B949E) : const Color(0xFF64748B);

        return PopScope(
          canPop: false,
          onPopInvoked: (didPop) {
            if (!didPop) {
              _handleBackNavigation();
            }
          },
          child: Scaffold(
            backgroundColor: bgColor,
            appBar: AppBar(
              backgroundColor: isDark ? const Color(0xFF161B22) : Colors.white,
              elevation: 0.5,
              leading: IconButton(
                icon: Icon(Icons.arrow_back, color: primaryTextColor),
                onPressed: _handleBackNavigation,
              ),
              title: Text(
                widget.isEditing ? 'Edit Gamer ID' : 'Create Gamer ID',
                style: TextStyle(
                  color: primaryTextColor,
                  fontWeight: FontWeight.w900,
                  fontSize: 18,
                ),
              ),
            ),
          body: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 1. Cover Photo & Main Avatar
                Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.center,
                  children: [
                    Container(
                      height: 140,
                      width: double.infinity,
                      decoration: BoxDecoration(color: secondaryCard),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (_pickedCoverFile != null)
                            Image.file(_pickedCoverFile!, fit: BoxFit.cover)
                          else if (_coverUrl.isNotEmpty)
                            CachedNetworkImage(
                              imageUrl: _coverUrl,
                              fit: BoxFit.cover,
                              memCacheWidth: 800,
                              maxWidthDiskCache: 800,
                              errorWidget: (_, __, ___) => CachedNetworkImage(
                                imageUrl: _defaultBgmiCoverUrl,
                                fit: BoxFit.cover,
                                memCacheWidth: 800,
                                maxWidthDiskCache: 800,
                              ),
                            )
                          else
                            CachedNetworkImage(
                              imageUrl: _defaultBgmiCoverUrl,
                              fit: BoxFit.cover,
                              memCacheWidth: 800,
                              maxWidthDiskCache: 800,
                            ),
                          Container(color: Colors.black.withOpacity(0.25)),
                          Positioned(
                            top: 12,
                            right: 12,
                            child: InkWell(
                              onTap: _pickCoverFromGallery,
                              borderRadius: BorderRadius.circular(20),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: Colors.black.withOpacity(0.7),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: const Row(
                                  children: [
                                    Icon(Icons.camera_alt_outlined, color: Colors.white, size: 14),
                                    SizedBox(width: 4),
                                    Text(
                                      'Change Cover Photo',
                                      style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Positioned(
                      bottom: -40,
                      child: Stack(
                        alignment: Alignment.bottomRight,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: const RadialGradient(
                                colors: [Color(0xFFFF9432), Color(0xFFFF5400)],
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: const Color(0xFFFF7A00).withOpacity(0.4),
                                  blurRadius: 16,
                                  spreadRadius: 2,
                                ),
                              ],
                            ),
                            child: GamerAvatar(
                              photoUrl: _photoUrl,
                              imageFile: _pickedImageFile,
                              displayName: _displayNameController.text.isNotEmpty
                                  ? _displayNameController.text
                                  : 'Gamer',
                              radius: 40,
                              borderColor: Colors.transparent,
                            ),
                          ),
                          InkWell(
                            onTap: _pickImageFromGallery,
                            child: Container(
                              padding: const EdgeInsets.all(6),
                              decoration: const BoxDecoration(
                                color: Color(0xFFFF7A00),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.camera_alt, color: Colors.white, size: 14),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 50),

                Center(
                  child: InkWell(
                    onTap: _pickImageFromGallery,
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.photo_library_rounded, size: 16, color: Color(0xFFFF7A00)),
                        SizedBox(width: 6),
                        Text(
                          'Upload from Gallery',
                          style: TextStyle(
                            color: Color(0xFFFF7A00),
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                Center(
                  child: Text(
                    'Pro Gamer Avatar Presets',
                    style: TextStyle(
                      color: primaryTextColor,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: _gamingPresets.map((preset) {
                    final isSel = _photoUrl == preset['id'] && _pickedImageFile == null;
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: InkWell(
                        onTap: () {
                          setState(() {
                            _pickedImageFile = null;
                            _photoUrl = preset['id'] as String;
                          });
                        },
                        child: Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: isSel ? const Color(0xFF1E293B) : secondaryCard,
                            border: Border.all(
                              color: isSel ? const Color(0xFFFF7A00) : borderColor,
                              width: isSel ? 2 : 1,
                            ),
                          ),
                          child: Icon(
                            preset['icon'] as IconData,
                            color: isSel ? Colors.white : subTextColor,
                            size: 22,
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),

                const SizedBox(height: 20),

                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 2. Gamer Username
                      Row(
                        children: [
                          Text(
                            'Gamer Username',
                            style: TextStyle(
                              color: primaryTextColor,
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                          if (_isUsernameAvailable == true) ...[
                            const SizedBox(width: 4),
                            const Icon(Icons.check_circle, color: Color(0xFF00C853), size: 14),
                          ],
                        ],
                      ),
                      const SizedBox(height: 6),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _usernameFocusNode.requestFocus(),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                          decoration: BoxDecoration(
                            color: cardColor,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: _isUsernameAvailable == false
                                  ? Colors.redAccent
                                  : (_isUsernameAvailable == true
                                      ? const Color(0xFF00C853)
                                      : borderColor),
                            ),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.person, color: subTextColor, size: 18),
                              const SizedBox(width: 10),
                              Text(
                                '@',
                                style: TextStyle(
                                  color: subTextColor,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: TextField(
                                  controller: _usernameController,
                                  focusNode: _usernameFocusNode,
                                  autocorrect: false,
                                  enableSuggestions: false,
                                  keyboardType: TextInputType.text,
                                  textInputAction: TextInputAction.next,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.singleLineFormatter,
                                    LengthLimitingTextInputFormatter(20),
                                  ],
                                  onChanged: _onUsernameChanged,
                                  style: TextStyle(
                                    color: primaryTextColor,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 14,
                                  ),
                                  decoration: InputDecoration(
                                    hintText: 'Enter username',
                                    hintStyle: TextStyle(
                                      color: subTextColor.withOpacity(0.6),
                                      fontWeight: FontWeight.normal,
                                      fontSize: 13,
                                    ),
                                    border: InputBorder.none,
                                    counterText: '',
                                    isDense: true,
                                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                                  ),
                                ),
                              ),
                              if (_isCheckingUsername)
                                const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              else if (_isUsernameAvailable == true) ...[
                                const Icon(Icons.check_circle, color: Color(0xFF00C853), size: 18),
                                const SizedBox(width: 6),
                                Icon(Icons.edit_outlined, size: 16, color: subTextColor),
                              ] else if (_isUsernameAvailable == false) ...[
                                const Icon(Icons.cancel_rounded, color: Colors.redAccent, size: 18),
                                const SizedBox(width: 6),
                                Icon(Icons.edit_outlined, size: 16, color: subTextColor),
                              ] else
                                Icon(Icons.edit_outlined, size: 16, color: subTextColor),
                            ],
                          ),
                        ),
                      ),
                      if (_usernameStatusText != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          _usernameStatusText!,
                          style: TextStyle(
                            color: _isCheckingUsername
                                ? subTextColor
                                : (_isUsernameAvailable == true
                                    ? const Color(0xFF00C853)
                                    : Colors.redAccent),
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],

                      const SizedBox(height: 14),

                      // 3. In-Game Name (IGN) (Optional) & Game Character ID / UID
                      Row(
                        children: [
                          Text(
                            'In-Game Name (IGN)',
                            style: TextStyle(
                              color: primaryTextColor,
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: secondaryCard,
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(color: borderColor),
                            ),
                            child: Text(
                              'Optional',
                              style: TextStyle(
                                color: subTextColor,
                                fontWeight: FontWeight.w600,
                                fontSize: 10,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _ignFocusNode.requestFocus(),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                          decoration: BoxDecoration(
                            color: cardColor,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: borderColor),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.badge_outlined, color: subTextColor, size: 18),
                              const SizedBox(width: 10),
                              Expanded(
                                child: TextField(
                                  controller: _ignController,
                                  focusNode: _ignFocusNode,
                                  keyboardType: TextInputType.text,
                                  textInputAction: TextInputAction.next,
                                  maxLength: 30,
                                  style: TextStyle(
                                    color: primaryTextColor,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 14,
                                  ),
                                  decoration: InputDecoration(
                                    hintText: 'Enter your in-game name (IGN)',
                                    hintStyle: TextStyle(
                                      color: subTextColor.withOpacity(0.6),
                                      fontWeight: FontWeight.normal,
                                      fontSize: 13,
                                    ),
                                    border: InputBorder.none,
                                    counterText: '',
                                    isDense: true,
                                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                                  ),
                                ),
                              ),
                              Icon(Icons.edit_outlined, size: 16, color: subTextColor),
                            ],
                          ),
                        ),
                      ),

                      const SizedBox(height: 14),

                      // Game Character ID / UID
                      Text(
                        'Game Character ID / UID',
                        style: TextStyle(
                          color: primaryTextColor,
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 6),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _gameIdFocusNode.requestFocus(),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                          decoration: BoxDecoration(
                            color: cardColor,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: borderColor),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.sports_esports_rounded, color: Color(0xFFFF7A00), size: 18),
                              const SizedBox(width: 10),
                              Expanded(
                                child: TextField(
                                  controller: _gameIdController,
                                  focusNode: _gameIdFocusNode,
                                  keyboardType: TextInputType.text,
                                  textInputAction: TextInputAction.next,
                                  maxLength: 30,
                                  style: TextStyle(
                                    color: primaryTextColor,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 14,
                                  ),
                                  decoration: InputDecoration(
                                    hintText: 'Enter your Character ID / UID',
                                    hintStyle: TextStyle(
                                      color: subTextColor.withOpacity(0.6),
                                      fontWeight: FontWeight.normal,
                                      fontSize: 13,
                                    ),
                                    border: InputBorder.none,
                                    counterText: '',
                                    isDense: true,
                                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                                  ),
                                ),
                              ),
                              Icon(Icons.edit_outlined, size: 16, color: subTextColor),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'IGN & Character ID help teammates find and add you in-game.',
                        style: TextStyle(color: subTextColor, fontSize: 11),
                      ),

                      const SizedBox(height: 14),

                      // Preferred Role Selector
                      Text(
                        'Preferred Role',
                        style: TextStyle(
                          color: primaryTextColor,
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: _esportsRoles.map((roleData) {
                          final roleLabel = roleData['label'] as String;
                          final roleIcon = roleData['icon'] as IconData;
                          final isSelected = _selectedRole == roleLabel;
                          return InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => setState(() => _selectedRole = roleLabel),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: isSelected ? const Color(0xFFFF7A00) : cardColor,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: isSelected ? const Color(0xFFFF7A00) : borderColor,
                                  width: isSelected ? 1.5 : 1,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    roleIcon,
                                    size: 15,
                                    color: isSelected ? Colors.white : const Color(0xFFFF7A00),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    roleLabel,
                                    style: TextStyle(
                                      color: isSelected ? Colors.white : primaryTextColor,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }).toList(),
                      ),

                      const SizedBox(height: 14),

                      // Gender Selector (Male / Female)
                      Text(
                        'Gender',
                        style: TextStyle(
                          color: primaryTextColor,
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: _genderOptions.map((genderData) {
                          final genderLabel = genderData['label'] as String;
                          final genderIcon = genderData['icon'] as IconData;
                          final isSelected =
                              _selectedGender.toLowerCase() == genderLabel.toLowerCase();
                          return Expanded(
                            child: Padding(
                              padding: EdgeInsets.only(
                                right: genderLabel == 'Male' ? 6 : 0,
                                left: genderLabel == 'Female' ? 6 : 0,
                              ),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(10),
                                onTap: () => setState(() => _selectedGender = genderLabel),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 11,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isSelected ? const Color(0xFFFF7A00) : cardColor,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: isSelected ? const Color(0xFFFF7A00) : borderColor,
                                      width: isSelected ? 1.5 : 1,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                        genderIcon,
                                        size: 18,
                                        color: isSelected
                                            ? Colors.white
                                            : const Color(0xFFFF7A00),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        genderLabel,
                                        style: TextStyle(
                                          color: isSelected ? Colors.white : primaryTextColor,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                        ),
                                      ),
                                      if (isSelected) ...[
                                        const SizedBox(width: 6),
                                        const Icon(
                                          Icons.check_circle_rounded,
                                          size: 15,
                                          color: Colors.white,
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),

                      const SizedBox(height: 14),

                      // 4. Date of Birth (Facebook / TikTok style wheel picker)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Date of Birth',
                            style: TextStyle(
                              color: primaryTextColor,
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                          if (_selectedDob != null || _legacyAge != null)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFF7A00).withOpacity(0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                'Age: ${_selectedDob != null ? _calculateAge(_selectedDob!) : _legacyAge}',
                                style: const TextStyle(
                                  color: Color(0xFFFF7A00),
                                  fontWeight: FontWeight.bold,
                                  fontSize: 11,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => _showDateOfBirthPicker(
                          isDark: isDark,
                          cardColor: cardColor,
                          secondaryCard: secondaryCard,
                          borderColor: borderColor,
                          primaryTextColor: primaryTextColor,
                          subTextColor: subTextColor,
                        ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                          decoration: BoxDecoration(
                            color: cardColor,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: borderColor),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.cake_outlined, color: subTextColor, size: 18),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  _selectedDob != null
                                      ? _formatDobDisplay(_selectedDob!)
                                      : (_legacyAge != null
                                          ? 'Age $_legacyAge — Tap to set birthday'
                                          : 'Select your date of birth'),
                                  style: TextStyle(
                                    color: _selectedDob != null
                                        ? primaryTextColor
                                        : subTextColor.withOpacity(0.6),
                                    fontWeight: _selectedDob != null
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                    fontSize: _selectedDob != null ? 14 : 13,
                                  ),
                                ),
                              ),
                              Icon(Icons.keyboard_arrow_down_rounded, color: subTextColor),
                            ],
                          ),
                        ),
                      ),

                      const SizedBox(height: 14),

                      // 5. Bio Section
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Bio (About You)',
                            style: TextStyle(
                              color: primaryTextColor,
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                          ValueListenableBuilder<TextEditingValue>(
                            valueListenable: _bioController,
                            builder: (context, value, _) {
                              return Text(
                                '${value.text.length}/100',
                                style: TextStyle(color: subTextColor, fontSize: 11),
                              );
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      TextFormField(
                        controller: _bioController,
                        maxLength: 100,
                        style: TextStyle(color: primaryTextColor, fontSize: 13),
                        decoration: InputDecoration(
                          hintText: 'Tell other gamers your playstyle or online timings...',
                          hintStyle: TextStyle(color: subTextColor.withOpacity(0.6), fontSize: 12),
                          filled: true,
                          fillColor: cardColor,
                          counterText: '',
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: borderColor),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: const BorderSide(color: Color(0xFFFF7A00)),
                          ),
                        ),
                      ),

                      const SizedBox(height: 14),

                      // 6. Primary Game Selector Dropdown (placed directly above Select Your Rank)
                      Text(
                        'Primary Game',
                        style: TextStyle(
                          color: primaryTextColor,
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                        decoration: BoxDecoration(
                          color: cardColor,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: _selectedGame != null
                                ? const Color(0xFFFF7A00).withOpacity(0.55)
                                : borderColor,
                          ),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: (_selectedGame != null &&
                                    GAME_RANKS.containsKey(_selectedGame))
                                ? _selectedGame
                                : null,
                            hint: Row(
                              children: [
                                const Text('🎮', style: TextStyle(fontSize: 15)),
                                const SizedBox(width: 10),
                                Text(
                                  'Select your primary game',
                                  style: TextStyle(
                                    color: subTextColor.withOpacity(0.75),
                                    fontSize: 13.5,
                                  ),
                                ),
                              ],
                            ),
                            isExpanded: true,
                            dropdownColor: cardColor,
                            icon: Icon(
                              Icons.keyboard_arrow_down_rounded,
                              color: subTextColor,
                            ),
                            selectedItemBuilder: (context) {
                              return GameRanksData.games.map((game) {
                                final emoji = GameRanksData.getEmoji(game);
                                return Row(
                                  children: [
                                    Text(emoji, style: const TextStyle(fontSize: 15)),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        game,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: primaryTextColor,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 14,
                                        ),
                                      ),
                                    ),
                                  ],
                                );
                              }).toList();
                            },
                            items: GameRanksData.games.map((game) {
                              final emoji = GameRanksData.getEmoji(game);
                              final savedRank = GameRanksData.resolveValidRank(
                                game,
                                _gameRanks[game],
                              );
                              return DropdownMenuItem<String>(
                                value: game,
                                child: Row(
                                  children: [
                                    Text(emoji, style: const TextStyle(fontSize: 15)),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        game,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: primaryTextColor,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 14,
                                        ),
                                      ),
                                    ),
                                    if (savedRank != null) ...[
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFFF7A00).withOpacity(0.12),
                                          borderRadius: BorderRadius.circular(12),
                                        ),
                                        child: Text(
                                          savedRank,
                                          style: const TextStyle(
                                            color: Color(0xFFFF7A00),
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            }).toList(),
                            onChanged: (val) {
                              if (val != null) {
                                _onGameSelected(val);
                              }
                            },
                          ),
                        ),
                      ),

                      const SizedBox(height: 18),

                      // 7. Dynamic Game Rank Selector (driven strictly by GAME_RANKS[_selectedGame])
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Select Your Rank',
                            style: TextStyle(
                              color: primaryTextColor,
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                          if (_selectedGame != null)
                            Flexible(
                              child: Container(
                                margin: const EdgeInsets.only(left: 8),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFF7A00).withOpacity(0.12),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: const Color(0xFFFF7A00).withOpacity(0.35),
                                  ),
                                ),
                                child: Text(
                                  _selectedGame!,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Color(0xFFFF7A00),
                                    fontWeight: FontWeight.bold,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),

                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: cardColor,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: borderColor),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: GameRanksData.ranksForGame(_selectedGame)
                                  .map(
                                    (rank) => _buildRankChipItem(
                                      rank,
                                      isDark: isDark,
                                      secondaryCard: secondaryCard,
                                      borderColor: borderColor,
                                      primaryTextColor: primaryTextColor,
                                    ),
                                  )
                                  .toList(),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Icon(
                                  _selectedRank != null
                                      ? Icons.verified_outlined
                                      : Icons.info_outline_rounded,
                                  size: 13,
                                  color: _selectedRank != null
                                      ? const Color(0xFFFF7A00)
                                      : subTextColor,
                                ),
                                const SizedBox(width: 5),
                                Expanded(
                                  child: Text(
                                    _selectedRank != null
                                        ? 'Selected rank for ${_selectedGame ?? ''}: $_selectedRank'
                                        : 'No rank selected yet for ${_selectedGame ?? 'this game'} (saves as Unranked).',
                                    style: TextStyle(
                                      color: subTextColor,
                                      fontSize: 11,
                                      fontWeight: _selectedRank != null
                                          ? FontWeight.w600
                                          : FontWeight.normal,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),

                      if (_gameRanks.entries
                          .where((e) => e.key != _selectedGame)
                          .isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Text(
                          'Saved ranks for your other games',
                          style: TextStyle(
                            color: subTextColor,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: _gameRanks.entries
                              .where((e) => e.key != _selectedGame)
                              .map((entry) {
                            return InkWell(
                              borderRadius: BorderRadius.circular(20),
                              onTap: () => _onGameSelected(entry.key),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  color: secondaryCard,
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(color: borderColor),
                                ),
                                child: Text(
                                  '${GameRanksData.getEmoji(entry.key)} ${entry.key}: ${entry.value}',
                                  style: TextStyle(
                                    color: primaryTextColor,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                      const SizedBox(height: 6),
                      Text(
                        'Select your current in-season tier for squad & tournament matchmaking.',
                        style: TextStyle(color: subTextColor, fontSize: 11),
                      ),

                      // ═════════════════════════════════════════════════════════
                      // NEW: Squad Referral Code Box (Only on New Account Creation)
                      // ═════════════════════════════════════════════════════════
                      if (!widget.isEditing) ...[
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Text(
                              'Squad Referral / Invite Code',
                              style: TextStyle(
                                color: primaryTextColor,
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xFF00C853).withOpacity(0.15),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                '+200 COINS',
                                style: TextStyle(
                                  color: Color(0xFF00C853),
                                  fontWeight: FontWeight.w900,
                                  fontSize: 10,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                          decoration: BoxDecoration(
                            color: cardColor,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: borderColor),
                          ),
                          child: Row(
                            children: [
                              const Text('🎁', style: TextStyle(fontSize: 18)),
                              const SizedBox(width: 10),
                              Expanded(
                                child: TextField(
                                  controller: _referralCodeController,
                                  textCapitalization: TextCapitalization.characters,
                                  style: TextStyle(
                                    color: primaryTextColor,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 13.5,
                                    letterSpacing: 1.2,
                                  ),
                                  decoration: InputDecoration(
                                    hintText: 'Enter referral code (Optional)',
                                    hintStyle: TextStyle(
                                      color: subTextColor.withOpacity(0.6),
                                      fontSize: 12,
                                      letterSpacing: 0,
                                    ),
                                    border: InputBorder.none,
                                    isDense: true,
                                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Have an invite code from a squad friend? Enter it to get +200 free coins!',
                          style: TextStyle(color: subTextColor, fontSize: 11),
                        ),
                      ],

                      const SizedBox(height: 24),

                      // Save Changes Button
                      SizedBox(
                        width: double.infinity,
                        height: 50,
                        child: ElevatedButton(
                          onPressed: _isSaving ? null : _saveGamerId,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFFF7A00),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            elevation: 3,
                          ),
                          child: _isSaving
                              ? const SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                )
                              : Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    const Icon(Icons.check, size: 18, color: Colors.white),
                                    const SizedBox(width: 6),
                                    Text(
                                      widget.isEditing ? 'Save Changes' : 'Join & Save Profile',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w900,
                                        fontSize: 15,
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                      ),

                      const SizedBox(height: 16),

                      // Footer
                      Center(
                        child: Text(
                          'Gamers ID Official',
                          style: TextStyle(
                            color: subTextColor,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),

                      const SizedBox(height: 24),
                    ],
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

  void _onGameSelected(String newGame) {
    final canonical = GameRanksData.resolveCanonicalGame(newGame);
    if (canonical == null || !GAME_RANKS.containsKey(canonical)) return;

    setState(() {
      _hasUserEditedGameOrRank = true;

      // Preserve the previously selected game's valid rank before switching.
      if (_selectedGame != null && _selectedRank != null) {
        final validPrev =
            GameRanksData.resolveValidRank(_selectedGame, _selectedRank);
        if (validPrev != null) {
          _gameRanks[_selectedGame!] = validPrev;
        }
      }

      _selectedGame = canonical;

      // Pre-select the saved rank for the newly selected game if present;
      // otherwise reset to null (or 'Unranked' for 'Other / Unranked') so a
      // stale rank from another game is never kept.
      final savedForNewGame =
          GameRanksData.resolveValidRank(canonical, _gameRanks[canonical]);
      if (savedForNewGame != null) {
        _selectedRank = savedForNewGame;
      } else {
        _selectedRank = canonical == GameRanksData.otherGame
            ? GameRanksData.unrankedLabel
            : null;
      }
      _rankController.text = _selectedRank ?? '';
    });
  }

  void _onRankSelected(String rank) {
    final game = _selectedGame;
    if (game == null) return;
    final validRank = GameRanksData.resolveValidRank(game, rank);
    if (validRank == null) return;

    setState(() {
      _hasUserEditedGameOrRank = true;
      _selectedRank = validRank;
      _rankController.text = validRank;
      _gameRanks[game] = validRank;
    });
  }

  Widget _buildRankChipItem(
    String rank, {
    required bool isDark,
    required Color secondaryCard,
    required Color borderColor,
    required Color primaryTextColor,
  }) {
    final bool isSelected = _selectedRank != null &&
        _selectedRank!.toLowerCase() == rank.toLowerCase();
    return InkWell(
      onTap: () => _onRankSelected(rank),
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFFFF7A00) : secondaryCard,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isSelected ? const Color(0xFFFF7A00) : borderColor,
            width: isSelected ? 1.5 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isSelected
                  ? Icons.check_circle_rounded
                  : Icons.military_tech_outlined,
              size: 14,
              color: isSelected
                  ? Colors.white
                  : (isDark ? const Color(0xFF8B949E) : const Color(0xFF475569)),
            ),
            const SizedBox(width: 5),
            Text(
              rank,
              style: TextStyle(
                color: isSelected ? Colors.white : primaryTextColor,
                fontWeight: FontWeight.bold,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }

  static const List<String> _dobMonths = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  int _calculateAge(DateTime dob) {
    final now = DateTime.now();
    int age = now.year - dob.year;
    if (now.month < dob.month || (now.month == dob.month && now.day < dob.day)) {
      age--;
    }
    return age;
  }

  String _formatDobDisplay(DateTime dob) {
    return '${dob.day} ${_dobMonths[dob.month - 1]} ${dob.year}';
  }

  Future<void> _showDateOfBirthPicker({
    required bool isDark,
    required Color cardColor,
    required Color secondaryCard,
    required Color borderColor,
    required Color primaryTextColor,
    required Color subTextColor,
  }) async {
    FocusScope.of(context).unfocus();
    final now = DateTime.now();
    final int safeMaxDay = (now.month == 2 && now.day == 29) ? 28 : now.day;
    final DateTime minDate = DateTime(now.year - 100, now.month, safeMaxDay);
    final DateTime maxDate = DateTime(now.year - 13, now.month, safeMaxDay);

    DateTime initialDate;
    if (_selectedDob != null) {
      initialDate = DateTime(
        _selectedDob!.year,
        _selectedDob!.month,
        _selectedDob!.day,
      );
    } else if (_legacyAge != null && _legacyAge! >= 13 && _legacyAge! <= 100) {
      initialDate = DateTime(now.year - _legacyAge!, now.month, safeMaxDay);
    } else {
      initialDate = DateTime(now.year - 18, now.month, safeMaxDay);
    }
    if (initialDate.isBefore(minDate)) initialDate = minDate;
    if (initialDate.isAfter(maxDate)) initialDate = maxDate;

    final picked = await showModalBottomSheet<DateTime>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => _DateOfBirthPickerSheet(
        initialDate: initialDate,
        minDate: minDate,
        maxDate: maxDate,
        isDark: isDark,
        cardColor: cardColor,
        secondaryCard: secondaryCard,
        borderColor: borderColor,
        primaryTextColor: primaryTextColor,
        subTextColor: subTextColor,
      ),
    );

    if (picked != null && mounted) {
      setState(() {
        _selectedDob = DateTime(picked.year, picked.month, picked.day);
        _legacyAge = _calculateAge(_selectedDob!);
      });
    }
  }
}

class _DateOfBirthPickerSheet extends StatefulWidget {
  final DateTime initialDate;
  final DateTime minDate;
  final DateTime maxDate;
  final bool isDark;
  final Color cardColor;
  final Color secondaryCard;
  final Color borderColor;
  final Color primaryTextColor;
  final Color subTextColor;

  const _DateOfBirthPickerSheet({
    required this.initialDate,
    required this.minDate,
    required this.maxDate,
    required this.isDark,
    required this.cardColor,
    required this.secondaryCard,
    required this.borderColor,
    required this.primaryTextColor,
    required this.subTextColor,
  });

  @override
  State<_DateOfBirthPickerSheet> createState() => _DateOfBirthPickerSheetState();
}

class _DateOfBirthPickerSheetState extends State<_DateOfBirthPickerSheet> {
  static const List<String> _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  late final ValueNotifier<DateTime> _tempDobNotifier;

  @override
  void initState() {
    super.initState();
    _tempDobNotifier = ValueNotifier<DateTime>(widget.initialDate);
  }

  @override
  void dispose() {
    _tempDobNotifier.dispose();
    super.dispose();
  }

  int _calcAge(DateTime dob) {
    final now = DateTime.now();
    int age = now.year - dob.year;
    if (now.month < dob.month || (now.month == dob.month && now.day < dob.day)) {
      age--;
    }
    return age;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: widget.cardColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: widget.borderColor,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(
                      'Cancel',
                      style: TextStyle(
                        color: widget.subTextColor,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                  ),
                  Text(
                    "What's your birthday?",
                    style: TextStyle(
                      color: widget.primaryTextColor,
                      fontWeight: FontWeight.w900,
                      fontSize: 16,
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(_tempDobNotifier.value),
                    child: const Text(
                      'Done',
                      style: TextStyle(
                        color: Color(0xFFFF7A00),
                        fontWeight: FontWeight.w900,
                        fontSize: 15,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: widget.borderColor),
            const SizedBox(height: 12),
            ValueListenableBuilder<DateTime>(
              valueListenable: _tempDobNotifier,
              builder: (context, dob, _) {
                final age = _calcAge(dob);
                return Column(
                  children: [
                    Container(
                      margin: const EdgeInsets.symmetric(horizontal: 20),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: widget.secondaryCard,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: widget.borderColor),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.cake_outlined,
                                color: Color(0xFFFF7A00),
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${dob.day} ${_months[dob.month - 1]} ${dob.year}',
                                style: TextStyle(
                                  color: widget.primaryTextColor,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                            ],
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFF7A00).withOpacity(0.15),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '$age years old',
                              style: const TextStyle(
                                color: Color(0xFFFF7A00),
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Scroll Day, Month & Year to set your birthday',
                      style: TextStyle(
                        color: widget.subTextColor,
                        fontSize: 11,
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 4),
            SizedBox(
              height: 210,
              child: CupertinoTheme(
                data: CupertinoThemeData(
                  brightness: widget.isDark ? Brightness.dark : Brightness.light,
                  textTheme: CupertinoTextThemeData(
                    dateTimePickerTextStyle: TextStyle(
                      color: widget.primaryTextColor,
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                child: CupertinoDatePicker(
                  mode: CupertinoDatePickerMode.date,
                  dateOrder: DatePickerDateOrder.dmy,
                  initialDateTime: widget.initialDate,
                  minimumDate: widget.minDate,
                  maximumDate: widget.maxDate,
                  backgroundColor: widget.cardColor,
                  onDateTimeChanged: (newDate) {
                    var normalized = DateTime(
                      newDate.year,
                      newDate.month,
                      newDate.day,
                    );
                    if (normalized.isBefore(widget.minDate)) {
                      normalized = widget.minDate;
                    } else if (normalized.isAfter(widget.maxDate)) {
                      normalized = widget.maxDate;
                    }
                    _tempDobNotifier.value = normalized;
                  },
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: SizedBox(
                width: double.infinity,
                height: 48,
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).pop(_tempDobNotifier.value),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFF7A00),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    elevation: 2,
                  ),
                  child: const Text(
                    'Confirm Date of Birth',
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 14.5,
                    ),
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
