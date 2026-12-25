import 'package:flutter/material.dart';
import '../services/theme_service.dart';

/// Standardized Win Proof guidelines & structured rejection reasons
/// shared across user upload screens and Admin / Tournament Host review flows.
class WinProofStandards {
  WinProofStandards._();

  /// Exact preset rejection reasons required for Admin / Host proof review.
  static const List<String> rejectionReasons = <String>[
    'Cropped / Unclear Screenshot',
    'Wrong Match / Mismatched Names',
    'Duplicate / Already Used Proof',
    'Missing Final Score / Rank',
    'Edited or Altered Image',
  ];

  static bool isValidPresetReason(String? value) {
    if (value == null) return false;
    final clean = value.trim();
    return rejectionReasons.contains(clean);
  }

  static bool isSoloFormat(String? format) {
    final lower = (format ?? '').trim().toLowerCase();
    return lower == 'solo' ||
        lower.contains('solo') ||
        lower.contains('battle royale') ||
        lower.contains('br');
  }

  static bool isOneVsOneDuelFormat(String? format) {
    final lower = (format ?? '').trim().toLowerCase();
    return lower.contains('1vs1') ||
        lower.contains('1v1') ||
        lower.contains('duel');
  }
}

/// Compact, readable Win Proof upload checklist placed directly above the
/// screenshot upload / submit button. Matches the app's English + Urdu style.
class WinProofGuidelinesCard extends StatelessWidget {
  final String? matchFormat;
  final bool compact;

  const WinProofGuidelinesCard({
    super.key,
    this.matchFormat,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final bool isDark = ThemeService.isDarkMode;
    final bool isSolo = WinProofStandards.isSoloFormat(matchFormat);
    final bool isDuel = WinProofStandards.isOneVsOneDuelFormat(matchFormat);

    final Color accentColor =
        isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7);
    final Color surfaceColor = isDark
        ? const Color(0xFF0E1726)
        : const Color(0xFFF0F9FF);
    final Color borderColor = isDark
        ? const Color(0xFF38BDF8).withOpacity(0.32)
        : const Color(0xFF0284C7).withOpacity(0.28);
    final Color titleColor =
        isDark ? const Color(0xFFE0F2FE) : const Color(0xFF0C4A6E);
    final Color textColor =
        isDark ? const Color(0xFFCBD5E1) : const Color(0xFF1E293B);
    final Color urduColor =
        isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569);

    final String formatHighlightText = isDuel
        ? '1vs1 Duel: Show the full final round score & winner screen clearly.'
        : isSolo
            ? 'Solo (Battle Royale): Show final Rank + Kills clearly on screen.'
            : 'Format Note: Show Rank + Kills for Solo (Battle Royale), and Final Round Score for 1vs1 Duel.';

