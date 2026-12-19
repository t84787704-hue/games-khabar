// ===============================================================================
// CHAT LINK TEXT — Safe Clickable http/https Link Renderer for Chat Bubbles
// File: lib/widgets/chat_link_text.dart
// ===============================================================================

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/theme_service.dart';

/// Result of validating and moderating a link extracted from a chat message.
class ChatLinkValidationResult {
  final bool isValid;
  final bool isBlocked;
  final bool requiresConfirmation;
  final Uri? uri;
  final String? blockReason;

  const ChatLinkValidationResult._({
    required this.isValid,
    required this.isBlocked,
    required this.requiresConfirmation,
    this.uri,
    this.blockReason,
  });

  factory ChatLinkValidationResult.allowed(
    Uri uri, {
    required bool requiresConfirmation,
  }) =>
      ChatLinkValidationResult._(
        isValid: true,
        isBlocked: false,
        requiresConfirmation: requiresConfirmation,
        uri: uri,
      );

  factory ChatLinkValidationResult.blocked(String reason) =>
      ChatLinkValidationResult._(
        isValid: false,
        isBlocked: true,
        requiresConfirmation: false,
        blockReason: reason,
      );

  factory ChatLinkValidationResult.invalid() =>
      const ChatLinkValidationResult._(
        isValid: false,
        isBlocked: false,
        requiresConfirmation: false,
      );
}

/// Validates and moderates links shared in chat messages before opening externally.
class ChatLinkValidator {
  static final RegExp _httpUrlRegex = RegExp(
    r'https?:\/\/[^\s<>"\u200B\u2063]+',
    caseSensitive: false,
  );

  static final RegExp _trailingPunctuationRegex = RegExp(r'[.,!?;:\]\}\)]+$');

  /// Trusted gaming, streaming, and community domains that open directly without
  /// an extra external-domain confirmation prompt.
  static const Set<String> _trustedDomains = {
    'youtube.com',
    'youtu.be',
    'twitch.tv',
    'discord.gg',
    'discord.com',
    'instagram.com',
    'facebook.com',
    'fb.gg',
    'tiktok.com',
    'x.com',
    'twitter.com',
    'whatsapp.com',
    'wa.me',
    't.me',
    'telegram.me',
    'play.google.com',
    'pubgmobile.com',
    'battlegroundsmobileindia.com',
    'ff.garena.com',
    'garena.com',
    'gameskhabar.com',
  };

  /// Direct executable / high-risk payload extensions blocked from chat opening.
  static const List<String> _blockedExtensions = [
    '.apk',
    '.xapk',
    '.exe',
    '.msi',
    '.bat',
    '.cmd',
    '.scr',
    '.sh',
    '.dmg',
    '.pkg',
  ];

  /// Suspicious phishing / credential-harvesting patterns blocked for user safety.
  static const List<String> _blockedHostOrPathTokens = [
    'free-uc-hack',
    'free-diamonds-hack',
    'uc-generator',
    'diamond-generator',
    'mod-menu-hack',
    'aimbot-download',
    'phish',
    'grabify.link',
    'iplogger.org',
    '2no.co',
    'blasze.tk',
  ];

  static final RegExp _ipv4Regex = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');

  static Iterable<RegExpMatch> findMatches(String text) =>
      _httpUrlRegex.allMatches(text);

  /// Trims trailing sentence punctuation while keeping balanced parentheses.
  static String cleanMatchedUrl(String rawMatch) {
    var cleaned = rawMatch.trim();
    while (cleaned.isNotEmpty) {
      if (cleaned.endsWith(')')) {
        final opens = '('.allMatches(cleaned).length;
        final closes = ')'.allMatches(cleaned).length;
        if (closes > opens) {
          cleaned = cleaned.substring(0, cleaned.length - 1);
          continue;
        }
        break;
      }
      final next = cleaned.replaceFirst(_trailingPunctuationRegex, '');
      if (next == cleaned) break;
      cleaned = next;
    }
    return cleaned;
  }

  static bool _isTrustedHost(String host) {
    final h = host.toLowerCase();
    for (final domain in _trustedDomains) {
      if (h == domain || h.endsWith('.$domain')) return true;
    }
    return false;
  }

  static bool _isUnsafeLocalOrIpHost(String host) {
    final h = host.toLowerCase();
    if (h == 'localhost' ||
        h.endsWith('.local') ||
        h.endsWith('.internal') ||
        h.contains(':')) {
      return true;
    }
    if (_ipv4Regex.hasMatch(h)) {
      return true;
    }
    return false;
  }

  /// Validates a candidate URL string. Only strict `http` and `https` schemes with
  /// valid public hosts are allowed.
  static ChatLinkValidationResult validate(String rawUrl) {
    final trimmed = cleanMatchedUrl(rawUrl);
    if (trimmed.isEmpty || trimmed.length > 2048) {
      return ChatLinkValidationResult.invalid();
    }
    // Reject control characters or embedded whitespace
    if (RegExp(r'[\s\x00-\x1F\x7F]').hasMatch(trimmed)) {
      return ChatLinkValidationResult.invalid();
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null) {
      return ChatLinkValidationResult.invalid();
    }

    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return ChatLinkValidationResult.blocked(
        'Only standard web links (http/https) can be opened.',
      );
    }

