import 'package:flutter/material.dart';
import '../services/network_resilience_service.dart';

/// Compact, non-intrusive status banner shown at the top of the app shell
/// whenever requests time out or fail due to slow/unstable internet.
/// Keeps tabs, navigation, and cached screen content completely usable.
class NetworkStatusBanner extends StatelessWidget {
  final VoidCallback? onRetry;

  const NetworkStatusBanner({super.key, this.onRetry});

  @override
  Widget build(BuildContext context) {
    final service = NetworkResilienceService.instance;
    return ValueListenableBuilder<bool>(
      valueListenable: service.isOfflineOrSlowNotifier,
      builder: (context, isOfflineOrSlow, _) {
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeIn,
          child: !isOfflineOrSlow
              ? const SizedBox.shrink()
              : Material(
                  key: const ValueKey('network_status_banner'),
                  color: const Color(0xFF2B2111),
                  child: SafeArea(
                    bottom: false,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: const BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: Color(0x55FFB300),
                            width: 1,
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.wifi_off_rounded,
                            color: Color(0xFFFFCA28),
                            size: 16,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: ValueListenableBuilder<String>(
                              valueListenable: service.statusMessageNotifier,
                              builder: (context, msg, _) => Text(
                                msg,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFFFFECB3),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          InkWell(
                            onTap: () {
                              service.triggerRetryAll();
                              onRetry?.call();
                            },
                            borderRadius: BorderRadius.circular(6),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0x33FFB300),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: const Color(0x88FFB300),
                                ),
                              ),
                              child: const Text(
                                'Retry',
                                style: TextStyle(
                                  color: Color(0xFFFFD54F),
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          InkWell(
                            onTap: service.dismissBanner,
                            borderRadius: BorderRadius.circular(12),
                            child: const Padding(
                              padding: EdgeInsets.all(4),
                              child: Icon(
                                Icons.close_rounded,
                                color: Color(0xBBFFECB3),
                                size: 15,
                              ),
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
