import 'dart:io';
import 'package:flutter/material.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:image_picker/image_picker.dart';
import '../constants/gamer_theme.dart';
import '../services/gamer_auth_service.dart';
import '../services/gamer_social_service.dart';
import '../services/image_compression_service.dart';
import '../services/profile_service.dart';
import '../services/r2_storage_service.dart';
import '../services/supabase_service.dart';
import '../services/theme_service.dart';
import '../widgets/gamer_avatar.dart';

class CreatePostScreen extends StatefulWidget {
  const CreatePostScreen({super.key});

  @override
  State<CreatePostScreen> createState() => _CreatePostScreenState();
}

class _CreatePostScreenState extends State<CreatePostScreen> {
  final TextEditingController _textController = TextEditingController();
  final GamerAuthService _authService = GamerAuthService();
  final GamerSocialService _socialService = GamerSocialService();
  final ImagePicker _imagePicker = ImagePicker();

  bool _isLoading = false;
  String _selectedGame = 'mobile_games'.tr();
  File? _selectedImage;

  @override
  void initState() {
    super.initState();
    _selectedImage = null;
    _textController.clear();
    final user = _authService.currentGamer;
    if (user != null && GamerTheme.favoriteGames.contains(user.favoriteGame)) {
      _selectedGame = user.favoriteGame;
    }
  }

  void _clearComposerState() {
    _textController.clear();
    _selectedImage = null;
  }

  void _handleCancel() {
    _clearComposerState();
    if (mounted) {
      setState(() {});
      Navigator.of(context).pop(false);
    }
  }

  @override
  void dispose() {
    _selectedImage = null;
    _textController.dispose();
    super.dispose();
  }

  Future<void> _pickImage(ImageSource source) async {
    try {
      final picked = await _imagePicker.pickImage(
        source: source,
        maxWidth: 1080,
        maxHeight: 1080,
        imageQuality: 78,
      );
      if (picked != null && mounted) {
        final compressedFile = await ImageCompressionService.compressPostImage(
          File(picked.path),
        );
        if (!mounted) return;
        setState(() {
          _selectedImage = compressedFile;
        });
      }
    } catch (e) {
      debugPrint('Error picking image in CreatePostScreen: $e');
    }
  }

  void _insertSquadRoomTemplate() {
    final current = _textController.text;
    final prefix = current.trim().isEmpty ? '' : '$current\n';
    final gameLabel = (_selectedGame == 'mobile_games'.tr() ||
            _selectedGame == 'all_games'.tr())
        ? 'BGMI'
        : _selectedGame;
    final template =
        '${prefix}🎮 $gameLabel Squad Room\nRoom ID: \nPassword: ';
    _textController.value = TextEditingValue(
      text: template,
      selection: TextSelection.collapsed(offset: template.length),
    );
  }

