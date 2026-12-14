// ===============================================================================
// LOCAL TIME UTILS — Automatic Device / Country Timezone Normalization
// Parses UTC / bare Postgres timestamps into the user's local device timezone
// and formats accurate minute-by-minute relative timestamps.
// ===============================================================================

import 'package:intl/intl.dart';

class LocalTimeUtils {
  LocalTimeUtils._();

  static final RegExp _hasTimezoneSuffix = RegExp(
    r'(?:Z|[+-]\d{2}(?::?\d{2})?)$',
    caseSensitive: false,
  );
  static final RegExp _isoLikeDateTime = RegExp(
    r'^\d{4}-\d{2}-\d{2}[T\s]\d{2}:\d{2}',
  );

  /// Parses any backend timestamp (ISO-8601 with or without timezone offset,
  /// `DateTime`, epoch milliseconds/seconds, or `.toDate()`) and converts it
  /// into the user's current local device/country timezone.
  ///
  /// Bare PostgreSQL `timestamp without time zone` strings (stored in UTC with
  /// no `Z` or `+00:00` suffix) are treated as UTC before calling `.toLocal()`
  /// so users in any timezone see the exact right local hour and minute.
  static DateTime? tryParseLocal(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw.toLocal();
    if (raw is int) {
      if (raw <= 0) return null;
      // Handle both epoch seconds (10 digits) and epoch milliseconds (13 digits)
      final int ms = raw < 100000000000 ? raw * 1000 : raw;
      return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toLocal();
    }
    if (raw is String) {
      final String trimmed = raw.trim();
      if (trimmed.isEmpty || trimmed.toLowerCase() == 'null') return null;

      final int? numericEpoch = int.tryParse(trimmed);
      if (numericEpoch != null && numericEpoch > 0) {
        final int ms =
            numericEpoch < 100000000000 ? numericEpoch * 1000 : numericEpoch;
        return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toLocal();
      }

      String normalized = trimmed;
      if (_isoLikeDateTime.hasMatch(normalized)) {
        if (normalized.contains(' ') && !normalized.contains('T')) {
          normalized = normalized.replaceFirst(' ', 'T');
        }
        if (!_hasTimezoneSuffix.hasMatch(normalized)) {
          normalized = '${normalized}Z';
        }
      }

      final DateTime? parsed = DateTime.tryParse(normalized);
      if (parsed != null) {
        return parsed.toLocal();
      }

      final DateTime? fallback = DateTime.tryParse(trimmed);
      return fallback?.toLocal();
    }

    try {
      final dynamic converted = (raw as dynamic).toDate();
      if (converted is DateTime) return converted.toLocal();
    } catch (_) {}

    return null;
  }

  /// Parses [raw] into the user's local timezone, falling back to `DateTime.now()`.
  static DateTime parseLocalOrNow(dynamic raw) {
    return tryParseLocal(raw) ?? DateTime.now();
  }

  /// Formats [dt] in the user's local timezone using the given [pattern].
  static String formatLocal(DateTime dt, String pattern) {
    return DateFormat(pattern).format(dt.toLocal());
  }

  /// Formats a relative timestamp cleanly minute-by-minute:
  /// - `< 60s`: `'just now'`
  /// - `1m..59m`: `'1m ago'`, `'2m ago'`, ..., `'59m ago'`
  /// - `1h..23h`: `'1h ago'`, ..., `'23h ago'`
  /// - `1d..6d`: `'1d ago'`, ..., `'6d ago'`
  /// - `>= 7d`: `'dd MMM'` in the user's local timezone
  static String formatTimeAgo(DateTime dt, {DateTime? now}) {
    final DateTime localNow = (now ?? DateTime.now()).toLocal();
    final DateTime localDt = dt.toLocal();
    final Duration diff = localNow.difference(localDt);

    if (diff.isNegative || diff.inSeconds < 60) {
      return 'just now';
    }
    if (diff.inMinutes < 60) {
      final int mins = diff.inMinutes < 1 ? 1 : diff.inMinutes;
      return '${mins}m ago';
    }
    if (diff.inHours < 24) {
      return '${diff.inHours}h ago';
    }
    if (diff.inDays < 7) {
      return '${diff.inDays}d ago';
    }
    return DateFormat('dd MMM').format(localDt);
  }
}