    final String formatHighlightUrdu = isDuel
        ? '1vs1 ڈوئل: فائنل راؤنڈ اسکور اور فاتح کا نام واضح دکھائیں۔'
        : isSolo
            ? 'سولو (بیٹل رائل): فائنل رینک اور کِلز واضح دکھائیں۔'
            : 'سولو میں رینک + کِلز اور 1vs1 ڈوئل میں فائنل راؤنڈ اسکور واضح ہو۔';

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(compact ? 10 : 12),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.fact_check_rounded,
                size: 16,
                color: accentColor,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Win Proof Guidelines • اسکرین شاٹ شرائط',
                  style: TextStyle(
                    color: titleColor,
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _buildGuidelineItem(
            icon: Icons.fullscreen_rounded,
            accentColor: accentColor,
            textColor: textColor,
            urduColor: urduColor,
            en: 'Full, uncropped final scoreboard or result screen with clear names and score/rank.',
            ur: 'مکمل اور بغیر کٹا ہوا فائنل اسکور بورڈ جس میں نام اور اسکور/رینک صاف نظر آئیں۔',
          ),
          const SizedBox(height: 6),
          _buildGuidelineItem(
            icon: Icons.no_photography_outlined,
            accentColor: const Color(0xFFFF4655),
            textColor: textColor,
            urduColor: urduColor,
            en: 'No stickers, arrows, filters, edits, or reused/duplicate proofs.',
            ur: 'اسٹیکرز، تیر، فلٹرز، ایڈیٹنگ یا پرانا/ڈپلیکیٹ پروف منع ہے۔',
          ),
          const SizedBox(height: 6),
          _buildGuidelineItem(
            icon: Icons.scoreboard_outlined,
            accentColor: const Color(0xFFFF8A00),
            textColor: textColor,
            urduColor: urduColor,
            en: formatHighlightText,
            ur: formatHighlightUrdu,
            emphasize: isSolo || isDuel,
          ),
          const SizedBox(height: 6),
          _buildGuidelineItem(
            icon: Icons.shield_outlined,
            accentColor: const Color(0xFF00B865),
            textColor: textColor,
            urduColor: urduColor,
            en: 'Submit within the match deadline; duplicate proofs are auto-blocked by proof_history.',
            ur: 'میچ کی مقررہ مدت میں اپ لوڈ کریں؛ ڈپلیکیٹ پروف خود بخود بلاک ہو جاتا ہے۔',
          ),
        ],
      ),
    );
  }

  Widget _buildGuidelineItem({
    required IconData icon,
    required Color accentColor,
    required Color textColor,
    required Color urduColor,
    required String en,
    required String ur,
    bool emphasize = false,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1.5),
          child: Icon(icon, size: 14, color: accentColor),
        ),
        const SizedBox(width: 7),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                en,
                style: TextStyle(
                  color: textColor,
                  fontSize: 11.2,
                  fontWeight: emphasize ? FontWeight.w700 : FontWeight.w600,
                  height: 1.3,
                ),
              ),
              const SizedBox(height: 1.5),
              Text(
                ur,
                textDirection: TextDirection.rtl,
                style: TextStyle(
                  color: urduColor,
                  fontSize: 10.6,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Reusable preset dropdown selector for structured Win Proof rejection reasons.
class WinProofReasonDropdown extends StatelessWidget {
  final String? selectedReason;
  final ValueChanged<String?> onChanged;
  final bool darkSurface;
  final String? errorText;

  const WinProofReasonDropdown({
    super.key,
    required this.selectedReason,
    required this.onChanged,
    this.darkSurface = false,
    this.errorText,
  });

  @override
  Widget build(BuildContext context) {
    final bool isDark = darkSurface || ThemeService.isDarkMode;
    final Color fillColor =
        isDark ? const Color(0xFF0A0E17) : ThemeService.cardSecondary;
    final Color borderColor =
        isDark ? Colors.white24 : ThemeService.border;
    final Color textColor =
        isDark ? Colors.white : ThemeService.textPrimary;
    final Color hintColor =
        isDark ? Colors.white54 : ThemeService.textSecondary;
    final Color dropdownBg =
        isDark ? const Color(0xFF161A22) : ThemeService.card;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        DropdownButtonFormField<String>(
          value: WinProofStandards.isValidPresetReason(selectedReason)
              ? selectedReason
              : null,
          isExpanded: true,
          dropdownColor: dropdownBg,
          iconEnabledColor: const Color(0xFFFF4655),
          style: TextStyle(
            color: textColor,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
          ),
          hint: Text(
            'Select a rejection reason (required)',
            style: TextStyle(color: hintColor, fontSize: 12),
          ),
          decoration: InputDecoration(
            filled: true,
            fillColor: fillColor,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(
                color: errorText != null
                    ? const Color(0xFFFF4655)
                    : borderColor,
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(
                color: Color(0xFFFF4655),
                width: 1.4,
              ),
            ),
            errorText: errorText,
            errorStyle: const TextStyle(
              color: Color(0xFFFF4655),
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
          items: WinProofStandards.rejectionReasons
              .map(
                (reason) => DropdownMenuItem<String>(
                  value: reason,
                  child: Text(
                    reason,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: textColor,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              )
              .toList(),
          onChanged: onChanged,
        ),
      ],
    );
  }
}

/// Modal dialog requiring Admin or Tournament Host to select one of the
/// standardized preset rejection reasons before confirming rejection.
class WinProofRejectDialog {
  WinProofRejectDialog._();

  static Future<String?> show(
    BuildContext context, {
    String title = 'Reject Win Proof',
    String subtitle =
        'Select the exact reason below so the player knows why their proof was rejected.',
  }) async {
    String? selectedReason;
    String? validationError;

    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) {
          final bool canConfirm =
              WinProofStandards.isValidPresetReason(selectedReason);
          return AlertDialog(
            backgroundColor: ThemeService.card,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: ThemeService.border),
            ),
            title: Row(
              children: [
                const Icon(
                  Icons.gpp_bad_rounded,
                  color: Color(0xFFFF4655),
                  size: 22,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                    ),
                  ),
                ),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  subtitle,
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 12,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Rejection Reason *',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 6),
                WinProofReasonDropdown(
                  selectedReason: selectedReason,
                  errorText: validationError,
                  onChanged: (val) {
                    setDialogState(() {
                      selectedReason = val;
                      validationError = null;
                    });
                  },
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx, null),
                child: Text(
                  'Cancel',
                  style: TextStyle(color: ThemeService.textSecondary),
                ),
              ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: canConfirm
                      ? const Color(0xFFFF4655)
                      : Colors.grey.withOpacity(0.45),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () {
                  if (!canConfirm) {
                    setDialogState(() {
                      validationError =
                          'Please select a rejection reason before confirming.';
                    });
                    return;
                  }
                  Navigator.pop(dialogCtx, selectedReason!.trim());
                },
                icon: const Icon(Icons.close_rounded, size: 16),
                label: const Text(
                  'Confirm Reject',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
