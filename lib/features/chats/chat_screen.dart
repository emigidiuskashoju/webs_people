import 'package:webs_people/core/i18n/tr.dart';
import 'dart:async';
import 'dart:io';

import 'package:firebase_analytics/firebase_analytics.dart'; // <-- ADDED
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:record/record.dart';
import 'package:flutter_contacts/flutter_contacts.dart'
    show
        Contact,
        FlutterContacts,
        Name,
        PermissionStatus,
        PermissionType,
        Phone;

import '../../core/notifications/active_conversation.dart';
import '../../core/notifications/notification_service.dart';
import '../../core/theme/webs_colors.dart';
import '../../core/widgets/cached_avatar.dart';
import '../map/map_screen.dart';
import '../map/models/location_request.dart';
import '../map/services/location_request_service.dart';
import '../presence/models/user_presence.dart';
import '../presence/presence_heartbeat.dart';
import '../presence/services/presence_service.dart';
import 'data/chat_media_storage.dart';
import 'services/outbox_service.dart';
import 'data/chat_repository.dart';
import 'models/chat_message.dart';
import 'widgets/audio_message_player.dart';
import 'widgets/image_send_screen.dart';
import 'widgets/photo_album.dart';
import 'contact_profile_screen.dart';

class ChatScreen extends StatefulWidget {
  final int currentUserId;
  final int userId;
  final String name;
  final String phoneNumber;
  final String? profilePhotoUrl;

  /// False when this person is not saved in the phone's contacts.
  /// The chat then shows their number as the title and a bar with
  /// their registered name, number and a "Save contact" button.
  final bool isSavedContact;

  /// The name they typed when registering on Webs (only used when
  /// [isSavedContact] is false).
  final String? registeredName;

