// ===============================================================================
// PAYMENT RECEIPT FULL-SCREEN PREVIEW MODAL
// File: lib/widgets/payout_receipt_preview_dialog.dart
//
// Zoomable full-screen payment receipt viewer shared by:
// - Winners (from Tournament Payout Banner & Payout Status/Details sheet)
// - Admins (from Admin Payout Requests Queue cards & update dialog)
// ===============================================================================

import 'dart:typed_data';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../services/tournament_payout_service.dart';

class PayoutReceiptPreviewDialog extends StatelessWidget {
  final String? imageUrl;
  final Uint8List? localBytes;
  final String title;
  final String? subtitle;
  final String? referenceNote;
  final DateTime? paidAt;
  final int? amountPkr;
  final bool showAmountChip;
  final String? methodLabel;

  const PayoutReceiptPreviewDialog({
    super.key,
    this.imageUrl,
    this.localBytes,
    this.title = 'Payment Receipt',
    this.subtitle,
    this.referenceNote,
    this.paidAt,
    this.amountPkr,
    this.showAmountChip = false,
    this.methodLabel,
  });

  static Future<void> show(
    BuildContext context, {
    String? imageUrl,
    Uint8List? localBytes,
    String title = 'Payment Receipt',
    String? subtitle,
    String? referenceNote,
    DateTime? paidAt,
    int? amountPkr,
    bool showAmountChip = false,
    String? methodLabel,
  }) {
    final bool hasValidUrl = TournamentPayoutService.isValidReceiptUrl(imageUrl);
    final bool hasBytes = localBytes != null && localBytes.isNotEmpty;
    if (!hasValidUrl && !hasBytes) {
      return Future.value();
    }
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black.withOpacity(0.92),
      builder: (_) => PayoutReceiptPreviewDialog(
        imageUrl: hasValidUrl ? imageUrl!.trim() : null,
        localBytes: hasBytes ? localBytes : null,
        title: title,
        subtitle: subtitle,
        referenceNote: referenceNote,
        paidAt: paidAt,
        amountPkr: amountPkr,
        showAmountChip: showAmountChip,
        methodLabel: methodLabel,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cleanNote = (referenceNote ?? '').trim();
    final cleanMethod = (methodLabel ?? '').trim();
    final hasAmount = showAmountChip && (amountPkr ?? 0) > 0;

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 520),
        decoration: BoxDecoration(
          color: const Color(0xFF0F1420),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: const Color(0xFF10B981).withOpacity(0.5),
            width: 1.2,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header (in-app viewer only; no external Chrome/URL link buttons)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 8, 10),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      color: const Color(0xFF10B981).withOpacity(0.18),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: const Icon(
                      Icons.receipt_long_rounded,
                      color: Color(0xFF10B981),
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        if ((subtitle ?? '').trim().isNotEmpty)
                          Text(
                            subtitle!.trim(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFF94A3B8),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(
                      Icons.close_rounded,
                      color: Colors.white70,
                      size: 22,
                    ),
                  ),
                ],
              ),
            ),

            // Zoomable Receipt Image (clean, no overlays on top of the image)
            Flexible(
              child: Container(
                width: double.infinity,
                constraints: const BoxConstraints(minHeight: 220, maxHeight: 440),
                color: Colors.black,
                child: InteractiveViewer(
                  minScale: 1.0,
                  maxScale: 4.5,
                  child: Center(
                    child: localBytes != null
                        ? Image.memory(
                            localBytes!,
                            fit: BoxFit.contain,
                          )
                        : CachedNetworkImage(
                            imageUrl: imageUrl!,
                            fit: BoxFit.contain,
                            placeholder: (_, __) => const Padding(
                              padding: EdgeInsets.all(40),
                              child: CircularProgressIndicator(
                                color: Color(0xFF10B981),
                                strokeWidth: 2.4,
                              ),
                            ),
                            errorWidget: (_, __, ___) => const Padding(
                              padding: EdgeInsets.all(28),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.broken_image_outlined,
                                    color: Color(0xFFFF4655),
                                    size: 38,
                                  ),
                                  SizedBox(height: 8),
                                  Text(
                                    'Could not load receipt image. Please try again shortly.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                  ),
                ),
              ),
            ),

            // Footer Metadata & Confirmation Note (strictly below the image)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF10B981).withOpacity(0.16),
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: const Color(0xFF10B981).withOpacity(0.5),
                      ),
                    ),
                    child: const Row(
                      children: [
                        Icon(
                          Icons.verified_rounded,
                          color: Color(0xFF10B981),
                          size: 18,
                        ),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Your reward has been sent from Gamers ID.',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 9),
                  const Row(
                    children: [
                      Icon(
                        Icons.pinch_rounded,
                        color: Color(0xFF94A3B8),
                        size: 13,
                      ),
                      SizedBox(width: 5),
                      Text(
                        'Pinch or drag to zoom receipt',
                        style: TextStyle(
                          color: Color(0xFF94A3B8),
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  if (hasAmount || cleanMethod.isNotEmpty || paidAt != null) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (hasAmount)
                          _infoChip(
                            '${NumberFormat('#,###').format(amountPkr!)} PKR',
                            const Color(0xFF10B981),
                          ),
                        if (cleanMethod.isNotEmpty)
                          _infoChip(cleanMethod, const Color(0xFF38BDF8)),
                        if (paidAt != null)
                          _infoChip(
                            DateFormat('dd MMM yyyy, hh:mm a')
                                .format(paidAt!.toLocal()),
                            const Color(0xFFF59E0B),
                          ),
                      ],
                    ),
                  ],
                  if (cleanNote.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF10B981).withOpacity(0.12),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: const Color(0xFF10B981).withOpacity(0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              'TID / Ref Note: $cleanNote',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Copy Reference Note',
                            onPressed: () {
                              Clipboard.setData(ClipboardData(text: cleanNote));
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Reference note copied ✅'),
                                  duration: Duration(seconds: 2),
                                ),
                              );
                            },
                            icon: const Icon(
                              Icons.copy_rounded,
                              color: Color(0xFF10B981),
                              size: 16,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoChip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.16),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.45)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}
