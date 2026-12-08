// ===============================================================================
// ADMIN PROOF HISTORY TAB — Past Verification & Proof History Logs
// ===============================================================================

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../services/supabase_service.dart';
import '../../services/theme_service.dart';

class AdminProofHistoryTab extends StatefulWidget {
  const AdminProofHistoryTab({super.key});

  @override
  State<AdminProofHistoryTab> createState() => AdminProofHistoryTabState();
}

class AdminProofHistoryTabState extends State<AdminProofHistoryTab> {
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  final Set<String> _selectedLogKeys = <String>{};
  final Set<String> _deletedLogKeys = <String>{};
  bool _isBatchDeleting = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _logKey(Map<String, dynamic> log) {
    final String id = (log['id'] ?? '').toString().trim();
    if (id.isNotEmpty) return 'id:$id';
    final String user = (log['username'] ?? log['user_id'] ?? '').toString().trim();
    final String created = (log['created_at'] ?? '').toString().trim();
    return 'u:$user|t:$created';
  }

  Future<void> _confirmAndBatchDeleteLogs(
    List<Map<String, dynamic>> targetLogs, {
    required String actionLabel,
  }) async {
    if (targetLogs.isEmpty || _isBatchDeleting) return;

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
                '$actionLabel (${targetLogs.length} Record(s))?',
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
          'Permanently delete ${targetLogs.length} proof history log(s) and clean up any attached proof images from Supabase Storage?',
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
              'Delete ${targetLogs.length} Record(s)',
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _isBatchDeleting = true);
    try {
      final Set<String> logIds = <String>{};
      final Set<String> proofUrls = <String>{};
      final Set<String> keysToRemove = <String>{};
      for (final log in targetLogs) {
        keysToRemove.add(_logKey(log));
        final String id = (log['id'] ?? '').toString().trim();
        if (id.isNotEmpty) logIds.add(id);
        for (final k in const ['proof_url', 'screenshot_url', 'image_url', 'proof_image_url']) {
          final String url = (log[k] ?? '').toString().trim();
          if (url.isNotEmpty && url.toLowerCase() != 'null') {
            proofUrls.add(url);
          }
        }
      }

      if (proofUrls.isNotEmpty) {
        await SupabaseService.batchDeleteProofImagesFromStorage(proofUrls);
      }

      if (logIds.isNotEmpty) {
        try {
          await SupabaseService.client
              .from('proof_history')
              .delete()
              .inFilter('id', logIds.toList());
        } catch (_) {
          for (final lid in logIds) {
            try {
              await SupabaseService.client.from('proof_history').delete().eq('id', lid);
            } catch (_) {}
          }
        }
      }

      SupabaseService.cachedProofHistory.removeWhere(
        (log) => keysToRemove.contains(_logKey(log)),
      );

      if (mounted) {
        setState(() {
          _deletedLogKeys.addAll(keysToRemove);
          _selectedLogKeys.removeAll(keysToRemove);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('🗑️ Deleted ${targetLogs.length} proof history record(s).'),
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

  Widget _buildBatchActionBar(List<Map<String, dynamic>> filtered) {
    if (filtered.isEmpty) return const SizedBox.shrink();

    final Set<String> allKeys = filtered.map(_logKey).toSet();
    final List<Map<String, dynamic>> selectedLogs = filtered
        .where((log) => _selectedLogKeys.contains(_logKey(log)))
        .toList();
    final bool allSelected =
        allKeys.isNotEmpty && selectedLogs.length == allKeys.length;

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
                  'Proof History Logs: ${filtered.length} total • ${selectedLogs.length} selected',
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
                            _selectedLogKeys.removeAll(allKeys);
                          } else {
                            _selectedLogKeys.addAll(allKeys);
                          }
                        });
                      },
                icon: Icon(
                  allSelected ? Icons.deselect_rounded : Icons.select_all_rounded,
                  size: 14,
                ),
                label: Text(
                  allSelected ? 'Clear All' : 'Select All (${filtered.length})',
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
                          _selectedLogKeys.removeAll(allKeys);
                          for (final log in filtered.take(10)) {
                            _selectedLogKeys.add(_logKey(log));
                          }
                        });
                      },
                icon: const Icon(Icons.filter_9_plus_rounded, size: 14),
                label: Text(
                  'Select 10 (${filtered.length < 10 ? filtered.length : 10})',
                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 11),
                ),
              ),
              if (selectedLogs.isNotEmpty)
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
                      : () => _confirmAndBatchDeleteLogs(
                            selectedLogs,
                            actionLabel: 'Delete Selected Proof Logs',
                          ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 14),
                  label: Text(
                    'Delete Selected (${selectedLogs.length})',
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
                    : () => _confirmAndBatchDeleteLogs(
                          filtered,
                          actionLabel: 'Delete All Proof History Logs',
                        ),
                icon: const Icon(Icons.delete_sweep_rounded, size: 14),
                label: Text(
                  'Delete All (${filtered.length})',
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
              hintText: 'Search proof history logs...',
              hintStyle: TextStyle(color: ThemeService.textSecondary, fontSize: 13),
              prefixIcon: const Icon(Icons.history_edu_rounded, color: Color(0xFF00FF88), size: 18),
              filled: true,
              fillColor: ThemeService.card,
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: ThemeService.border)),
            ),
          ),
        ),
        Expanded(
          child: StreamBuilder<List<Map<String, dynamic>>>(
            stream: SupabaseService.getRealtimeProofHistory(),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData) {
                return const Center(child: CircularProgressIndicator(color: Color(0xFF00FF88)));
              }

              final logs = snapshot.data ?? SupabaseService.cachedProofHistory;
              final filtered = logs.where((log) {
                if (_deletedLogKeys.contains(_logKey(log))) return false;
                if (_searchQuery.isEmpty) return true;
                final title = (log['title'] ?? log['username'] ?? log['proof_type'] ?? '').toString().toLowerCase();
                return title.contains(_searchQuery);
              }).toList();

              if (filtered.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(18),
                          decoration: BoxDecoration(color: ThemeService.card, shape: BoxShape.circle, border: Border.all(color: ThemeService.border)),
                          child: const Icon(Icons.folder_open_rounded, color: Color(0xFF00FF88), size: 40),
                        ),
                        const SizedBox(height: 14),
                        Text('No proof history records found', style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.bold, fontSize: 15)),
                      ],
                    ),
                  ),
                );
              }

              return Column(
                children: [
                  _buildBatchActionBar(filtered),
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                      itemCount: filtered.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final log = filtered[index];
                        final String key = _logKey(log);
                        final bool isSelected = _selectedLogKeys.contains(key);
                        final username = log['username'] ?? log['gamer_name'] ?? 'User';
                        final proofType = log['proof_type'] ?? log['type'] ?? 'Verification Proof';
                        final status = (log['status'] ?? 'approved').toString().toLowerCase();
                        final adminName = log['admin_name'] ?? log['reviewed_by'] ?? 'Admin';

                        DateTime? createdAt;
                        if (log['created_at'] != null) {
                          createdAt = DateTime.tryParse(log['created_at'].toString());
                        }
                        final formattedDate = createdAt != null ? DateFormat('dd MMM yyyy, hh:mm a').format(createdAt) : 'Past Record';

                        final isApproved = status == 'approved';

                        return Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: ThemeService.card,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: isSelected
                                  ? const Color(0xFFFF4655)
                                  : (isApproved ? const Color(0xFF00FF88).withOpacity(0.3) : const Color(0xFFFF4655).withOpacity(0.3)),
                              width: isSelected ? 1.8 : 1.0,
                            ),
                          ),
                          child: Row(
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
                                        _selectedLogKeys.add(key);
                                      } else {
                                        _selectedLogKeys.remove(key);
                                      }
                                    });
                                  },
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: isApproved ? const Color(0xFF00FF88).withOpacity(0.12) : const Color(0xFFFF4655).withOpacity(0.12),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Icon(
                                  isApproved ? Icons.verified_rounded : Icons.cancel_rounded,
                                  color: isApproved ? const Color(0xFF00FF88) : const Color(0xFFFF4655),
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('$username • $proofType', style: TextStyle(color: ThemeService.textPrimary, fontWeight: FontWeight.bold, fontSize: 13.5)),
                                    const SizedBox(height: 2),
                                    Text('Reviewed by: $adminName', style: TextStyle(color: ThemeService.textSecondary, fontSize: 11.5)),
                                    const SizedBox(height: 2),
                                    Text(formattedDate, style: TextStyle(color: ThemeService.textSecondary, fontSize: 10.5)),
                                  ],
                                ),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: isApproved ? const Color(0xFF00FF88).withOpacity(0.15) : const Color(0xFFFF4655).withOpacity(0.15),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      status.toUpperCase(),
                                      style: TextStyle(
                                        color: isApproved ? const Color(0xFF00FF88) : const Color(0xFFFF4655),
                                        fontSize: 10,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: const Color(0xFFFF4655),
                                      side: const BorderSide(color: Color(0xFFFF4655)),
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                      minimumSize: Size.zero,
                                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
                                    ),
                                    onPressed: _isBatchDeleting
                                        ? null
                                        : () => _confirmAndBatchDeleteLogs(
                                              [log],
                                              actionLabel: 'Delete Proof Log',
                                            ),
                                    icon: const Icon(Icons.delete_forever_rounded, size: 13),
                                    label: const Text(
                                      'Delete',
                                      style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w900),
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