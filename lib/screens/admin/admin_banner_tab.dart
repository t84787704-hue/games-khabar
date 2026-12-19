// ===============================================================================
// ADMIN BANNER CONTROL TAB — Home Feed Announcement Banner Manager
// ===============================================================================

import 'package:flutter/material.dart';
import '../../services/supabase_service.dart';
import '../../services/theme_service.dart';
import '../gamer_feed_screen.dart';

class AdminBannerControlTab extends StatefulWidget {
  const AdminBannerControlTab({super.key});

  @override
  State<AdminBannerControlTab> createState() => AdminBannerControlTabState();
}

class AdminBannerControlTabState extends State<AdminBannerControlTab> {
  final TextEditingController _titleController =
      TextEditingController(text: 'Upcoming Tournament! 🏆');
  final TextEditingController _messageController =
      TextEditingController(text: 'Date: 08:00 PM Tonight');
  bool _isActive = false;
  bool _isLoading = false;
  bool _isInitialFetching = true;

  @override
  void initState() {
    super.initState();
    _loadCurrentBannerState();
  }

  @override
  void dispose() {
    _titleController.dispose();
    _messageController.dispose();
    super.dispose();
  }

  Future<void> _loadCurrentBannerState() async {
    try {
      final res = await SupabaseService.client
          .from('app_announcements')
          .select('id, title, message, is_active, updated_at')
          .eq('id', 'home_banner')
          .maybeSingle();

      if (!mounted) return;
      if (res != null) {
        final rawTitle = (res['title'] ?? '').toString().trim();
        final rawMessage = (res['message'] ?? '').toString().trim();
        final rawActive = res['is_active'];
        final bool activeFlag = rawActive == true ||
            rawActive == 1 ||
            rawActive?.toString().trim().toLowerCase() == 'true';

        setState(() {
          if (rawTitle.isNotEmpty) _titleController.text = rawTitle;
          if (rawMessage.isNotEmpty) _messageController.text = rawMessage;
          _isActive = activeFlag;
          _isInitialFetching = false;
        });
        await GamerFeedScreen.syncAnnouncementFromAdmin(
          Map<String, dynamic>.from(res),
        );
      } else {
        setState(() {
          _isActive = false;
          _isInitialFetching = false;
        });
        await GamerFeedScreen.syncAnnouncementFromAdmin(null);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isInitialFetching = false);
      }
    }
  }

  Map<String, dynamic> _buildBannerPayload(bool isActive) {
    return {
      'id': 'home_banner',
      'title': _titleController.text.trim(),
      'message': _messageController.text.trim(),
      'is_active': isActive,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
  }

  Future<void> _toggleBannerVisibility(bool nextValue) async {
    if (_isLoading) return;
    final previousValue = _isActive;
    setState(() {
      _isActive = nextValue;
      _isLoading = true;
    });

    final payload = _buildBannerPayload(nextValue);
    try {
      await SupabaseService.client
          .from('app_announcements')
          .upsert(payload, onConflict: 'id');
      await GamerFeedScreen.syncAnnouncementFromAdmin(payload);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              nextValue
                  ? 'Banner is now VISIBLE on Feed 📢'
                  : 'Banner is now HIDDEN from Feed',
            ),
            backgroundColor:
                nextValue ? const Color(0xFF00FF88) : const Color(0xFF334155),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isActive = previousValue);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error updating banner visibility: $e'),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _publishBanner() async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    final payload = _buildBannerPayload(_isActive);
    try {
      await SupabaseService.client
          .from('app_announcements')
          .upsert(payload, onConflict: 'id');
      await GamerFeedScreen.syncAnnouncementFromAdmin(payload);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _isActive
                  ? 'Banner Published & Visible on Feed! 📢'
                  : 'Banner Saved (Hidden on Feed)',
            ),
            backgroundColor:
                _isActive ? const Color(0xFF00FF88) : const Color(0xFF334155),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error publishing banner: $e'),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: ThemeService.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: ThemeService.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.campaign_rounded,
                      color: Color(0xFF00FF88),
                      size: 24,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Feed Announcement Banner',
                        style: TextStyle(
                          color: ThemeService.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (_isInitialFetching)
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Color(0xFF00FF88),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Yeh announcement card sabhi users ki feed screen ke top par show hoga.',
                  style: TextStyle(
                    color: ThemeService.textSecondary,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 16),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    'Show Banner on Feed',
                    style: TextStyle(
                      color: ThemeService.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 13.5,
                    ),
                  ),
                  subtitle: Text(
                    _isActive
                        ? 'Banner is currently VISIBLE to users'
                        : 'Banner is currently HIDDEN',
                    style: TextStyle(
                      color: _isActive
                          ? const Color(0xFF00FF88)
                          : const Color(0xFFFF4655),
                      fontSize: 11,
                    ),
                  ),
                  value: _isActive,
                  activeColor: const Color(0xFF00FF88),
                  onChanged: (_isLoading || _isInitialFetching)
                      ? null
                      : _toggleBannerVisibility,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _titleController,
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontSize: 13,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Announcement Title',
                    filled: true,
                    fillColor: ThemeService.cardSecondary,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _messageController,
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontSize: 13,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Match Details / Date & Time',
                    filled: true,
                    fillColor: ThemeService.cardSecondary,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: ElevatedButton.icon(
                    onPressed:
                        (_isLoading || _isInitialFetching) ? null : _publishBanner,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF00FF88),
                      foregroundColor: const Color(0xFF0B0F14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    icon: _isLoading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.black,
                            ),
                          )
                        : const Icon(Icons.send_rounded, size: 18),
                    label: Text(
                      _isLoading
                          ? 'Saving...'
                          : (_isActive
                              ? 'Publish Banner 📢'
                              : 'Save Hidden State'),
                      style: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