  Future<void> _publishPost() async {
    final text = _textController.text.trim();
    final File? imageToUpload = _selectedImage;

    if (text.isEmpty && imageToUpload == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('err_write_something'.tr()),
          backgroundColor: GamerTheme.accentOrange,
        ),
      );
      return;
    }

    setState(() => _isLoading = true);

    try {
      String? sbUserId = SupabaseService.client.auth.currentUser?.id;
      if (sbUserId == null || sbUserId.isEmpty) {
        sbUserId = await SupabaseService.getCurrentUserId();
      }

      if (sbUserId == null || sbUserId.isEmpty) {
        if (mounted) {
          setState(() => _isLoading = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('err_login_required_post'.tr()),
              backgroundColor: GamerTheme.redAccent,
            ),
          );
        }
        return;
      }

      final effectiveUid = sbUserId;
      final postUuid = GamerSocialService.stringToUuid(effectiveUid);

      final gamer = _authService.currentGamer;
      final username = (gamer?.username.isNotEmpty == true)
          ? gamer!.username
          : 'user_gamer'.tr();
      final displayName = (gamer?.displayName.isNotEmpty == true)
          ? gamer!.displayName
          : (gamer?.username.isNotEmpty == true
              ? gamer!.username
              : 'user_gamer'.tr());
      final userPhoto = gamer?.photoUrl ?? '';
      final gameTag = (_selectedGame == 'mobile_games'.tr() ||
              _selectedGame == 'all_games'.tr())
          ? 'BGMI'
          : _selectedGame;

      String? uploadedImageUrl;
      if (imageToUpload != null) {
        final rawUploaded = await R2StorageService().uploadImage(
          file: imageToUpload,
          userId: postUuid,
        );
        if (rawUploaded.trim().isEmpty) {
          throw Exception('Image upload failed. Please try again.');
        }
        uploadedImageUrl = rawUploaded.trim();
      } else {
        uploadedImageUrl = null;
      }

      await _socialService.createPost(
        userId: effectiveUid,
        username: username,
        displayName: displayName,
        userPhoto: userPhoto,
        text: text,
        gameTag: gameTag,
        imageUrl: uploadedImageUrl,
        mediaUrl: uploadedImageUrl,
      );

      // Clear all selected images, media URLs, and composer state immediately after submission
      _clearComposerState();

      // Invalidate ProfileService cache and sync posts_count in users table & auth state
      ProfileService().invalidateCache(effectiveUid);
      ProfileService().invalidateCache(postUuid);

      try {
        final rows = await SupabaseService.client
            .from('posts')
            .select('id')
            .eq('user_id', postUuid);
        final int exactCount = (rows as List).length;
        await SupabaseService.client
            .from('users')
            .update({'posts_count': exactCount})
            .or('id.eq.$postUuid,uid.eq.$effectiveUid');

        final curGamer = _authService.currentGamer;
        if (curGamer != null) {
          _authService.currentGamerNotifier.value =
              curGamer.copyWith(postsCount: exactCount);
        }
      } catch (e) {
        debugPrint('[CreatePostScreen] posts_count sync note: $e');
      }

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('msg_post_published'.tr()),
            backgroundColor: const Color(0xFF1877F2),
          ),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      debugPrint('Error publishing post: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('err_publish_failed'.tr(args: [e.toString()])),
            backgroundColor: GamerTheme.redAccent,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final gamer = _authService.currentGamer;
    final displayName = gamer?.displayName.isNotEmpty == true
        ? gamer!.displayName
        : (gamer?.username.isNotEmpty == true
            ? gamer!.username
            : 'user_gamer'.tr());
    final username =
        gamer?.username.isNotEmpty == true ? gamer!.username : 'user_gamer'.tr();

    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, _, __) {
        return PopScope(
          onPopInvoked: (didPop) {
            if (didPop) {
              _clearComposerState();
            }
          },
          child: Scaffold(
            backgroundColor: ThemeService.bg,
            appBar: AppBar(
              backgroundColor: ThemeService.appBarBg,
              elevation: ThemeService.isDarkMode ? 0 : 1,
              leading: IconButton(
                icon: Icon(
                  Icons.arrow_back_rounded,
                  color: ThemeService.textPrimary,
                ),
                onPressed: _handleCancel,
              ),
            title: Text(
              'create_post_title'.tr(),
              style: TextStyle(
                color: ThemeService.textPrimary,
                fontWeight: FontWeight.bold,
                fontSize: 18,
              ),
            ),
            actions: [
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: _isLoading
                    ? const Center(
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Color(0xFF1877F2),
                          ),
                        ),
                      )
                    : TextButton(
                        onPressed: _publishPost,
                        style: TextButton.styleFrom(
                          backgroundColor: const Color(0xFF1877F2),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        child: Text(
                          'btn_post_caps'.tr(),
                          style: const TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 13,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
              ),
            ],
          ),
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      GamerAvatar(
                        photoUrl: gamer?.photoUrl ?? '',
                        displayName: displayName,
                        radius: 22,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              displayName,
                              style: TextStyle(
                                color: ThemeService.textPrimary,
                                fontWeight: FontWeight.bold,
                                fontSize: 15,
                              ),
                            ),
                            Text(
                              '@$username',
                              style: const TextStyle(
                                color: Color(0xFF1877F2),
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: ThemeService.card,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: ThemeService.border),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: _selectedGame,
                            dropdownColor: ThemeService.card,
                            icon: Icon(
                              Icons.arrow_drop_down,
                              color: ThemeService.textSecondary,
                            ),
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                            ),
                            items: [
                              DropdownMenuItem(
                                value: 'mobile_games'.tr(),
                                child: Text('cat_mobile_games'.tr()),
                              ),
                              const DropdownMenuItem(
                                value: 'BGMI',
                                child: Text('BGMI'),
                              ),
                              const DropdownMenuItem(
                                value: 'Free Fire',
                                child: Text('Free Fire'),
                              ),
                              const DropdownMenuItem(
                                value: 'COD Mobile',
                                child: Text('COD Mobile'),
                              ),
                              const DropdownMenuItem(
                                value: 'PUBG PC',
                                child: Text('PUBG PC'),
                              ),
                              const DropdownMenuItem(
                                value: 'Valorant',
                                child: Text('Valorant'),
                              ),
                              const DropdownMenuItem(
                                value: 'GTA V',
                                child: Text('GTA V'),
                              ),
                            ],
                            onChanged: (v) {
                              if (v != null) setState(() => _selectedGame = v);
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextField(
                            controller: _textController,
                            autofocus: true,
                            maxLines: null,
                            minLines: 5,
                            textAlignVertical: TextAlignVertical.top,
                            style: TextStyle(
                              color: ThemeService.textPrimary,
                              fontSize: 16,
                              height: 1.4,
                            ),
                            decoration: InputDecoration(
                              hintText: 'create_post_composer_hint'.tr(),
                              hintStyle: TextStyle(
                                color: ThemeService.textSecondary,
                                fontSize: 15,
                              ),
                              border: InputBorder.none,
                            ),
                          ),
                          if (_selectedImage != null) ...[
                            const SizedBox(height: 12),
                            Stack(
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(12),
                                  child: Image.file(
                                    _selectedImage!,
                                    width: double.infinity,
                                    height: 230,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                                Positioned(
                                  top: 8,
                                  right: 8,
                                  child: GestureDetector(
                                    onTap: () =>
                                        setState(() => _selectedImage = null),
                                    child: Container(
                                      padding: const EdgeInsets.all(6),
                                      decoration: const BoxDecoration(
                                        color: Colors.black54,
                                        shape: BoxShape.circle,
                                      ),
                                      child: const Icon(
                                        Icons.close_rounded,
                                        color: Colors.white,
                                        size: 18,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Divider(color: ThemeService.border, height: 1),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        onPressed:
                            _isLoading ? null : _insertSquadRoomTemplate,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFF1877F2),
                          side: BorderSide(
                            color: const Color(0xFF1877F2).withOpacity(0.45),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        icon: const Icon(
                          Icons.meeting_room_rounded,
                          size: 17,
                        ),
                        label: const Text(
                          'Squad Room Code',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(
                          Icons.photo_library_rounded,
                          color: Color(0xFF00C853),
                        ),
                        tooltip: 'Gallery',
                        onPressed: _isLoading
                            ? null
                            : () => _pickImage(ImageSource.gallery),
                      ),
                      IconButton(
                        icon: const Icon(
                          Icons.camera_alt_rounded,
                          color: Color(0xFF1877F2),
                        ),
                        tooltip: 'Camera',
                        onPressed: _isLoading
                            ? null
                            : () => _pickImage(ImageSource.camera),
                      ),
                    ],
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