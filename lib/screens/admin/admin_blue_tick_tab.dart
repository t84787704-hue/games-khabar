// ===============================================================================
// ADMIN BLUE TICK REQUESTS TAB — Review & Approve Profile Verification Badges
// ===============================================================================

import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../models/gamer_user_model.dart';
import '../../services/notification_service.dart';
import '../../services/supabase_service.dart';
import '../../services/theme_service.dart';
import '../../services/verification_service.dart';
import '../../widgets/gamer_avatar.dart';

class AdminBlueTickTab extends StatefulWidget {
  const AdminBlueTickTab({super.key});

  @override
  State<AdminBlueTickTab> createState() => AdminBlueTickTabState();
}

class AdminBlueTickTabState extends State<AdminBlueTickTab> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  final Set<String> _selectedUserIds = <String>{};
  final Set<String> _deletedUserIds = <String>{};
  bool _isBatchDeleting = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _confirmAndBatchDeleteBlueTickRequests(
    List<GamerUser> targetUsers, {
    required String actionLabel,
  }) async {
    if (targetUsers.isEmpty || _isBatchDeleting) return;

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFFFF4655), width: 1.3),
        ),
        title: Row(
          children: [
            const Icon(Icons.delete_forever_rounded, color: Color(0xFFFF4655), size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '$actionLabel (${targetUsers.length} Request(s))?',
                style: TextStyle(
                  color: ThemeService.textPrimary,
                  fontWeight: FontWeight.w900,
                  fontSize: 15.5,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          'Permanently delete ${targetUsers.length} Blue Tick verification request(s) from the pending queue and clean up any attached proof images from Supabase Storage?',
          style: TextStyle(
            color: ThemeService.textSecondary,
            fontSize: 12.8,
            height: 1.35,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF4655),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.delete_forever_rounded, size: 16),
            label: Text(
              'Delete ${targetUsers.length} Request(s)',
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _isBatchDeleting = true);
    try {
      final Set<String> targetIds = <String>{};
      final Set<String> screenshotUrls = <String>{};
      for (final u in targetUsers) {
        if (u.uid.trim().isNotEmpty) targetIds.add(u.uid.trim());
        if (u.rankScreenshot.trim().isNotEmpty) {
          screenshotUrls.add(u.rankScreenshot.trim());
        }
      }

      if (screenshotUrls.isNotEmpty) {
        await SupabaseService.batchDeleteProofImagesFromStorage(screenshotUrls);
      }

      if (targetIds.isNotEmpty) {
        try {
          await SupabaseService.client
              .from('users')
              .update({'verification_status': 'none'})
              .inFilter('id', targetIds.toList());
        } catch (_) {
          for (final uid in targetIds) {
            try {
              await SupabaseService.client
                  .from('users')
                  .update({'verification_status': 'none'})
                  .eq('id', uid);
            } catch (_) {}
          }
        }
      }

      if (mounted) {
        setState(() {
          _deletedUserIds.addAll(targetIds);
          _selectedUserIds.removeAll(targetIds);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '🗑️ Deleted ${targetUsers.length} Blue Tick verification request(s).',
            ),
            backgroundColor: const Color(0xFF00FF88),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isBatchDeleting = false);
      }
    }
  }

  Widget _buildBatchActionBar(List<GamerUser> requests) {
    if (requests.isEmpty) return const SizedBox.shrink();

    final Set<String> allIds = requests.map((u) => u.uid).toSet();
    final List<GamerUser> selectedUsers = requests
        .where((u) => _selectedUserIds.contains(u.uid))
        .toList();
    final bool allSelected =
        allIds.isNotEmpty && selectedUsers.length == allIds.length;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFF4655).withOpacity(0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: const Color(0xFFFF4655).withOpacity(0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.playlist_remove_rounded,
                size: 16,
                color: Color(0xFFFF4655),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Blue Tick Requests: ${requests.length} total • ${selectedUsers.length} selected',
                  style: TextStyle(
                    color: ThemeService.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 11.5,
                  ),
                ),
              ),
              if (_isBatchDeleting)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Color(0xFFFF4655),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF00FF88),
                  side: const BorderSide(color: Color(0xFF00FF88)),
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                onPressed: _isBatchDeleting
                    ? null
                    : () {
                        setState(() {
                          if (allSelected) {
                            _selectedUserIds.removeAll(allIds);
                          } else {
                            _selectedUserIds.addAll(allIds);
                          }
                        });
                      },
                icon: Icon(
                  allSelected ? Icons.deselect_rounded : Icons.select_all_rounded,
                  size: 14,
                ),
                label: Text(
                  allSelected ? 'Clear All' : 'Select All (${requests.length})',
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 11),
                ),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF38BDF8),
                  side: const BorderSide(color: Color(0xFF38BDF8)),
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                onPressed: _isBatchDeleting
                    ? null
                    : () {
                        setState(() {
                          _selectedUserIds.removeAll(allIds);
                          for (final u in requests.take(10)) {
                            _selectedUserIds.add(u.uid);
                          }
                        });
                      },
                icon: const Icon(Icons.filter_9_plus_rounded, size: 14),
                label: Text(
                  'Select 10 (${requests.length < 10 ? requests.length : 10})',
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 11),
                ),
              ),
              if (selectedUsers.isNotEmpty)
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFF4655),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: _isBatchDeleting
                      ? null
                      : () => _confirmAndBatchDeleteBlueTickRequests(
                            selectedUsers,
                            actionLabel: 'Delete Selected Blue Tick Requests',
                          ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 14),
                  label: Text(
                    'Delete Selected (${selectedUsers.length})',
                    style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 11),
                  ),
                ),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFDC2626),
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                onPressed: _isBatchDeleting
                    ? null
                    : () => _confirmAndBatchDeleteBlueTickRequests(
                          requests,
                          actionLabel: 'Delete All Blue Tick Requests',
                        ),
                icon: const Icon(Icons.delete_sweep_rounded, size: 14),
                label: Text(
                  'Delete All (${requests.length})',
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 11),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _approveBlueTick(GamerUser user) async {
    try {
      final result = await VerificationService.setUserVerifiedByAdmin(
        targetUserId: user.uid,
        targetUsername: user.username,
        isVerified: true,
      );

      if (!mounted) return;
      if (result.success) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Approved Blue Tick for @${user.username}! 💙'),
            backgroundColor: const Color(0xFF1D9BF0),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(result.errorMessage ?? 'Could not approve blue tick.'),
            backgroundColor: const Color(0xFFFF4655),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error approving blue tick: $e'), backgroundColor: const Color(0xFFFF4655)),
        );
      }
    }
  }

  Future<void> _rejectBlueTick(GamerUser user) async {
    final reasonCtrl = TextEditingController();
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ThemeService.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Reject Verification Request ⚠️', style: TextStyle(color: Colors.white, fontSize: 16)),
        content: TextField(
          controller: reasonCtrl,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            hintText: 'Enter rejection reason...',
            hintStyle: TextStyle(color: Colors.white54),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFFFF4655), foregroundColor: Colors.white),
            onPressed: () async {
              Navigator.pop(ctx);
              try {
                await SupabaseService.client.from('users').update({
                  'is_verified': false,
                  'blue_tick_status': 'rejected',
                  'verification_status': 'rejected',
                  'verification_reject_reason': reasonCtrl.text.trim().isNotEmpty ? reasonCtrl.text.trim() : 'Requirements not met.',
                }).eq('id', user.uid);
                SupabaseService.updateCachedUserVerifiedState(
                  userId: user.uid,
                  resolvedId: user.uid,
                  username: user.username,
                  isVerified: false,
                  blueTickStatus: 'rejected',
                  verificationStatus: 'rejected',
                );
                VerificationService.setCache(user.uid, false);

                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Blue tick request rejected.'), backgroundColor: Color(0xFFFF4655)),
                  );
                }
              } catch (e) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Error: $e'), backgroundColor: const Color(0xFFFF4655)),
                  );
                }
              }
            },
            child: const Text('Confirm Reject', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: TextField(
            controller: _searchController,
            onChanged: (val) => setState(() => _searchQuery = val.trim().toLowerCase()),
            style: TextStyle(color: ThemeService.textPrimary, fontSize: 13),
            decoration: InputDecoration(
              hintText: 'Search pending verification requests...',
              hintStyle: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
              prefixIcon: const Icon(Icons.search_rounded, color: Color(0xFF38BDF8), size: 18),
              filled: true,
              fillColor: ThemeService.card,
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: ThemeService.border)),
            ),
          ),
        ),
        Expanded(
          child: StreamBuilder<List<Map<String, dynamic>>>(
            stream: SupabaseService.getRealtimeUsers(),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData) {
                return const Center(child: CircularProgressIndicator(color: Color(0xFF38BDF8)));
              }

              final docs = snapshot.data ?? [];
              List<GamerUser> requests = docs.map((d) => GamerUser.fromMap(d)).where((u) {
                if (_deletedUserIds.contains(u.uid)) return false;
                final status = u.verificationStatus.toLowerCase();
                return status == 'pending';
              }).toList();

              if (_searchQuery.isNotEmpty) {
                requests = requests.where((u) {
                  return u.username.toLowerCase().contains(_searchQuery) || u.displayName.toLowerCase().contains(_searchQuery);
                }).toList();
              }

              if (requests.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(18),
                          decoration: BoxDecoration(color: ThemeService.card, shape: BoxShape.circle, border: Border.all(color: ThemeService.border)),
                          child: const Icon(Icons.verified_user_outlined, color: Color(0xFF38BDF8), size: 40),
                        ),
                        const SizedBox(height: 14),
                        Text('No pending blue tick requests', style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.bold, fontSize: 15)),
                      ],
                    ),
                  ),
                );
              }

              return Column(
                children: [
                  _buildBatchActionBar(requests),
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                      itemCount: requests.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 12),
                      itemBuilder: (context, index) {
                        final user = requests[index];
                        final bool isSelected = _selectedUserIds.contains(user.uid);
                        return Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: ThemeService.card,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: isSelected
                                  ? const Color(0xFFFF4655)
                                  : const Color(0xFF38BDF8).withOpacity(0.4),
                              width: isSelected ? 1.8 : 1.0,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  SizedBox(
                                    width: 24,
                                    height: 24,
                                    child: Checkbox(
                                      value: isSelected,
                                      activeColor: const Color(0xFFFF4655),
                                      checkColor: Colors.white,
                                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      visualDensity: VisualDensity.compact,
                                      onChanged: (val) {
                                        setState(() {
                                          if (val == true) {
                                            _selectedUserIds.add(user.uid);
                                          } else {
                                            _selectedUserIds.remove(user.uid);
                                          }
                                        });
                                      },
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  GamerAvatar(photoUrl: user.photoUrl, radius: 20, displayName: user.displayName),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Flexible(
                                              child: Text(user.displayName.isNotEmpty ? user.displayName : user.username,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.w900, fontSize: 14)),
                                            ),
                                            const SizedBox(width: 4),
                                            const Icon(Icons.verified, color: Color(0xFF38BDF8), size: 14),
                                          ],
                                        ),
                                        const SizedBox(height: 2),
                                        Text('@${user.username} • 🪙 ${user.coins} Coins', style: TextStyle(color: ThemeService.textSecondary, fontSize: 11.5)),
                                      ],
                                    ),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF38BDF8).withOpacity(0.15),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: const Text('Pending ⏳', style: TextStyle(color: Color(0xFF38BDF8), fontSize: 11, fontWeight: FontWeight.bold)),
                                  ),
                                ],
                              ),
                              if (user.rankScreenshot.isNotEmpty) ...[
                                const SizedBox(height: 12),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: CachedNetworkImage(
                                    imageUrl: user.rankScreenshot,
                                    height: 120,
                                    width: double.infinity,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 14),
                              Row(
                                children: [
                                  Expanded(
                                    child: OutlinedButton(
                                      onPressed: () => _rejectBlueTick(user),
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: const Color(0xFFFF4655),
                                        side: const BorderSide(color: Color(0xFFFF4655)),
                                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                      ),
                                      child: const Text('Reject', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  ElevatedButton.icon(
                                    onPressed: _isBatchDeleting
                                        ? null
                                        : () => _confirmAndBatchDeleteBlueTickRequests(
                                              [user],
                                              actionLabel: 'Delete Blue Tick Request',
                                            ),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: const Color(0xFFFF4655),
                                      foregroundColor: Colors.white,
                                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                    ),
                                    icon: const Icon(Icons.delete_forever_rounded, size: 15),
                                    label: const Text('Delete', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12)),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: ElevatedButton(
                                      onPressed: () => _approveBlueTick(user),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: const Color(0xFF38BDF8),
                                        foregroundColor: Colors.black,
                                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                      ),
                                      child: const Text('Approve Tick 💙', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12)),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}
