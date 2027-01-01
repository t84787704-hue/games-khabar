// ===============================================================================
// GAMER AUTH SCREEN — With Manual Referral Code Input & Post-Auth Linking
// File: lib/screens/gamer_auth_screen.dart
// ===============================================================================

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../constants/gamer_theme.dart';
import '../services/coin_wallet_service.dart';
import '../services/gamer_auth_service.dart';
import '../services/supabase_service.dart';
import '../services/theme_service.dart';
import 'create_gamer_id_screen.dart';
import 'gamer_main_navigation_screen.dart';
import 'banned_screen.dart';

class GamerAuthScreen extends StatefulWidget {
  const GamerAuthScreen({super.key});

  @override
  State<GamerAuthScreen> createState() => _GamerAuthScreenState();
}

class _GamerAuthScreenState extends State<GamerAuthScreen> {
  bool _isLoading = false;
  String? _errorMessage;
  StreamSubscription<AuthState>? _authSubscription;
  bool _isNavigating = false;

  final TextEditingController _referralController = TextEditingController();
  bool _showReferralField = false;

  @override
  void initState() {
    super.initState();
    _restorePendingReferralCode();
    _authSubscription?.cancel();
    _authSubscription = SupabaseService.client.auth.onAuthStateChange.listen(
      (data) {
        final AuthChangeEvent event = data.event;
        final Session? session = data.session;

        if ((event == AuthChangeEvent.initialSession ||
                event == AuthChangeEvent.signedIn ||
                event == AuthChangeEvent.tokenRefreshed) &&
            session != null) {
          GamerAuthService().authUserNotifier.value = session.user;
          if (!_isNavigating) {
            _handlePostAuth();
          }
        }
      },
      onError: (Object error) {
        debugPrint('[GamerAuthScreen] onAuthStateChange error: $error');
      },
    );

    final Session? existingSession = SupabaseService.client.auth.currentSession;
    if (existingSession != null) {
      GamerAuthService().authUserNotifier.value = existingSession.user;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_isNavigating) {
          _handlePostAuth();
        }
      });
    }
  }

  Future<void> _restorePendingReferralCode() async {
    final pending = await CoinWalletService.getPendingReferralCode();
    if (!mounted || pending.isEmpty) return;
    setState(() {
      _referralController.text = pending;
      _showReferralField = true;
    });
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    _referralController.dispose();
    super.dispose();
  }

  void _showErrorSnackBar(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: Colors.redAccent,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 5),
        action: SnackBarAction(
          label: 'Dismiss',
          textColor: Colors.white,
          onPressed: () => ScaffoldMessenger.of(context).hideCurrentSnackBar(),
        ),
      ),
    );
  }

  void _showErrorDialog(String message) {
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.cardElevated,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            const Icon(Icons.error_outline_rounded, color: Colors.redAccent, size: 26),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Google Sign-In Failed',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 380),
            child: SingleChildScrollView(
              child: SelectableText(
                message,
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 12.5,
                  fontFamily: 'monospace',
                  height: 1.35,
                ),
              ),
            ),
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: message));
              if (!mounted) return;
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(
                  const SnackBar(
                    content: Text('Error diagnostics copied to clipboard'),
                    behavior: SnackBarBehavior.floating,
                    duration: Duration(seconds: 2),
                  ),
                );
            },
            icon: const Icon(Icons.copy_rounded, size: 16),
            label: const Text('Copy'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Future<void> _handlePostAuth() async {
    if (_isNavigating) return;
    _isNavigating = true;

    final authUser = SupabaseService.client.auth.currentUser;
    if (authUser == null) {
      _isNavigating = false;
      if (mounted) setState(() => _isLoading = false);
      return;
    }

    try {
      final typedRefCode = _referralController.text.trim();
      if (typedRefCode.isNotEmpty) {
        await CoinWalletService.savePendingReferralCode(typedRefCode);
      }

      final loadedGamer = await GamerAuthService()
          .refreshCurrentGamer()
          .timeout(const Duration(seconds: 7), onTimeout: () => GamerAuthService().currentGamer);

      if (!mounted) return;

      if (loadedGamer != null && loadedGamer.isBanned) {
        final reason = loadedGamer.bannedReason?.isNotEmpty == true
            ? loadedGamer.bannedReason!
            : 'account_suspended'.tr();
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => BannedScreen(reason: reason)),
          (route) => false,
        );
        return;
      }

      if (loadedGamer != null && loadedGamer.username.trim().isNotEmpty) {
        // Existing user signing in with a typed/pending referral code: apply & credit now.
        // (For brand-new users without a profile yet, keep the pending code saved
        // so CreateGamerIdScreen pre-fills and applies it right after profile creation.)
        final String codeToClaim = typedRefCode.isNotEmpty
            ? typedRefCode
            : await CoinWalletService.getPendingReferralCode();
        if (codeToClaim.isNotEmpty) {
          try {
            final refResult = await CoinWalletService()
                .claimReferralBonusWithResult(
                  userId: authUser.id,
                  explicitCode: codeToClaim,
                  newUserName: loadedGamer.displayName.trim().isNotEmpty
                      ? loadedGamer.displayName.trim()
                      : loadedGamer.username.trim(),
                  allowClearPendingOnFailure: true,
                  requireCompletedProfile: false,
                )
                .timeout(
                  const Duration(seconds: 10),
                  onTimeout: () => const ReferralClaimResult(
                    ok: false,
                    status: 'timeout',
                    coinsAwarded: 0,
                    balanceAfter: null,
                    message: 'Referral claim timed out. Please retry from Earn Coins.',
                  ),
                );
            debugPrint(
              '[GamerAuthScreen] Referral RPC result -> ${refResult.formatSummary()}',
            );
            if (mounted && refResult.ok) {
              ScaffoldMessenger.of(context)
                ..hideCurrentSnackBar()
                ..showSnackBar(
                  SnackBar(
                    content: Text(refResult.friendlyMessage),
                    backgroundColor: const Color(0xFF00C853),
                    behavior: SnackBarBehavior.floating,
                    duration: const Duration(seconds: 4),
                  ),
                );
            }
          } catch (refError, st) {
            debugPrint('[GamerAuthScreen] Referral Link Error: $refError\n$st');
          }
        }
        if (!mounted) return;
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const GamerMainNavigationScreen()),
          (route) => false,
        );
        return;
      }

      // If network error prevented verifying whether profile exists, stay on Auth Screen with error instead of forcing CreateGamerIdScreen
      if (GamerAuthService().profileLoadErrorNotifier.value && loadedGamer == null) {
        _isNavigating = false;
        _showErrorSnackBar('Unable to verify your profile. Please check your internet and try again.');
        return;
      }

      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const CreateGamerIdScreen()),
        (route) => false,
      );
    } catch (e) {
      debugPrint('[GamerAuthScreen] Post auth check error: $e');
      if (!mounted) return;
      _isNavigating = false;
      _showErrorSnackBar('Could not load profile: $e');
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _signInWithGoogle() async {
    if (_isLoading) return;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      // Persist any entered referral code BEFORE launching Google Sign-In / OAuth
      // so it survives browser redirects and GamerAppRoot screen transitions.
      await CoinWalletService.savePendingReferralCode(_referralController.text.trim());

      final bool signedInOrLaunched = await GamerAuthService().signInWithGoogle().timeout(
        const Duration(seconds: 90),
        onTimeout: () => throw TimeoutException('Sign in request timed out. Please check your internet connection.'),
      );
      if (!mounted) return;

      if (!signedInOrLaunched && SupabaseService.client.auth.currentUser == null) {
        // User cancelled account chooser or closed prompt cleanly
        debugPrint('[GamerAuthScreen] Google Sign-In was cancelled or not completed.');
        setState(() => _isLoading = false);
        return;
      }

      if (SupabaseService.client.auth.currentUser != null) {
        await _handlePostAuth().timeout(
          const Duration(seconds: 10),
          onTimeout: () {
            _isNavigating = false;
            throw TimeoutException('Profile sync timed out. Please try signing in again.');
          },
        );
      } else {
        // External browser was launched; reset loading so user is not stuck on spinner if they switch back
        setState(() => _isLoading = false);
      }
    } on PlatformException catch (pe, st) {
      final String codeLower = pe.code.toLowerCase();
      final String msgLower = (pe.message ?? '').toLowerCase();
      if (codeLower == 'sign_in_canceled' ||
          codeLower == 'canceled' ||
          msgLower.contains('12501') ||
          msgLower.contains('canceled') ||
          msgLower.contains('cancelled')) {
        if (mounted) setState(() => _isLoading = false);
        return;
      }

      final GamerAuthService authService = GamerAuthService();
      final String errorText =
          authService.lastGoogleSignInDebugReport ??
          authService.buildPlatformExceptionReport(pe);
      debugPrint('[GamerAuthScreen] $errorText');
      debugPrintStack(
        stackTrace: st,
        label: '[GamerAuthScreen] PlatformException stack',
      );
      if (!mounted) return;

      setState(() {
        _errorMessage = errorText;
        _isLoading = false;
      });
      _showErrorDialog(errorText);
    } on TimeoutException catch (te, st) {
      final String errorText =
          GamerAuthService().lastGoogleSignInDebugReport ??
          'TimeoutException\nmessage: ${te.message ?? 'Authentication timed out.'}\nserverClientId: ${GamerAuthService().lastUsedServerClientId}';
      debugPrint('[GamerAuthScreen] $errorText');
      debugPrintStack(
        stackTrace: st,
        label: '[GamerAuthScreen] TimeoutException stack',
      );
      if (!mounted) return;
      setState(() {
        _errorMessage = errorText;
        _isLoading = false;
      });
      _showErrorDialog(errorText);
    } on AuthException catch (ae, st) {
      final String errorText =
          GamerAuthService().lastGoogleSignInDebugReport ??
          'Supabase AuthException\nstatusCode: ${ae.statusCode ?? 'null'}\ncode: ${ae.code ?? 'null'}\nmessage: ${ae.message}\nserverClientId: ${GamerAuthService().lastUsedServerClientId}';
      debugPrint('[GamerAuthScreen] $errorText');
      debugPrintStack(
        stackTrace: st,
        label: '[GamerAuthScreen] AuthException stack',
      );
      if (!mounted) return;
      setState(() {
        _errorMessage = errorText;
        _isLoading = false;
      });
      _showErrorDialog(errorText);
    } catch (e, st) {
      final String errorText =
          GamerAuthService().lastGoogleSignInDebugReport ??
          'Unexpected Error\nerror: $e\nserverClientId: ${GamerAuthService().lastUsedServerClientId}';
      debugPrint('[GamerAuthScreen] $errorText');
      debugPrintStack(
        stackTrace: st,
        label: '[GamerAuthScreen] Unexpected Google Sign-In stack',
      );
      if (!mounted) return;
      setState(() {
        _errorMessage = errorText;
        _isLoading = false;
      });
      _showErrorDialog(errorText);
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, themeMode, __) {
        final isDayMode = themeMode == ThemeMode.light;

        return Scaffold(
          backgroundColor: ThemeService.bg,
          body: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 88,
                      height: 88,
                      decoration: BoxDecoration(
                        gradient: GamerTheme.blueOrangeGradient,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: GamerTheme.accentBlue.withOpacity(0.35),
                            blurRadius: 24,
                            spreadRadius: 4,
                          ),
                        ],
                      ),
                      child: const Center(
                        child: Icon(
                          Icons.sports_esports_rounded,
                          color: Colors.white,
                          size: 48,
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),

                    ShaderMask(
                      shaderCallback: (bounds) => GamerTheme.blueOrangeGradient.createShader(bounds),
                      child: const Text(
                        'GAMERS ID',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 34,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 2.0,
                        ),
                      ),
                    ),
                    const SizedBox(height: 32),

                    if (_errorMessage != null) ...[
                      InkWell(
                        onTap: () => _showErrorDialog(_errorMessage!),
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          decoration: BoxDecoration(
                            color: GamerTheme.redAccent.withOpacity(0.18),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: GamerTheme.redAccent.withOpacity(0.6), width: 1.2),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Padding(
                                padding: EdgeInsets.only(top: 2),
                                child: Icon(Icons.error_outline_rounded, color: GamerTheme.redAccent, size: 20),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _errorMessage!,
                                      maxLines: 6,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: GamerTheme.redAccent,
                                        fontSize: 12,
                                        fontFamily: 'monospace',
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Tap to view / copy full error details',
                                      style: TextStyle(
                                        color: ThemeService.textSecondary,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              InkWell(
                                onTap: () => setState(() => _errorMessage = null),
                                child: Padding(
                                  padding: const EdgeInsets.all(4),
                                  child: Icon(Icons.close_rounded, color: ThemeService.textSecondary, size: 18),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),
                    ],

                    // CONTINUE WITH GOOGLE BUTTON
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: ElevatedButton(
                        onPressed: _isLoading ? null : _signInWithGoogle,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: isDayMode ? Colors.white : const Color(0xFF161A22),
                          foregroundColor: isDayMode ? Colors.black87 : Colors.white,
                          elevation: isDayMode ? 2 : 0,
                          side: BorderSide(
                            color: isDayMode ? const Color(0xFFE2E8F0) : ThemeService.border,
                            width: 1.2,
                          ),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        ),
                        child: _isLoading
                            ? SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: isDayMode ? Colors.black87 : Colors.white,
                                ),
                              )
                            : Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Image.network(
                                    'https://www.gstatic.com/images/branding/product/2x/googleg_48dp.png',
                                    width: 22,
                                    height: 22,
                                    errorBuilder: (_, __, ___) => const Text(
                                      'G',
                                      style: TextStyle(
                                        color: Color(0xFF4285F4),
                                        fontWeight: FontWeight.w900,
                                        fontSize: 18,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Text(
                                    'continue_with_google'.tr(),
                                    style: TextStyle(
                                      color: isDayMode ? Colors.black87 : Colors.white,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 15,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ),
                    const SizedBox(height: 20),

                    // REFERRAL CODE INPUT
                    if (!_showReferralField) ...[
                      TextButton.icon(
                        onPressed: () => setState(() => _showReferralField = true),
                        icon: const Icon(Icons.card_giftcard_rounded, color: Color(0xFF00FF88), size: 16),
                        label: const Text(
                          'Have a Referral Code?',
                          style: TextStyle(color: Color(0xFF00FF88), fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                      ),
                    ] else ...[
                      Container(
                        decoration: BoxDecoration(
                          color: ThemeService.card,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFF00FF88).withOpacity(0.5)),
                        ),
                        child: TextField(
                          controller: _referralController,
                          onChanged: (val) {
                            unawaited(CoinWalletService.savePendingReferralCode(val));
                          },
                          style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
                          decoration: InputDecoration(
                            hintText: 'Enter Referral Code (e.g. GK... or @username)',
                            hintStyle: TextStyle(color: ThemeService.textSecondary.withOpacity(0.6), fontSize: 12),
                            labelText: 'Referral Code (Optional)',
                            labelStyle: const TextStyle(color: Color(0xFF00FF88), fontSize: 12),
                            prefixIcon: const Icon(Icons.card_giftcard_rounded, color: Color(0xFF00FF88), size: 18),
                            suffixIcon: IconButton(
                              icon: Icon(Icons.clear, color: ThemeService.textSecondary, size: 16),
                              onPressed: () {
                                _referralController.clear();
                                unawaited(CoinWalletService.clearPendingReferralCode());
                                setState(() => _showReferralField = false);
                              },
                            ),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            border: InputBorder.none,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),

                    Text(
                      'google_sync_notice'.tr(),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: ThemeService.textSecondary,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