    final host = uri.host.trim().toLowerCase();
    if (host.isEmpty || !host.contains('.') || uri.userInfo.isNotEmpty) {
      return ChatLinkValidationResult.blocked(
        'This link has an invalid or unsafe web address.',
      );
    }

    if (_isUnsafeLocalOrIpHost(host)) {
      return ChatLinkValidationResult.blocked(
        'Direct IP or local network links cannot be opened from chat.',
      );
    }

    final lowerFull = trimmed.toLowerCase();
    final lowerPath = uri.path.toLowerCase();
    for (final ext in _blockedExtensions) {
      if (lowerPath.endsWith(ext)) {
        return ChatLinkValidationResult.blocked(
          'Direct app or executable download links are blocked for your safety.',
        );
      }
    }
    for (final token in _blockedHostOrPathTokens) {
      if (host.contains(token) || lowerFull.contains(token)) {
        return ChatLinkValidationResult.blocked(
          'This link was flagged as potentially unsafe and cannot be opened.',
        );
      }
    }

    final trusted = _isTrustedHost(host);
    return ChatLinkValidationResult.allowed(
      uri,
      requiresConfirmation: !trusted,
    );
  }

  /// Opens a validated chat link reliably in an external browser/app, with a
  /// clear safety prompt for external non-trusted domains.
  static Future<void> openLink(BuildContext context, String rawUrl) async {
    final result = validate(rawUrl);
    if (!result.isValid || result.uri == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result.blockReason ?? 'Unable to open this link.',
            ),
            backgroundColor: const Color(0xFFFF4655),
            duration: const Duration(seconds: 3),
          ),
        );
      }
      return;
    }

    final uri = result.uri!;
    if (result.requiresConfirmation && context.mounted) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: ThemeService.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: ThemeService.border),
          ),
          title: Row(
            children: [
              const Icon(
                Icons.open_in_new_rounded,
                color: Color(0xFF00D4FF),
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Open External Link?',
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
                'You are leaving Gamers ID to visit:',
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: ThemeService.cardSecondary,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: ThemeService.border),
                ),
                child: Text(
                  uri.toString(),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Only open links from gamers you trust.',
                style: TextStyle(
                  color: ThemeService.textSecondary,
                  fontSize: 11.5,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(
                'Cancel',
                style: TextStyle(color: ThemeService.textSecondary),
              ),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1E88E5),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Open Link'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }

    try {
      bool launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        launched = await launchUrl(
          uri,
          mode: LaunchMode.platformDefault,
        );
      }
      if (!launched && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not find an app to open this link.'),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not open this link right now.'),
            backgroundColor: Color(0xFFFF4655),
          ),
        );
      }
    }
  }
}

/// Renders chat message text with safe, clickable `http`/`https` links, proper
/// gesture-recognizer disposal, and clean wrapping inside chat bubbles.
class ChatLinkText extends StatefulWidget {
  final String text;
  final TextStyle style;
  final TextStyle linkStyle;

  const ChatLinkText({
    super.key,
    required this.text,
    required this.style,
    required this.linkStyle,
  });

  @override
  State<ChatLinkText> createState() => _ChatLinkTextState();
}

class _ChatLinkTextState extends State<ChatLinkText> {
  final List<TapGestureRecognizer> _recognizers = [];

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  Widget build(BuildContext context) {
    _disposeRecognizers();

    final text = widget.text;
    final matches = ChatLinkValidator.findMatches(text).toList();
    if (matches.isEmpty) {
      return Text(
        text,
        softWrap: true,
        style: widget.style,
      );
    }

    final spans = <InlineSpan>[];
    int cursor = 0;

    for (final match in matches) {
      if (match.start > cursor) {
        spans.add(
          TextSpan(
            text: text.substring(cursor, match.start),
            style: widget.style,
          ),
        );
      }

      final rawMatched = text.substring(match.start, match.end);
      final cleanedUrl = ChatLinkValidator.cleanMatchedUrl(rawMatched);
      final trailingSuffix = rawMatched.substring(cleanedUrl.length);
      final validation = ChatLinkValidator.validate(cleanedUrl);

      if (cleanedUrl.isNotEmpty && (validation.isValid || validation.isBlocked)) {
        final recognizer = TapGestureRecognizer()
          ..onTap = () => ChatLinkValidator.openLink(context, cleanedUrl);
        _recognizers.add(recognizer);

        spans.add(
          TextSpan(
            text: cleanedUrl,
            style: validation.isBlocked
                ? widget.style.copyWith(
                    decoration: TextDecoration.lineThrough,
                    color: widget.style.color?.withOpacity(0.7),
                  )
                : widget.linkStyle,
            recognizer: recognizer,
          ),
        );
      } else {
        spans.add(
          TextSpan(
            text: cleanedUrl,
            style: widget.style,
          ),
        );
      }

      if (trailingSuffix.isNotEmpty) {
        spans.add(
          TextSpan(
            text: trailingSuffix,
            style: widget.style,
          ),
        );
      }

      cursor = match.end;
    }

    if (cursor < text.length) {
      spans.add(
        TextSpan(
          text: text.substring(cursor),
          style: widget.style,
        ),
      );
    }

    return Text.rich(
      TextSpan(children: spans),
      softWrap: true,
      textWidthBasis: TextWidthBasis.parent,
    );
  }
}
