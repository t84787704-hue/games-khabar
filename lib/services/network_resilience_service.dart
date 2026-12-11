import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Centralized network resilience helper providing timeouts, exponential
/// backoff retries for transient network errors, and a non-intrusive
/// offline/slow-connection status signal that screens can listen to.
class NetworkResilienceService {
  NetworkResilienceService._();
  static final NetworkResilienceService instance = NetworkResilienceService._();

  /// True when recent network operations timed out or hit a connectivity error.
  final ValueNotifier<bool> isOfflineOrSlowNotifier = ValueNotifier<bool>(false);

  /// User-facing short banner message when connection is slow or unstable.
  final ValueNotifier<String> statusMessageNotifier = ValueNotifier<String>(
    'Slow or unstable connection. Showing saved data.',
  );

  /// Incremented whenever the user taps "Retry" on the status banner so active
  /// screens can trigger a background refresh without blanking out UI.
  final ValueNotifier<int> retryAllNotifier = ValueNotifier<int>(0);

  DateTime? _bannerDismissedUntil;
  int _consecutiveTransientFailures = 0;

  /// Returns true when [error] looks like a transient connectivity/timeout/5xx
  /// failure rather than a permanent validation or permission error.
  static bool isTransientNetworkError(Object error) {
    if (error is TimeoutException || error is SocketException) {
      return true;
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('socketexception') ||
        msg.contains('timeoutexception') ||
        msg.contains('timed out') ||
        msg.contains('timeout') ||
        msg.contains('failed host lookup') ||
        msg.contains('network is unreachable') ||
        msg.contains('connection closed') ||
        msg.contains('connection reset') ||
        msg.contains('connection refused') ||
        msg.contains('connection terminated') ||
        msg.contains('handshakeexception') ||
        msg.contains('clientexception') ||
        msg.contains('xmlhttprequest') ||
        msg.contains('no address associated') ||
        msg.contains('software caused connection abort') ||
        msg.contains('502') ||
        msg.contains('503') ||
        msg.contains('504') ||
        msg.contains('gateway') ||
        msg.contains('temporarily unavailable');
  }

  /// Runs [action] with a per-attempt [timeout] and automatic exponential
  /// backoff retries on transient network errors.
  Future<T> runWithRetry<T>(
    Future<T> Function() action, {
    Duration timeout = const Duration(seconds: 10),
    int maxAttempts = 3,
    Duration initialDelay = const Duration(milliseconds: 500),
    bool updateBannerState = true,
  }) async {
    Object? lastError;
    StackTrace? lastStack;

    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        final result = await action().timeout(timeout);
        if (updateBannerState) {
          reportSuccess();
        }
        return result;
      } catch (e, st) {
        lastError = e;
        lastStack = st;
        final isTransient = isTransientNetworkError(e);
        if (!isTransient || attempt >= maxAttempts) {
          if (isTransient && updateBannerState) {
            reportTransientFailure(e);
          }
          Error.throwWithStackTrace(e, st);
        }
        // Exponential backoff: 500ms -> 1200ms -> 2500ms (capped)
        final delayMs = (initialDelay.inMilliseconds * (1 << (attempt - 1)))
            .clamp(300, 3500);
        await Future.delayed(Duration(milliseconds: delayMs));
      }
    }

    // Should be unreachable, but keeps static analyzer satisfied.
    if (lastError != null && lastStack != null) {
      Error.throwWithStackTrace(lastError, lastStack);
    }
    throw TimeoutException('Network request failed after retries.');
  }

  void reportSuccess() {
    _consecutiveTransientFailures = 0;
    if (isOfflineOrSlowNotifier.value) {
      isOfflineOrSlowNotifier.value = false;
    }
  }

  void reportTransientFailure([Object? error]) {
    _consecutiveTransientFailures++;
    final now = DateTime.now();
    if (_bannerDismissedUntil != null && now.isBefore(_bannerDismissedUntil!)) {
      return;
    }
    final isTimeout = error is TimeoutException ||
        (error?.toString().toLowerCase().contains('timeout') ?? false);
    statusMessageNotifier.value = isTimeout
        ? 'Connection is slow. Showing saved data while retrying.'
        : 'Unstable internet connection. Showing saved data.';
    if (!isOfflineOrSlowNotifier.value) {
      isOfflineOrSlowNotifier.value = true;
    }
  }

  void dismissBanner() {
    _bannerDismissedUntil = DateTime.now().add(const Duration(seconds: 45));
    isOfflineOrSlowNotifier.value = false;
  }

  void triggerRetryAll() {
    _bannerDismissedUntil = null;
    retryAllNotifier.value = retryAllNotifier.value + 1;
  }

  int get consecutiveTransientFailures => _consecutiveTransientFailures;
}