  const ChatScreen({
    super.key,
    required this.currentUserId,
    required this.userId,
    required this.name,
    required this.phoneNumber,
    this.profilePhotoUrl,
    this.isSavedContact = true,
    this.registeredName,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final TextEditingController _messageController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final ChatRepository _repository = ChatRepository();
  final LocationRequestService _locationRequestService =
      LocationRequestService();
  final PresenceService _presenceService = PresenceService();

  List<ChatMessage> _messages = [];

  // The newest message is at the bottom (offset 0, the list is reversed).
  // While you read older messages we don't pull you down; new ones are
  // counted on the round "↓" button instead.
  bool _atBottom = true;
  int _newBelow = 0;
  List<LocationRequest> _locationRequests = [];
  Timer? _locationRequestTimer;
  Timer? _statusPollTimer;
  Timer? _presencePollTimer;

  UserPresence? _presence;

  // Reply + media composer state
  ChatMessage? _replyingTo;
  final ImagePicker _imagePicker = ImagePicker();
  final AudioRecorder _recorder = AudioRecorder();
  bool _isRecording = false;
  bool _sendingMedia = false;
  Duration _recordElapsed = Duration.zero;
  Timer? _recordTimer;
  String? _recordPath;

  // "Save contact" bar
  bool _savedToContacts = false;
  bool _savingContact = false;

  bool get _showSaveContactBar =>
      !widget.isSavedContact &&
      !_savedToContacts &&
      widget.phoneNumber.trim().isNotEmpty;

  /// Title of the chat: their number until saved, then their name.
  String get _title {
    if (_savedToContacts) {
      final registered = widget.registeredName?.trim() ?? '';
      if (registered.isNotEmpty) return registered;
    }
    return widget.name;
  }

  /// Set to true while we believe the remote is typing in this
  /// conversation. Updated by the presence poll.
  bool get _remoteIsTyping {
    final p = _presence;
    if (p == null) return false;
    if (!p.typing) return false;
    return p.typingInConversation == _conversationId;
  }

  /// Tracks whether we've already told the server we're typing,
  /// so we don't spam the endpoint on every keystroke.
  bool _typingSignalSent = false;
  Timer? _typingStopDebounce;

  bool _isLoading = true;
  bool _isHandlingLocationRequest = false;

  String get _conversationId {
    return _repository.createConversationId(
      widget.currentUserId,
      widget.userId,
    );
  }

  @override
  void initState() {
    super.initState();

    // --- ANALYTICS: Track chat open ---
    FirebaseAnalytics.instance.logEvent(
      name: 'screen_view',
      parameters: {'screen_name': 'main_chat'},
    );
    // ----------------------------------

    ActiveConversation.instance.enter(_conversationId);
    OutboxService.instance.start(widget.currentUserId);
    // Opening the chat clears its notifications, like WhatsApp.
    unawaited(NotificationService.instance.cancelConversation(_conversationId));

    _messageController.addListener(_onComposerChanged);
    _scrollController.addListener(_onScroll);

    _loadMessages();
    _loadLocationRequests();
    _loadPresence();

    _locationRequestTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _loadLocationRequests(silent: true),
    );
    _statusPollTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _pollIncomingAndStatuses(),
    );
    _presencePollTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _loadPresence(),
    );
  }

  @override
  void dispose() {
    ActiveConversation.instance.leave(_conversationId);

    // Tell the server we've stopped typing in this chat.
    PresenceHeartbeat.instance.setTypingConversation(null);

    _typingStopDebounce?.cancel();
    _locationRequestTimer?.cancel();
    _statusPollTimer?.cancel();
    _presencePollTimer?.cancel();

    _messageController.removeListener(_onComposerChanged);
    _recordTimer?.cancel();
    _recorder.dispose();
    _messageController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  // ===================================================================
  // Typing signal
  // ===================================================================

  void _onComposerChanged() {
    final hasText = _messageController.text.trim().isNotEmpty;

    if (hasText && !_typingSignalSent) {
      _typingSignalSent = true;
      PresenceHeartbeat.instance.setTypingConversation(_conversationId);
    }

    _typingStopDebounce?.cancel();

    _typingStopDebounce = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      if (_messageController.text.trim().isEmpty) {
        _typingSignalSent = false;
        PresenceHeartbeat.instance.setTypingConversation(null);
      }
    });
  }

  // ===================================================================
  // Presence
  // ===================================================================

  Future<void> _loadPresence() async {
    try {
      final presence = await _presenceService.getForUser(widget.userId);
      if (!mounted) return;
      setState(() => _presence = presence);
    } catch (_) {}
  }

  // ===================================================================
  // Messages
  // ===================================================================

  Future<void> _loadMessages() async {
    try {
      final messages = await _repository.getConversation(
        _conversationId,
        currentUserId: widget.currentUserId,
      );
      if (!mounted) return;
      setState(() {
        _messages = messages;
        _isLoading = false;
      });
      await _receiveMessages();
      await _markMessagesAsRead();
      await _syncReadReceipts();
    } catch (_) {
      if (!mounted) return;
      setState(() => _isLoading = false);
    }
  }

  Future<void> _receiveMessages() async {
    try {
      await _repository.receivePendingMessages(
        currentUserId: widget.currentUserId,
      );
      await _repository.flushNotificationReplies(widget.currentUserId);
      final messages = await _repository.getConversation(
        _conversationId,
        currentUserId: widget.currentUserId,
      );
      if (!mounted) return;
      _setMessages(messages);
      await _markMessagesAsRead();
      await _syncReadReceipts();
    } catch (_) {}
  }

  Future<void> _pollIncomingAndStatuses() async {
    if (!mounted) return;
    try {
      await _receiveMessages();
    } catch (_) {}
    try {
      await _refreshMessageStatuses();
    } catch (_) {}
  }

  Future<void> _refreshMessageStatuses() async {
    if (!mounted) return;
    try {
      await _repository.syncReadReceipts();
      await _repository.syncMessageStatuses(
        conversationId: _conversationId,
        currentUserId: widget.currentUserId,
      );

      final messages = await _repository.getConversation(
        _conversationId,
        currentUserId: widget.currentUserId,
      );

      if (!mounted) return;

      final changed =
          messages.length != _messages.length ||
          messages.any((m) {
            final idx = _messages.indexWhere((old) => old.localId == m.localId);
            return idx == -1 || _messages[idx].status != m.status;
          });

      if (changed) _setMessages(messages);
    } catch (_) {}
  }

  Future<void> _markMessagesAsRead() async {
    try {
      await _repository.markConversationAsRead(
        conversationId: _conversationId,
        currentUserId: widget.currentUserId,
      );
      final messages = await _repository.getConversation(
        _conversationId,
        currentUserId: widget.currentUserId,
      );
      if (!mounted) return;
      _setMessages(messages);
    } catch (_) {}
  }

  Future<void> _syncReadReceipts() async {
    try {
      final updatedCount = await _repository.syncReadReceipts();
      if (updatedCount == 0 || !mounted) return;
      final messages = await _repository.getConversation(
        _conversationId,
        currentUserId: widget.currentUserId,
      );
      if (!mounted) return;
      _setMessages(messages);
    } catch (_) {}
  }

  // ============================================================
  // REPLY + MEDIA
  // ============================================================

  ({String preview, String sender, String type})? _replyFields() {
    final r = _replyingTo;
    if (r == null) return null;
    return (
      preview: _previewFor(r),
      sender: r.isMine ? tr('You') : widget.name,
      type: r.type,
    );
  }

  /// Short preview text for a replied-to or quoted message.
  String _previewFor(ChatMessage m) {
    if (m.isImage) return m.text.trim().isNotEmpty ? m.text.trim() : tr('Photo');
    if (m.isAudio) return tr('Voice message');
    return m.text.trim();
  }

  void _startReply(ChatMessage message) {
    setState(() => _replyingTo = message);
  }

  Future<void> _reloadMessages() async {
    if (!mounted) return;
    final messages = await _repository.getConversation(
      _conversationId,
      currentUserId: widget.currentUserId,
    );
    if (!mounted) return;
    _setMessages(messages, follow: true);
  }

  Future<void> _pickAndSendImage() async {
    if (_sendingMedia) return;
    try {
      // Allow picking several photos at once.
      final picked = await _imagePicker.pickMultiImage(
        imageQuality: 70,
        maxWidth: 1600,
        maxHeight: 1600,
      );
      if (picked.isEmpty || !mounted) return;

      // Preview: swipe through the photos and add a caption to each.
      final photos = await Navigator.of(context).push<List<PickedPhoto>>(
        MaterialPageRoute(
          builder: (_) => ImageSendScreen(
            files: picked.map((x) => File(x.path)).toList(),
            recipientName: _title,
          ),
        ),
      );
      if (photos == null || photos.isEmpty || !mounted) return;

      // Only the first photo carries the reply quote.
      final reply = _replyFields();
      setState(() {
        _sendingMedia = true;
        _replyingTo = null;
      });

      for (var i = 0; i < photos.length; i++) {
        await _repository.createAndSendMediaMessage(
          senderId: widget.currentUserId,
          recipientId: widget.userId,
          conversationId: _conversationId,
          type: MessageType.image,
          file: photos[i].file,
          caption: photos[i].caption,
          replyPreview: i == 0 ? reply?.preview : null,
          replySender: i == 0 ? reply?.sender : null,
          replyType: i == 0 ? reply?.type : null,
        );
        await _reloadMessages();
      }
      Future.delayed(const Duration(milliseconds: 800), () {
        if (mounted) _refreshMessageStatuses();
      });
    } catch (_) {
      if (mounted) _snack(tr('Could not send the photo(s).'));
    } finally {
      if (mounted) setState(() => _sendingMedia = false);
    }
  }

  Future<void> _startRecording() async {
    if (_isRecording) return;
    try {
      if (!await _recorder.hasPermission()) {
        _snack(tr('Allow microphone access to record a voice message.'));
        return;
      }
      final id = DateTime.now().microsecondsSinceEpoch.toString();
      final path = await ChatMediaStorage.instance.newAudioPath('rec_$id');
      await _recorder.start(
        const RecordConfig(encoder: AudioEncoder.aacLc, numChannels: 1),
        path: path,
      );
      _recordPath = path;
      _recordElapsed = Duration.zero;
      _recordTimer?.cancel();
      _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _recordElapsed += const Duration(seconds: 1));
      });
      setState(() => _isRecording = true);
    } catch (_) {
      _snack(tr('Could not start recording.'));
    }
  }

  Future<void> _cancelRecording() async {
    _recordTimer?.cancel();
    try {
      await _recorder.stop();
    } catch (_) {}
    await ChatMediaStorage.instance.deleteIfExists(_recordPath);
    _recordPath = null;
    if (mounted) setState(() => _isRecording = false);
  }

  Future<void> _stopAndSendRecording() async {
    _recordTimer?.cancel();
    final durationMs = _recordElapsed.inMilliseconds;
    String? path;
    try {
      path = await _recorder.stop();
    } catch (_) {}
    path ??= _recordPath;
    if (mounted) setState(() => _isRecording = false);

    if (path == null || !File(path).existsSync() || durationMs < 800) {
      await ChatMediaStorage.instance.deleteIfExists(path);
      if (durationMs < 800 && mounted) _snack(tr('Hold longer to record.'));
      return;
    }

    final reply = _replyFields();
    setState(() {
      _sendingMedia = true;
      _replyingTo = null;
    });
    try {
      await _repository.createAndSendMediaMessage(
        senderId: widget.currentUserId,
        recipientId: widget.userId,
        conversationId: _conversationId,
        type: MessageType.audio,
        file: File(path),
        audioDurationMs: durationMs,
        replyPreview: reply?.preview,
        replySender: reply?.sender,
        replyType: reply?.type,
      );
      // The repository kept its own copy; drop the temp recording.
      await ChatMediaStorage.instance.deleteIfExists(path);
      await _reloadMessages();
      Future.delayed(const Duration(milliseconds: 800), () {
        if (mounted) _refreshMessageStatuses();
      });
    } catch (_) {
      if (mounted) _snack(tr('Could not send the voice message.'));
    } finally {
      if (mounted) setState(() => _sendingMedia = false);
    }
  }

  Future<void> _sendMessage() async {
    final text = _messageController.text.trim();
    if (text.isEmpty) return;

    _messageController.clear();

    final reply = _replyFields();
    setState(() => _replyingTo = null);

    // Clear the typing signal immediately after sending.
    _typingStopDebounce?.cancel();
    _typingSignalSent = false;
    PresenceHeartbeat.instance.setTypingConversation(null);

    try {
      _repository.createAndSendMessage(
        senderId: widget.currentUserId,
        recipientId: widget.userId,
        conversationId: _conversationId,
        text: text,
        replyPreview: reply?.preview,
        replySender: reply?.sender,
        replyType: reply?.type,
      );

      await Future.delayed(const Duration(milliseconds: 50));

      if (!mounted) return;

      final messages = await _repository.getConversation(
        _conversationId,
        currentUserId: widget.currentUserId,
      );

      if (!mounted) return;
      _setMessages(messages, follow: true);

      Future.delayed(const Duration(milliseconds: 800), () async {
        if (!mounted) return;
        await _refreshMessageStatuses();
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Message could not be sent.'))),
      );
    }
  }

  Future<void> _retryMessage(ChatMessage message) async {
    try {
      await _repository.retryFailedMessage(message);
      final messages = await _repository.getConversation(
        _conversationId,
        currentUserId: widget.currentUserId,
      );
      if (!mounted) return;
      _setMessages(messages);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Message could not be retried.'))),
      );
    }
  }

  // ===================================================================
  // Long-press actions: Copy / Delete
  // ===================================================================

  Future<void> _showMessageActions(ChatMessage message) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: WebsColors.surface(context),
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                child: Text(
                  _previewFor(message),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    color: WebsColors.textLight(sheetContext),
                  ),
                ),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(
                  Icons.reply,
                  color: WebsColors.primaryGreen,
                ),
                title: Text(
                  tr('Reply'),
                  style: TextStyle(
                    color: WebsColors.textDark(sheetContext),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _startReply(message);
                },
              ),
              if (message.isText)
                ListTile(
                  leading: const Icon(
                    Icons.copy_outlined,
                    color: WebsColors.primaryGreen,
                  ),
                  title: Text(
                    tr('Copy'),
                    style: TextStyle(
                      color: WebsColors.textDark(sheetContext),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: () async {
                    Navigator.of(sheetContext).pop();
                    await _copyMessage(message);
                  },
                ),
              ListTile(
                leading: const Icon(
                  Icons.delete_outline,
                  color: Colors.redAccent,
                ),
                title: Text(
                  tr('Delete'),
                  style: TextStyle(
                    color: Colors.redAccent,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  await _deleteMessage(message);
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  Future<void> _copyMessage(ChatMessage message) async {
    await Clipboard.setData(ClipboardData(text: message.text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(tr('Message copied.')),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _deleteMessage(ChatMessage message) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(tr('Delete message?')),
          content: Text(tr('This will remove the message from this device.')),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(tr('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
              child: Text(tr('Delete')),
            ),
          ],
        );
      },
    );

    if (confirm != true) return;

    try {
      await _repository.deleteMessage(message);
      if (!mounted) return;

      setState(() {
        _messages = _messages
            .where((m) => m.localId != message.localId)
            .toList();
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(tr('Message deleted.')),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(tr('Could not delete: {e}', {'e': e})),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  // ===================================================================
  // Location requests
  // ===================================================================

  Future<void> _loadLocationRequests({bool silent = false}) async {
    try {
      final requests = await _locationRequestService.getConversationRequests(
        widget.userId,
      );
      if (!mounted) return;
      setState(() => _locationRequests = requests);
    } catch (_) {
      if (silent) return;
    }
  }

  /// One tap in the top bar: ask this person for their location.
  /// No code is needed once they have sent us a message.
  Future<void> _requestLocationFromChat() async {
    if (_isHandlingLocationRequest) return;

    final pending = _locationRequests.any(
      (r) =>
          r.requesterId == widget.currentUserId &&
          (r.isPending || r.isAccepted),
    );
    if (pending) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            tr('You already have a location request with this person. Look for it in the chat.'),
          ),
        ),
      );
      return;
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Request location')),
        content: Text(
          tr('Ask {_title} to share their location with you? They will choose Accept or Deny.', {'_title': _title}),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Send request')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _isHandlingLocationRequest = true);
    try {
      await _locationRequestService.requestLocationFromUser(widget.userId);
      if (!mounted) return;
      await _loadLocationRequests(silent: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Location request sent.'))),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_cleanError(e))));
    } finally {
      if (mounted) setState(() => _isHandlingLocationRequest = false);
    }
  }

  /// Asks how long to share. Sharing stops by itself after that.
  Future<int?> _pickSharingMinutes() {
    const choices = <int, String>{
      15: '15 minutes',
      30: '30 minutes',
      60: '1 hour',
      120: '2 hours',
      480: '8 hours',
      1440: '24 hours',
    };
    return showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                tr('Share my location for how long?'),
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
            for (final entry in choices.entries)
              ListTile(
                leading: const Icon(Icons.timer_outlined),
                title: Text(tr(entry.value)),
                onTap: () => Navigator.pop(ctx, entry.key),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _acceptLocationRequest(LocationRequest request) async {
    if (_isHandlingLocationRequest) return;
    final minutes = await _pickSharingMinutes();
    if (minutes == null || !mounted) return;
    setState(() => _isHandlingLocationRequest = true);
    try {
      final updated = await _locationRequestService.acceptRequest(
        request.id,
        minutes: minutes,
      );
      if (!mounted) return;
      setState(() {
        _locationRequests = _locationRequests
            .map((item) => item.id == updated.id ? updated : item)
            .toList();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Location sharing accepted.'))),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_cleanError(e))));
    } finally {
      if (mounted) setState(() => _isHandlingLocationRequest = false);
    }
  }

  Future<void> _denyLocationRequest(LocationRequest request) async {
    if (_isHandlingLocationRequest) return;
    setState(() => _isHandlingLocationRequest = true);
    try {
      final updated = await _locationRequestService.denyRequest(request.id);
      if (!mounted) return;
      setState(() {
        _locationRequests = _locationRequests
            .map((item) => item.id == updated.id ? updated : item)
            .toList();
      });
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(tr('Location request denied.'))));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_cleanError(e))));
    } finally {
      if (mounted) setState(() => _isHandlingLocationRequest = false);
    }
  }

  String _cleanError(Object error) {
    return error.toString().replaceFirst('Exception: ', '');
  }

  // ===================================================================
  // Helpers
  // ===================================================================

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        0, // reversed list: 0 is the newest message
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final atBottom = _scrollController.offset < 150;
    if (atBottom != _atBottom) {
      setState(() {
        _atBottom = atBottom;
        if (atBottom) _newBelow = 0;
      });
    }
  }

  /// Show [messages] — but only rebuild when something really changed, and
  /// only move the list when you sent something ([follow]). Messages that
  /// arrive while you read older ones are counted on the "↓" button.
  void _setMessages(List<ChatMessage> messages, {bool follow = false}) {
    if (!mounted) return;
    final same =
        messages.length == _messages.length &&
        Iterable<int>.generate(messages.length).every((i) {
          final a = messages[i], b = _messages[i];
          return a.localId == b.localId &&
              a.status == b.status &&
              a.mediaLocalPath == b.mediaLocalPath &&
              a.text == b.text;
        });
    if (same) {
      if (follow) _scrollToBottom();
      return;
    }
    final known = _messages.map((m) => m.localId).toSet();
    final incoming = messages
        .where((m) => !m.isMine && !known.contains(m.localId))
        .length;
    setState(() {
      _messages = messages;
      if (!follow && !_atBottom && incoming > 0) _newBelow += incoming;
    });
    if (follow) _scrollToBottom();
  }

  String _formatTime(DateTime dateTime) {
    final local = dateTime.toLocal();
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  // ===================================================================
  // Location request widgets
  // ===================================================================

  Widget _buildLocationRequestCard(LocationRequest request) {
    final isIncoming = request.ownerId == widget.currentUserId;
    final isOutgoing = request.requesterId == widget.currentUserId;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: WebsColors.border(context), width: 2),
        color: WebsColors.surface(context),
        boxShadow: [
          BoxShadow(
            color: WebsColors.shadow(context),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.location_on, color: WebsColors.primaryGreen),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  tr('Location Request'),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                    color: WebsColors.textDark(context),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            isIncoming
                ? '${widget.name} is requesting your current location.'
                : isOutgoing
                ? tr('You requested {name}\'s current location.', {'name': widget.name})
                : tr('Location request'),
            style: TextStyle(color: WebsColors.textDark(context)),
          ),
          const SizedBox(height: 10),
          _buildLocationRequestStatus(request, isIncoming),
        ],
      ),
    );
  }

  Widget _buildLocationRequestStatus(LocationRequest request, bool isIncoming) {
    switch (request.status) {
      case LocationRequestStatus.pending:
        if (isIncoming) {
          return Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: _isHandlingLocationRequest
                      ? null
                      : () => _acceptLocationRequest(request),
                  style: FilledButton.styleFrom(
                    backgroundColor: WebsColors.primaryGreen,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(tr('Accept')),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton(
                  onPressed: _isHandlingLocationRequest
                      ? null
                      : () => _denyLocationRequest(request),
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: WebsColors.primaryGreen),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Text(
                    tr('Deny'),
                    style: TextStyle(color: WebsColors.primaryGreen),
                  ),
                ),
              ),
            ],
          );
        }
        return Text(
          tr('Waiting for them to accept the request...'),
          style: TextStyle(color: WebsColors.textLight(context)),
        );

      case LocationRequestStatus.accepted:
        return Row(
          children: [
            const Icon(
              Icons.check_circle,
              size: 20,
              color: WebsColors.primaryGreen,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                tr('Location sharing is active.'),
                style: TextStyle(color: WebsColors.textDark(context)),
              ),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => MapScreen(
                      currentUserId: widget.currentUserId,
                      userId: widget.userId,
                      name: widget.name,
                      otherUserPhotoUrl: widget.profilePhotoUrl,
                    ),
                  ),
                );
              },
              style: TextButton.styleFrom(
                foregroundColor: WebsColors.primaryGreen,
              ),
              child: Text(
                tr('Open Map'),
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        );

      case LocationRequestStatus.denied:
        return Text(
          tr('This location request was denied.'),
          style: TextStyle(color: WebsColors.textLight(context)),
        );

      case LocationRequestStatus.expired:
        return Text(
          tr('This location request has expired.'),
          style: TextStyle(color: WebsColors.textLight(context)),
        );
    }
  }

  // ===================================================================
  // Message widgets
  // ===================================================================

  Widget _buildReplyHeader(ChatMessage message, Color textColor) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(8, 5, 8, 5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
        border: const Border(
          left: BorderSide(color: WebsColors.primaryGreen, width: 3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            message.replySender ?? '',
            style: const TextStyle(
              color: WebsColors.primaryGreen,
              fontWeight: FontWeight.bold,
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 1),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (message.replyType == MessageType.image) ...[
                Icon(Icons.photo, size: 12, color: textColor),
                const SizedBox(width: 3),
              ] else if (message.replyType == MessageType.audio) ...[
                Icon(Icons.mic, size: 12, color: textColor),
                const SizedBox(width: 3),
              ],
              Flexible(
                child: Text(
                  message.replyPreview ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: textColor.withValues(alpha: 0.8),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBubbleContent(ChatMessage message, Color textColor) {
    if (message.isImage) {
      return _buildPhotos([message], textColor);
    }

    if (message.isAudio) {
      final path = message.mediaLocalPath;
      final hasFile = path != null && File(path).existsSync();
      if (!hasFile) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.mic, size: 18, color: textColor),
            const SizedBox(width: 6),
            Text(
              tr('Voice message'),
              style: TextStyle(color: textColor, fontSize: 15),
            ),
          ],
        );
      }
      return AudioMessagePlayer(
        filePath: path,
        durationMs: message.audioDurationMs,
        accent: WebsColors.primaryGreen,
        textColor: textColor,
        conversationId: _conversationId,
        title: message.isMine ? tr('You') : _title,
      );
    }

    return Text(message.text, style: TextStyle(color: textColor, fontSize: 16));
  }

  Widget _buildStatusIcon(MessageStatus status, {required Color color}) {
    switch (status) {
      case MessageStatus.pending:
        return Icon(Icons.schedule, size: 13, color: color);

      case MessageStatus.sent:
        return Icon(Icons.check, size: 13, color: color);

      case MessageStatus.delivered:
        return Icon(Icons.done_all, size: 13, color: color);

      case MessageStatus.read:
        return const Icon(Icons.done_all, size: 13, color: Color(0xFF25D366));

      case MessageStatus.failed:
        return const Icon(
          Icons.error_outline,
          size: 14,
          color: Colors.redAccent,
        );
    }
  }

  /// One photo or several photos together, with the caption under them.
  Widget _buildPhotos(List<ChatMessage> photos, Color textColor) {
    final caption = photos.last.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        PhotoAlbum(
          photos: photos,
          onOpen: (i) => _openPhotos(photos, i),
          onLongPress: _showMessageActions,
        ),
        if (caption.isNotEmpty) ...[
          const SizedBox(height: 6),
          SizedBox(
            width: PhotoAlbum.width,
            child: Text(
              caption,
              style: TextStyle(color: textColor, fontSize: 16),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildMessageBubble(ChatMessage message, {List<ChatMessage>? album}) {
    final isMine = message.isMine;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final bubbleColor = isMine
        ? (isDark ? const Color(0xFF2A2A2A) : const Color(0xFFE0E0E0))
        : WebsColors.softGreen(context);

    final textColor = isMine
        ? (isDark ? Colors.white : Colors.black87)
        : WebsColors.textDark(context);

    final timeColor = isMine
        ? (isDark
              ? Colors.white.withValues(alpha: 0.7)
              : Colors.black.withValues(alpha: 0.6))
        : WebsColors.textLight(context);

    return Align(
      alignment: isMine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: () => _showMessageActions(message),
        onTap: message.status == MessageStatus.failed
            ? () => _retryMessage(message)
            : null,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          padding: message.isImage
              ? const EdgeInsets.fromLTRB(4, 4, 4, 6)
              : const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          constraints: const BoxConstraints(maxWidth: 300),
          decoration: BoxDecoration(
            color: bubbleColor,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            crossAxisAlignment: isMine
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              if (message.hasReply) _buildReplyHeader(message, textColor),
              album != null
                  ? _buildPhotos(album, textColor)
                  : _buildBubbleContent(message, textColor),
              const SizedBox(height: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _formatTime(message.createdAt),
                    style: TextStyle(fontSize: 11, color: timeColor),
                  ),
                  if (isMine) ...[
                    const SizedBox(width: 5),
                    _buildStatusIcon(message.status, color: timeColor),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Round "↓" button while reading older messages; shows how many new
  /// messages arrived meanwhile.
  Widget _buildJumpToBottom() {
    return Positioned(
      right: 14,
      bottom: 12,
      child: Badge(
        isLabelVisible: _newBelow > 0,
        label: Text('$_newBelow'),
        backgroundColor: WebsColors.primaryGreen,
        child: FloatingActionButton.small(
          heroTag: 'chat_jump_bottom',
          tooltip: tr('Go to the newest message'),
          onPressed: () {
            setState(() => _newBelow = 0);
            _scrollToBottom();
          },
          backgroundColor: WebsColors.surface(context),
          foregroundColor: WebsColors.primaryGreen,
          child: const Icon(Icons.keyboard_double_arrow_down),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(30),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: WebsColors.softGreen(context),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.chat_bubble_outline,
                size: 56,
                color: WebsColors.primaryGreen,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              tr('Start your conversation'),
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: WebsColors.textDark(context),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              tr('Messages are saved on your phone and delivered securely when possible.'),
              textAlign: TextAlign.center,
              style: TextStyle(color: WebsColors.textLight(context)),
            ),
          ],
        ),
      ),
    );
  }

  // ===================================================================
  // Chat content
  // ===================================================================

  Widget _buildChatContent() {
    if (_messages.isEmpty && _locationRequests.isEmpty) {
      return _buildEmptyState();
    }

    final timeline = <_ChatTimelineItem>[
      ...groupPhotos(_messages).map(
        (group) => group.length == 1
            ? _ChatTimelineItem.message(group.first)
            : _ChatTimelineItem.album(group),
      ),
      ..._locationRequests.map(
        (request) => _ChatTimelineItem.location(request),
      ),
    ];

    timeline.sort((a, b) {
      final at = a.timestamp;
      final bt = b.timestamp;

      if (at == null && bt == null) return 0;
      if (at == null) return -1;
      if (bt == null) return 1;

      return at.compareTo(bt);
    });

    return ListView.builder(
      controller: _scrollController,
      reverse:
          true, // opens at the newest message and stays put while photos load
      padding: const EdgeInsets.only(top: 12, bottom: 12),
      itemCount: timeline.length,
      itemBuilder: (context, index) {
        final item = timeline[timeline.length - 1 - index];

        switch (item.kind) {
          case _ChatTimelineKind.message:
            final message = item.message!;

            return RepaintBoundary(
              child: _SwipeToReply(
                itemKey: message.localId,
                onReply: () => _startReply(message),
                child: _buildMessageBubble(message),
              ),
            );

          case _ChatTimelineKind.album:
            final photos = item.album!;
            return RepaintBoundary(
              child: _SwipeToReply(
                itemKey: photos.first.localId,
                onReply: () => _startReply(photos.last),
                child: _buildMessageBubble(photos.last, album: photos),
              ),
            );

          case _ChatTimelineKind.location:
            final request = item.location!;

            return RepaintBoundary(child: _buildLocationRequestCard(request));
        }
      },
    );
  }

  // ===================================================================
  // Composer
  // ===================================================================

  Widget _buildComposer() {
    if (_isRecording) return _buildRecordingBar();

    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_replyingTo != null) _buildReplyPreviewBar(),
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                IconButton(
                  tooltip: tr('Open map'),
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => MapScreen(
                          currentUserId: widget.currentUserId,
                          userId: widget.userId,
                          name: widget.name,
                          otherUserPhotoUrl: widget.profilePhotoUrl,
                        ),
                      ),
                    );
                  },
                  icon: const Icon(
                    Icons.map_outlined,
                    color: WebsColors.primaryGreen,
                  ),
                ),
                IconButton(
                  tooltip: tr('Send photo'),
                  onPressed: _sendingMedia ? null : _pickAndSendImage,
                  icon: const Icon(
                    Icons.image_outlined,
                    color: WebsColors.primaryGreen,
                  ),
                ),
                Expanded(
                  child: TextField(
                    controller: _messageController,
                    minLines: 1,
                    maxLines: 5,
                    textInputAction: TextInputAction.newline,
                    style: TextStyle(color: WebsColors.textDark(context)),
                    decoration: InputDecoration(
                      hintText: tr('Message...'),
                      hintStyle: TextStyle(
                        color: WebsColors.textLight(context),
                      ),
                      filled: true,
                      fillColor: WebsColors.softGreen(context),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: const BorderSide(
                          color: WebsColors.primaryGreen,
                          width: 2,
                        ),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
                      ),
                    ),
                    onSubmitted: (_) => _sendMessage(),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: tr('Record voice message'),
                  onPressed: _sendingMedia ? null : _startRecording,
                  icon: const Icon(Icons.mic, color: WebsColors.primaryGreen),
                ),
                IconButton(
                  tooltip: tr('Send'),
                  onPressed: _sendMessage,
                  icon: const Icon(Icons.send, color: WebsColors.primaryGreen),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecordingBar() {
    final m = _recordElapsed.inMinutes.remainder(60).toString();
    final sec = _recordElapsed.inSeconds
        .remainder(60)
        .toString()
        .padLeft(2, '0');
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Row(
          children: [
            const Icon(
              Icons.fiber_manual_record,
              color: Colors.redAccent,
              size: 16,
            ),
            const SizedBox(width: 8),
            Text(
              tr('Recording  {m}:{sec}', {'m': m, 'sec': sec}),
              style: TextStyle(color: WebsColors.textDark(context)),
            ),
            const Spacer(),
            TextButton(
              onPressed: _cancelRecording,
              child: Text(
                tr('Cancel'),
                style: TextStyle(color: Colors.redAccent),
              ),
            ),
            IconButton(
              tooltip: tr('Send voice message'),
              onPressed: _stopAndSendRecording,
              icon: const Icon(Icons.send, color: WebsColors.primaryGreen),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReplyPreviewBar() {
    final r = _replyingTo!;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
      decoration: BoxDecoration(
        color: WebsColors.softGreen(context),
        borderRadius: BorderRadius.circular(10),
        border: const Border(
          left: BorderSide(color: WebsColors.primaryGreen, width: 4),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  r.isMine ? tr('You') : widget.name,
                  style: const TextStyle(
                    color: WebsColors.primaryGreen,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    if (r.isImage) ...[
                      const Icon(Icons.photo, size: 13, color: Colors.grey),
                      const SizedBox(width: 4),
                    ] else if (r.isAudio) ...[
                      const Icon(Icons.mic, size: 13, color: Colors.grey),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: Text(
                        _previewFor(r),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: WebsColors.textLight(context),
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            icon: Icon(Icons.close, color: WebsColors.textLight(context)),
            onPressed: () => setState(() => _replyingTo = null),
          ),
        ],
      ),
    );
  }

  void _openPhotos(List<ChatMessage> photos, int index) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PhotoViewer(
          photos: photos,
          initial: index,
          senderLabel: (m) => m.isMine ? tr('You') : _title,
        ),
      ),
    );
  }

  void _openProfile() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (profileContext) => ContactProfileScreen(
          currentUserId: widget.currentUserId,
          userId: widget.userId,
          name: _title,
          phoneNumber: widget.phoneNumber,
          profilePhotoUrl: widget.profilePhotoUrl,
          registeredName: widget.registeredName,
          isSavedContact: widget.isSavedContact || _savedToContacts,
          onMessage: () =>
              Navigator.of(profileContext).pop(), // back to this chat
        ),
      ),
    );
  }

  // ===================================================================
  // App bar subtitle (online / last seen / typing)
  // ===================================================================

  Widget _buildAppBarSubtitle(Color color) {
    final label =
        _presence?.statusLabel(isTypingHere: _remoteIsTyping) ??
        widget.phoneNumber;

    final isTyping = _remoteIsTyping;

    return Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 12,
        fontStyle: isTyping ? FontStyle.italic : FontStyle.normal,
        color: isTyping ? WebsColors.primaryGreen : color,
      ),
    );
  }

  // ===================================================================
  // Build
  // ===================================================================

  // ============================================================
  // SAVE CONTACT (person not in the phone book)
  // ============================================================

  Future<void> _saveToContacts() async {
    if (_savingContact) return;
    setState(() => _savingContact = true);

    try {
      final status = await FlutterContacts.permissions.request(
        PermissionType.readWrite,
      );

      if (status != PermissionStatus.granted &&
          status != PermissionStatus.limited) {
        _snack(
          tr('Allow Webs to access your contacts in phone Settings to save this number.'),
        );
        return;
      }

      // Split "John Peter Doe" into first "John", last "Peter Doe".
      final registered = widget.registeredName?.trim() ?? '';
      final parts = registered.isEmpty
          ? <String>[]
          : registered.split(RegExp(r'\s+'));
      final first = parts.isNotEmpty ? parts.first : widget.phoneNumber;
      final last = parts.length > 1 ? parts.sublist(1).join(' ') : null;

      await FlutterContacts.create(
        Contact(
          name: Name(first: first, last: last),
          phones: [Phone(number: widget.phoneNumber)],
        ),
      );

      if (!mounted) return;
      setState(() => _savedToContacts = true);
      _snack(tr('Saved to your contacts.'));
      // The chats list notices the phone-book change by itself and
      // moves this chat in with your other contacts.
    } catch (_) {
      _snack(tr('Could not save the contact. Please try again.'));
    } finally {
      if (mounted) setState(() => _savingContact = false);
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  /// Bar above the message box: who this is and a Save button.
  Widget _buildSaveContactBar() {
    final registered = widget.registeredName?.trim() ?? '';
    final textDark = WebsColors.textDark(context);
    final textLight = WebsColors.textLight(context);

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: WebsColors.surface(context),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: WebsColors.border(context), width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.person_outline, size: 18, color: textLight),
              const SizedBox(width: 6),
              Text(
                tr('Not in your contacts'),
                style: TextStyle(fontSize: 12, color: textLight),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (registered.isNotEmpty)
            Text(
              '~ $registered',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: textDark,
              ),
            ),
          Text(
            widget.phoneNumber,
            style: TextStyle(fontSize: 14, color: textDark),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _savingContact ? null : _saveToContacts,
              icon: _savingContact
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.person_add_alt_1),
              label: Text(tr('Save contact')),
              style: FilledButton.styleFrom(
                backgroundColor: WebsColors.primaryGreen,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final appBarTextColor = isDark ? Colors.white : Colors.black87;
    final appBarSubTextColor = isDark
        ? Colors.white.withValues(alpha: 0.8)
        : Colors.black.withValues(alpha: 0.7);

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: InkWell(
          onTap: _openProfile, // tap the name or photo to see their profile
          borderRadius: BorderRadius.circular(12),
          child: Row(
            children: [
              CachedAvatar(
                photoUrl: widget.profilePhotoUrl,
                // A number would show "+" as the initial; use the name
                // they registered with instead.
                fallbackInitial:
                    (widget.registeredName?.trim().isNotEmpty ?? false)
                    ? widget.registeredName!.trim()
                    : (_title.isNotEmpty ? _title : '?'),
                radius: 20,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      _title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: appBarTextColor,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    _buildAppBarSubtitle(appBarSubTextColor),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          IconButton(
            tooltip: tr('Request location'),
            icon: const Icon(Icons.share_location),
            onPressed: _isHandlingLocationRequest
                ? null
                : _requestLocationFromChat,
          ),
        ],
      ),
      body: Column(
        children: [
          NowPlayingBar(hideForConversation: _conversationId),
          Expanded(
            child: _isLoading
                ? const Center(
                    child: CircularProgressIndicator(
                      color: WebsColors.primaryGreen,
                    ),
                  )
                : Stack(
                    children: [
                      Positioned.fill(child: _buildChatContent()),
                      if (!_atBottom) _buildJumpToBottom(),
                    ],
                  ),
          ),
          if (_showSaveContactBar) _buildSaveContactBar(),
          _buildComposer(),
        ],
      ),
    );
  }
}

// ===================================================================
// Timeline helpers
// ===================================================================

enum _ChatTimelineKind { message, album, location }

class _ChatTimelineItem {
  final _ChatTimelineKind kind;
  final ChatMessage? message;
  final List<ChatMessage>? album;
  final LocationRequest? location;

  const _ChatTimelineItem.message(this.message)
    : kind = _ChatTimelineKind.message,
      album = null,
      location = null;

  /// Several photos sent together, shown as one grid.
  const _ChatTimelineItem.album(this.album)
    : kind = _ChatTimelineKind.album,
      message = null,
      location = null;

  const _ChatTimelineItem.location(this.location)
    : kind = _ChatTimelineKind.location,
      album = null,
      message = null;

  DateTime? get timestamp {
    switch (kind) {
      case _ChatTimelineKind.message:
        return message?.createdAt;

      case _ChatTimelineKind.album:
        return album?.first.createdAt;

      case _ChatTimelineKind.location:
        return location?.createdAt;
    }
  }
}

// ===================================================================
// Swipe-to-reply (WhatsApp style): slide a message sideways to reply.
// ===================================================================

class _SwipeToReply extends StatelessWidget {
  final String itemKey;
  final Widget child;
  final VoidCallback onReply;

  const _SwipeToReply({
    required this.itemKey,
    required this.child,
    required this.onReply,
  });

  @override
  Widget build(BuildContext context) {
    return Dismissible(
      key: ValueKey('swipe_$itemKey'),
      direction: DismissDirection.startToEnd,
      dismissThresholds: const {DismissDirection.startToEnd: 0.28},
      movementDuration: const Duration(milliseconds: 180),
      confirmDismiss: (_) async {
        HapticFeedback.selectionClick();
        onReply();
        return false; // never actually dismiss — just trigger reply
      },
      background: const Padding(
        padding: EdgeInsets.only(left: 24),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Icon(Icons.reply, color: WebsColors.primaryGreen),
        ),
      ),
      child: child,
    );
  }
}
