// ===============================================================================
// ADMIN POSTS MODERATION TAB — Review & Moderate Community Posts
// ===============================================================================

import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../services/supabase_service.dart';
import '../../services/theme_service.dart';

class AdminPostsModerationTab extends StatefulWidget {
  const AdminPostsModerationTab({super.key});

  @override
  State<AdminPostsModerationTab> createState() => AdminPostsModerationTabState();
}

class AdminPostsModerationTabState extends State<AdminPostsModerationTab> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  final Set<String> _selectedPostIds = <String>{};
  final Set<String> _deletedPostIds = <String>{};
  bool _isBatchDeleting = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _confirmAndBatchDeletePosts(
    List<Map<String, dynamic>> targetPosts, {
    required String actionLabel,
  }) async {
    if (targetPosts.isEmpty || _isBatchDeleting) return;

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
                '$actionLabel (${targetPosts.length} Post(s))?',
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
          'Permanently delete ${targetPosts.length} community post(s) and remove any attached media images from Supabase Storage?',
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
              'Delete ${targetPosts.length} Post(s)',
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _isBatchDeleting = true);
    try {
      final Set<String> postIds = <String>{};
      final Set<String> mediaUrls = <String>{};
      for (final p in targetPosts) {
        final String pid = (p['id'] ?? '').toString().trim();
        if (pid.isNotEmpty) postIds.add(pid);
        final String mUrl = (p['media_url'] ?? p['image_url'] ?? '').toString().trim();
        if (mUrl.isNotEmpty) mediaUrls.add(mUrl);
      }

      if (mediaUrls.isNotEmpty) {
        await SupabaseService.batchDeleteProofImagesFromStorage(mediaUrls);
      }

      if (postIds.isNotEmpty) {
        try {
          await SupabaseService.client
              .from('posts')
              .delete()
              .inFilter('id', postIds.toList());
        } catch (_) {
          for (final pid in postIds) {
            try {
              await SupabaseService.client.from('posts').delete().eq('id', pid);
            } catch (_) {}
          }
        }
      }

      SupabaseService.cachedPosts.removeWhere(
        (p) => postIds.contains((p['id'] ?? '').toString().trim()),
      );

      if (mounted) {
        setState(() {
          _deletedPostIds.addAll(postIds);
          _selectedPostIds.removeAll(postIds);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('🗑️ Deleted ${targetPosts.length} post(s).'),
            backgroundColor: const Color(0xFF00FF88),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error deleting posts: $e'), backgroundColor: const Color(0xFFFF4655)),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isBatchDeleting = false);
      }
    }
  }

  Widget _buildBatchActionBar(List<Map<String, dynamic>> filteredPosts) {
    if (filteredPosts.isEmpty) return const SizedBox.shrink();

    final Set<String> allIds = filteredPosts
        .map((p) => (p['id'] ?? '').toString().trim())
        .where((id) => id.isNotEmpty)
        .toSet();
    final List<Map<String, dynamic>> selectedPosts = filteredPosts
        .where((p) => _selectedPostIds.contains((p['id'] ?? '').toString().trim()))
        .toList();
    final bool allSelected =
        allIds.isNotEmpty && selectedPosts.length == allIds.length;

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
                  'Community Posts: ${filteredPosts.length} total • ${selectedPosts.length} selected',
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
                            _selectedPostIds.removeAll(allIds);
                          } else {
                            _selectedPostIds.addAll(allIds);
                          }
                        });
                      },
                icon: Icon(
                  allSelected ? Icons.deselect_rounded : Icons.select_all_rounded,
                  size: 14,
                ),
                label: Text(
                  allSelected ? 'Clear All' : 'Select All (${filteredPosts.length})',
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
                          _selectedPostIds.removeAll(allIds);
                          for (final p in filteredPosts.take(10)) {
                            final String pid = (p['id'] ?? '').toString().trim();
                            if (pid.isNotEmpty) _selectedPostIds.add(pid);
                          }
                        });
                      },
                icon: const Icon(Icons.filter_9_plus_rounded, size: 14),
                label: Text(
                  'Select 10 (${filteredPosts.length < 10 ? filteredPosts.length : 10})',
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 11),
                ),
              ),
              if (selectedPosts.isNotEmpty)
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
                      : () => _confirmAndBatchDeletePosts(
                            selectedPosts,
                            actionLabel: 'Delete Selected Posts',
                          ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 14),
                  label: Text(
                    'Delete Selected (${selectedPosts.length})',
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
                    : () => _confirmAndBatchDeletePosts(
                          filteredPosts,
                          actionLabel: 'Delete All Listed Posts',
                        ),
                icon: const Icon(Icons.delete_sweep_rounded, size: 14),
                label: Text(
                  'Delete All (${filteredPosts.length})',
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 11),
                ),
              ),
            ],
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
              hintText: 'Search community posts...',
              hintStyle: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
              prefixIcon: const Icon(Icons.search_rounded, color: Color(0xFF00FF88), size: 18),
              filled: true,
              fillColor: ThemeService.card,
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: ThemeService.border)),
            ),
          ),
        ),
        Expanded(
          child: StreamBuilder<List<Map<String, dynamic>>>(
            stream: SupabaseService.getRealtimePosts(),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData) {
                return const Center(child: CircularProgressIndicator(color: Color(0xFF00FF88)));
              }

              final posts = snapshot.data ?? [];
              final filteredPosts = posts.where((p) {
                final String pid = (p['id'] ?? '').toString().trim();
                if (_deletedPostIds.contains(pid)) return false;
                if (_searchQuery.isEmpty) return true;
                final content = (p['content'] ?? p['caption'] ?? '').toString().toLowerCase();
                final author = (p['username'] ?? p['gamer_name'] ?? '').toString().toLowerCase();
                return content.contains(_searchQuery) || author.contains(_searchQuery);
              }).toList();

              if (filteredPosts.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(18),
                          decoration: BoxDecoration(color: ThemeService.card, shape: BoxShape.circle, border: Border.all(color: ThemeService.border)),
                          child: const Icon(Icons.dynamic_feed_rounded, color: Color(0xFF00FF88), size: 40),
                        ),
                        const SizedBox(height: 14),
                        Text('No posts found', style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.bold, fontSize: 15)),
                      ],
                    ),
                  ),
                );
              }

              return Column(
                children: [
                  _buildBatchActionBar(filteredPosts),
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                      itemCount: filteredPosts.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 12),
                      itemBuilder: (context, index) {
                        final post = filteredPosts[index];
                        final postId = (post['id'] ?? '').toString().trim();
                        final bool isSelected = _selectedPostIds.contains(postId);
                        final content = (post['content'] ?? post['caption'] ?? 'No content').toString();
                        final mediaUrl = (post['media_url'] ?? post['image_url'] ?? '').toString();
                        final authorName = (post['username'] ?? post['gamer_name'] ?? 'Gamer').toString();

                        return Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: ThemeService.card,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: isSelected ? const Color(0xFFFF4655) : ThemeService.border,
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
                                            _selectedPostIds.add(postId);
                                          } else {
                                            _selectedPostIds.remove(postId);
                                          }
                                        });
                                      },
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  const Icon(Icons.person_outline_rounded, color: Color(0xFF00FF88), size: 18),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      authorName,
                                      style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.bold, fontSize: 13.5),
                                    ),
                                  ),
                                  OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: const Color(0xFFFF4655),
                                      side: const BorderSide(color: Color(0xFFFF4655)),
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                      minimumSize: Size.zero,
                                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                                    ),
                                    onPressed: _isBatchDeleting
                                        ? null
                                        : () => _confirmAndBatchDeletePosts(
                                              [post],
                                              actionLabel: 'Delete Post',
                                            ),
                                    icon: const Icon(Icons.delete_forever_rounded, size: 15),
                                    label: const Text(
                                      'Delete',
                                      style: TextStyle(fontWeight: FontWeight.w900, fontSize: 11.5),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                content,
                                style: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (mediaUrl.isNotEmpty) ...[
                                const SizedBox(height: 10),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: CachedNetworkImage(
                                    imageUrl: mediaUrl,
                                    height: 140,
                                    width: double.infinity,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                              ],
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
