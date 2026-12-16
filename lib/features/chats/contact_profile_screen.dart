import 'package:webs_people/core/i18n/tr.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/cache/profile_photo_cache.dart';
import '../../core/theme/webs_colors.dart';
import '../../core/widgets/cached_avatar.dart';
import '../presence/models/user_presence.dart';
import '../presence/services/presence_service.dart';
import 'data/chat_repository.dart';
import 'models/chat_message.dart';
import 'widgets/photo_album.dart';

/// Another person's profile: big photo, name, number, online status,
/// Message / Call, and the photos you sent each other.
class ContactProfileScreen extends StatefulWidget {
  final int currentUserId;
  final int userId;
  final String name;
  final String phoneNumber;
  final String? profilePhotoUrl;
  final String? registeredName;
  final bool isSavedContact;

  /// What "Message" does: go back to the chat, or open it.
  final VoidCallback onMessage;

  const ContactProfileScreen({
    super.key,
    required this.currentUserId,
    required this.userId,
    required this.name,
    required this.phoneNumber,
    required this.onMessage,
    this.profilePhotoUrl,
    this.registeredName,
    this.isSavedContact = true,
  });

  @override
  State<ContactProfileScreen> createState() => _ContactProfileScreenState();
}

class _ContactProfileScreenState extends State<ContactProfileScreen> {
  final ChatRepository _repository = ChatRepository();
  UserPresence? _presence;
  List<ChatMessage> _photos = [];

  String get _registered => widget.registeredName?.trim() ?? '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await PresenceService().getForUser(widget.userId);
      if (mounted) setState(() => _presence = p);
    } catch (_) {}
    try {
      final all = await _repository.getConversation(
        _repository.createConversationId(widget.currentUserId, widget.userId),
        currentUserId: widget.currentUserId,
      );
      final photos = all
          .where(
            (m) =>
                m.isImage &&
                m.mediaLocalPath != null &&
                File(m.mediaLocalPath!).existsSync(),
          )
          .toList()
          .reversed
          .toList();
      if (mounted) setState(() => _photos = photos);
    } catch (_) {}
  }

  Future<void> _openPhoto() async {
    final file = await ProfilePhotoCache.instance.get(widget.profilePhotoUrl);
    if (file == null || !mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
            title: Text(widget.name),
          ),
          body: Center(child: InteractiveViewer(child: Image.file(file))),
        ),
      ),
    );
  }

  Future<void> _call() async {
    final number = widget.phoneNumber.replaceAll(RegExp(r'[^\d+]'), '');
    if (number.isEmpty) return;
    await launchUrl(Uri.parse('tel:$number'));
  }

  Widget _action(IconData icon, String label, VoidCallback onTap) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: WebsColors.border(context), width: 1.5),
          ),
          child: Column(
            children: [
              Icon(icon, color: WebsColors.primaryGreen),
              const SizedBox(height: 6),
              Text(
                label,
                style: const TextStyle(
                  color: WebsColors.primaryGreen,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textDark = WebsColors.textDark(context);
    final textLight = WebsColors.textLight(context);
    final status = _presence?.statusLabel(isTypingHere: false);
    final hasPhoto = (widget.profilePhotoUrl ?? '').isNotEmpty;

    return Scaffold(
      appBar: AppBar(title: Text(tr('Profile'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        children: [
          Center(
            child: GestureDetector(
              onTap: hasPhoto ? _openPhoto : null,
              child: CachedAvatar(
                photoUrl: widget.profilePhotoUrl,
                fallbackInitial: _registered.isNotEmpty
                    ? _registered
                    : (widget.name.isNotEmpty ? widget.name : '?'),
                radius: 64,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            widget.name,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.bold,
              color: textDark,
            ),
          ),
          if (_registered.isNotEmpty && _registered != widget.name)
            Text(
              '~ $_registered',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: textLight),
            ),
          const SizedBox(height: 4),
          Text(
            widget.phoneNumber,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, color: textDark),
          ),
          if (status != null) ...[
            const SizedBox(height: 4),
            Text(
              status,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: _presence!.online ? WebsColors.primaryGreen : textLight,
              ),
            ),
          ],
          if (!widget.isSavedContact)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                tr('Not in your contacts'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: textLight),
              ),
            ),
          const SizedBox(height: 20),
          Row(
            children: [
              _action(Icons.chat_bubble_outline, tr('Message'), widget.onMessage),
              const SizedBox(width: 12),
              _action(Icons.call_outlined, tr('Call'), _call),
            ],
          ),
          const SizedBox(height: 24),
          Text(
            tr('Photos'),
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: textDark,
            ),
          ),
          const SizedBox(height: 8),
          if (_photos.isEmpty)
            Text(
              tr('Photos you send each other appear here.'),
              style: TextStyle(color: textLight),
            )
          else
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _photos.length,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 4,
                crossAxisSpacing: 4,
              ),
              itemBuilder: (_, i) => GestureDetector(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => PhotoViewer(
                      photos: _photos,
                      initial: i,
                      senderLabel: (m) => m.isMine ? tr('You') : widget.name,
                    ),
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.file(
                    File(_photos[i].mediaLocalPath!),
                    fit: BoxFit.cover,
                    cacheWidth: 300,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
