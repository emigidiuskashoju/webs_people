import 'package:webs_people/core/i18n/tr.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../../../core/errors/api_exception.dart';
import '../../../core/notifications/active_conversation.dart';
import '../../../core/notifications/notification_actions.dart';
import '../models/chat_message.dart';
import '../services/message_service.dart';
import 'chat_database.dart';
import 'chat_media_storage.dart';

class ChatRepository {
  final ChatDatabase _database;
  final MessageService _messageService;

  /// True when a failure is a connection problem (retry later) rather
  /// than the server rejecting the request (a real failure).
  bool _isOffline(Object e) {
    if (e is ApiException) return e.statusCode == null;
    return e is SocketException || e is TimeoutException;
  }
  final Uuid _uuid;

  ChatRepository({
    ChatDatabase? database,
    MessageService? messageService,
    Uuid? uuid,
  })  : _database = database ?? ChatDatabase(),
        _messageService = messageService ?? MessageService(),
        _uuid = uuid ?? const Uuid();

  Future<List<ChatMessage>> getConversation(
    String conversationId, {
    required int currentUserId,
  }) {
    return _database.getConversation(
      conversationId,
      currentUserId: currentUserId,
    );
  }

  /// Returns the unread count, last-message preview, and last
  /// message time for every conversation the current user is
  /// part of. Used by ChatsScreen to render the badges and to
  /// sort by recency.
  Future<Map<String, ConversationSummary>> getConversationSummaries({
    required int currentUserId,
  }) {
    return _database.getConversationSummaries(
      currentUserId: currentUserId,
    );
  }

  // ===================================================================
  // SEND
  // ===================================================================

  Future<ChatMessage> createAndSendMessage({
    required int senderId,
    required int recipientId,
    required String conversationId,
    required String text,
    String? replyPreview,
    String? replySender,
    String? replyType,
  }) async {
    final trimmedText = text.trim();

    if (trimmedText.isEmpty) {
      throw ApiException(tr('Message cannot be empty.'));
    }

    final localId = _uuid.v4();
    final now = DateTime.now();

    var message = ChatMessage(
      localId: localId,
      serverId: null,
      senderId: senderId,
      recipientId: recipientId,
      conversationId: conversationId,
      text: trimmedText,
      createdAt: now,
      status: MessageStatus.pending,
      isMine: true,
      replyPreview: replyPreview,
      replySender: replySender,
      replyType: replyType,
    );

    await _database.insertMessage(message);

    debugPrint(
      'SEND: queued localId=$localId '
      'sender=$senderId recipient=$recipientId',
    );

    try {
      final result = await _messageService.sendMessage(
        recipientId: recipientId,
        clientMessageId: localId,
        message: trimmedText,
        replyPreview: replyPreview,
        replySender: replySender,
        replyType: replyType,
      );

      // The server is the authority on when the message
      // was actually accepted. Align our local copy with
      // its timestamp so both sides sort identically.
      final authoritativeCreatedAt =
          result.createdAt ?? message.createdAt;

      message = message.copyWith(
        serverId: result.serverMessageId,
        status: MessageStatus.sent,
        createdAt: authoritativeCreatedAt,
      );

      await _database.updateMessage(message);

      debugPrint(
        'SEND: server accepted localId=$localId '
        'serverId=${result.serverMessageId} '
        'createdAt=${authoritativeCreatedAt.toIso8601String()} '
        'status=sent',
      );

      return message;
    } catch (e) {
      // Offline -> queue (clock) and let the outbox retry. A real
      // server error -> mark failed (red) instead of retrying forever.
      final offline = _isOffline(e);
      message = message.copyWith(
        status: offline ? MessageStatus.pending : MessageStatus.failed,
      );
      await _database.updateMessage(message);
      debugPrint('SEND: ${offline ? "queued (offline)" : "FAILED"} '
          'localId=$localId error=$e');
      return message;
    }
  }

  /// Writes into local history any replies that were sent straight
  /// from a notification (in the background), so the sender's chat
  /// shows them. The network send already happened; this only records
  /// them locally.
  Future<bool> flushNotificationReplies(int currentUserId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(kPendingOutboundKey) ?? <String>[];
      if (list.isEmpty) return false;

      var added = false;
      for (final raw in list) {
        try {
          final m = jsonDecode(raw) as Map<String, dynamic>;
          final clientId = m['client_id']?.toString() ?? '';
          if (clientId.isEmpty) continue;
          if (await _database.findByLocalId(clientId) != null) continue;

          final createdAt =
              DateTime.tryParse(m['created_at']?.toString() ?? '') ??
                  DateTime.now();
          await _database.insertMessage(ChatMessage(
            localId: clientId,
            serverId: null,
            senderId: currentUserId,
            recipientId: int.tryParse(m['recipient_id']?.toString() ?? '') ?? 0,
            conversationId: m['conversation_id']?.toString() ?? '',
            text: m['text']?.toString() ?? '',
            createdAt: createdAt,
            status: MessageStatus.sent,
            isMine: true,
          ));
          added = true;
        } catch (_) {}
      }
      await prefs.remove(kPendingOutboundKey);
      return added;
    } catch (_) {
      return false;
    }
  }

  /// Sends an image or voice note. [file] is the picked image or the
  /// recorded audio file; a persistent local copy is kept on this phone.
  Future<ChatMessage> createAndSendMediaMessage({
    required int senderId,
    required int recipientId,
    required String conversationId,
    required String type, // 'image' or 'audio'
    required File file,
    String caption = '',
    int? audioDurationMs,
    String? replyPreview,
    String? replySender,
    String? replyType,
  }) async {
    final localId = _uuid.v4();
    final now = DateTime.now();

    // Keep a lasting local copy (the picked/recorded file may be temporary).
    final bytes = await file.readAsBytes();
    final localPath = await ChatMediaStorage.instance.saveBytes(
      id: localId,
      bytes: bytes,
      type: type,
    );

    var message = ChatMessage(
      localId: localId,
      serverId: null,
      senderId: senderId,
      recipientId: recipientId,
      conversationId: conversationId,
      text: caption.trim(),
      createdAt: now,
      status: MessageStatus.pending,
      isMine: true,
      type: type,
      mediaLocalPath: localPath,
      audioDurationMs: audioDurationMs,
      replyPreview: replyPreview,
      replySender: replySender,
      replyType: replyType,
    );
    await _database.insertMessage(message);

    try {
      final upload = await _messageService.uploadMedia(File(localPath),
          type == 'image' ? 'image' : 'audio');

      final result = await _messageService.sendMessage(
        recipientId: recipientId,
        clientMessageId: localId,
        message: caption.trim(),
        type: type,
        mediaToken: upload.token,
        mediaMime: upload.mime,
        audioDurationMs: audioDurationMs,
        replyPreview: replyPreview,
        replySender: replySender,
        replyType: replyType,
      );

      message = message.copyWith(
        serverId: result.serverMessageId,
        status: MessageStatus.sent,
        mediaToken: upload.token,
        mediaMime: upload.mime,
        createdAt: result.createdAt ?? now,
      );
      await _database.updateMessage(message);
      return message;
    } catch (e) {
      final offline = _isOffline(e);
      message = message.copyWith(
        status: offline ? MessageStatus.pending : MessageStatus.failed,
      );
      await _database.updateMessage(message);
      debugPrint('SEND-MEDIA: ${offline ? "queued (offline)" : "FAILED"} '
          'localId=$localId error=$e');
      return message;
    }
  }

  // ===================================================================
  // RECEIVE
  // ===================================================================

  Future<int> receivePendingMessages({
    required int currentUserId,
  }) async {
    final pending = await _messageService.getPendingMessages();

    debugPrint(
      'RECV: fetched ${pending.length} pending messages '
      'for user $currentUserId',
    );

    var receivedCount = 0;

    for (final serverMessage in pending) {
      debugPrint(
        'RECV: serverId=${serverMessage.serverMessageId} '
        'sender=${serverMessage.senderId} '
        'recipient=${serverMessage.recipientId}',
      );

      if (serverMessage.recipientId != currentUserId) {
        debugPrint(
          'RECV: skipping serverId=${serverMessage.serverMessageId} '
          '(recipient mismatch)',
        );
        continue;
      }

      final recipientLocalId = 'recv_${serverMessage.clientMessageId}';

      final existing =
          await _database.findByLocalId(recipientLocalId);

      if (existing != null) {
        debugPrint(
          'RECV: serverId=${serverMessage.serverMessageId} '
          'already stored for recipient (status=${existing.status.name})',
        );

        if (existing.status != MessageStatus.delivered &&
            existing.status != MessageStatus.read) {
          await _database.updateMessage(
            existing.copyWith(status: MessageStatus.delivered),
          );

          debugPrint(
            'RECV: promoted serverId=${serverMessage.serverMessageId} '
            'to delivered',
          );
        }

        await _messageService.acknowledgeMessage(
          serverMessage.serverMessageId,
        );

        continue;
      }

      final conversationId = _makeConversationId(
        serverMessage.senderId,
        serverMessage.recipientId,
      );

      // For media, download the file BEFORE acknowledging — the
      // server deletes the media once the message is acknowledged.
      String? mediaLocalPath;
      if (serverMessage.type != MessageType.text &&
          serverMessage.mediaToken != null) {
        try {
          final bytes =
              await _messageService.downloadMedia(serverMessage.mediaToken!);
          if (bytes != null) {
            mediaLocalPath = await ChatMediaStorage.instance.saveBytes(
              id: recipientLocalId,
              bytes: bytes,
              type: serverMessage.type,
              mime: serverMessage.mediaMime,
            );
          }
        } catch (_) {}

        // Download failed: leave it on the server and try again next
        // poll instead of acknowledging (which would delete it).
        if (mediaLocalPath == null) {
          debugPrint(
            'RECV: media download failed for '
            'serverId=${serverMessage.serverMessageId}, will retry',
          );
          continue;
        }
      }

      final localMessage = ChatMessage(
        localId: recipientLocalId,
        serverId: serverMessage.serverMessageId,
        senderId: serverMessage.senderId,
        recipientId: serverMessage.recipientId,
        conversationId: conversationId,
        text: serverMessage.message,
        createdAt: serverMessage.createdAt,
        status: MessageStatus.delivered,
        isMine: serverMessage.senderId == currentUserId,
        type: serverMessage.type,
        mediaLocalPath: mediaLocalPath,
        mediaToken: serverMessage.mediaToken,
        mediaMime: serverMessage.mediaMime,
        audioDurationMs: serverMessage.audioDurationMs,
        replyPreview: serverMessage.replyPreview,
        replySender: serverMessage.replySender,
        replyType: serverMessage.replyType,
      );

      await _database.insertMessage(localMessage);

      debugPrint(
        'RECV: stored serverId=${serverMessage.serverMessageId} '
        'as delivered (localId=$recipientLocalId)',
      );

      await _messageService.acknowledgeMessage(
        serverMessage.serverMessageId,
      );

      receivedCount++;

      final isFromMe = serverMessage.senderId == currentUserId;

      if (!isFromMe) {
        final isViewing =
            ActiveConversation.instance.isActive(conversationId);

        if (!isViewing) {
          // No notification here. Every message already got one from
          // the push (shown by Android when the app is closed, or by
          // FcmService when it is open). Showing another one when the
          // app downloads the message was the "same notification
          // again" bug.
          debugPrint(
            'RECV: stored serverId=${serverMessage.serverMessageId} '
            '(push already notified)',
          );
        } else {
          debugPrint(
            'RECV: suppressed notification for '
            'serverId=${serverMessage.serverMessageId} '
            '(user is viewing $conversationId)',
          );
        }
      }
    }

    debugPrint('RECV: total received=$receivedCount');

    return receivedCount;
  }

  // ===================================================================
  // MARK AS READ
  // ===================================================================

  Future<void> markConversationAsRead({
    required String conversationId,
    required int currentUserId,
  }) async {
    final messages = await _database.getConversation(
      conversationId,
      currentUserId: currentUserId,
    );

    debugPrint(
      'MARK-READ: conversation=$conversationId '
      'messages=${messages.length}',
    );

    for (final message in messages) {
      if (message.isMine) continue;
      if (message.serverId == null) continue;
      if (message.status == MessageStatus.read) continue;
      if (message.status != MessageStatus.delivered) continue;

      try {
        await _messageService.markMessageRead(message.serverId!);

        await _database.updateMessage(
          message.copyWith(status: MessageStatus.read),
        );

        debugPrint(
          'MARK-READ: serverId=${message.serverId} -> read',
        );
      } catch (e) {
        debugPrint(
          'MARK-READ: FAILED for serverId=${message.serverId}: $e',
        );
      }
    }
  }

  // ===================================================================
  // SYNC READ RECEIPTS
  // ===================================================================

  Future<int> syncReadReceipts() async {
    final receipts = await _messageService.getPendingReadReceipts();

    debugPrint('SYNC-RECEIPTS: fetched ${receipts.length} receipts');

    var updatedCount = 0;

    for (final receipt in receipts) {
      final message =
          await _database.findByServerId(receipt.messageId);

      if (message != null && message.status != MessageStatus.read) {
        await _database.updateMessage(
          message.copyWith(status: MessageStatus.read),
        );
        updatedCount++;
      }

      await _messageService.acknowledgeReadReceipt(receipt.id);
    }

    debugPrint('SYNC-RECEIPTS: updated=$updatedCount');

    return updatedCount;
  }

  // ===================================================================
  // SYNC MY MESSAGES' DELIVERED / READ STATE
  // ===================================================================

  /// Updates the sender's own messages in [conversationId] to
  /// delivered (two grey ticks) or read (two blue ticks), by asking
  /// the server about the ones that are still only "sent"/"delivered".
  Future<bool> syncMessageStatuses({
    required String conversationId,
    required int currentUserId,
  }) async {
    final messages = await _database.getConversation(
      conversationId,
      currentUserId: currentUserId,
    );

    // My messages that could still be upgraded.
    final pending = messages.where((m) =>
        m.isMine &&
        m.serverId != null &&
        (m.status == MessageStatus.sent ||
            m.status == MessageStatus.delivered));

    final ids = pending.map((m) => m.serverId!).toList();
    if (ids.isEmpty) return false;

    final statuses = await _messageService.fetchMessageStatuses(ids);
    if (statuses.isEmpty) return false;

    var changed = false;
    for (final message in pending) {
      final info = statuses[message.serverId!];
      if (info == null) continue;

      MessageStatus? next;
      if (info.read && message.status != MessageStatus.read) {
        next = MessageStatus.read;
      } else if (info.delivered && message.status == MessageStatus.sent) {
        next = MessageStatus.delivered;
      }

      if (next != null) {
        await _database.updateMessage(message.copyWith(status: next));
        changed = true;
      }
    }
    return changed;
  }

  // ===================================================================
  // OUTBOX — resend queued (pending) messages when back online
  // ===================================================================

  /// Tries to send every queued message of [currentUserId] that has not
  /// reached the server yet. Safe to call repeatedly; a message that is
  /// still unsendable stays queued.
  Future<void> sendPendingMessages(int currentUserId) async {
    final pending = await _database.getPendingMessages();
    for (final m in pending) {
      if (!m.isMine) continue;
      if (m.senderId != currentUserId) continue;
      if (m.serverId != null) continue; // already accepted

      try {
        if (m.isText) {
          final result = await _messageService.sendMessage(
            recipientId: m.recipientId,
            clientMessageId: m.localId,
            message: m.text,
            replyPreview: m.replyPreview,
            replySender: m.replySender,
            replyType: m.replyType,
          );
          await _database.updateMessage(m.copyWith(
            serverId: result.serverMessageId,
            status: MessageStatus.sent,
            createdAt: result.createdAt ?? m.createdAt,
          ));
        } else {
          final path = m.mediaLocalPath;
          if (path == null || !File(path).existsSync()) continue;
          final upload = await _messageService.uploadMedia(
              File(path), m.isImage ? 'image' : 'audio');
          final result = await _messageService.sendMessage(
            recipientId: m.recipientId,
            clientMessageId: m.localId,
            message: m.text,
            type: m.type,
            mediaToken: upload.token,
            mediaMime: upload.mime,
            audioDurationMs: m.audioDurationMs,
            replyPreview: m.replyPreview,
            replySender: m.replySender,
            replyType: m.replyType,
          );
          await _database.updateMessage(m.copyWith(
            serverId: result.serverMessageId,
            status: MessageStatus.sent,
            mediaToken: upload.token,
            mediaMime: upload.mime,
            createdAt: result.createdAt ?? m.createdAt,
          ));
        }
      } catch (e) {
        if (!_isOffline(e)) {
          // The server rejected it (e.g. endpoint missing): stop the
          // endless retry and show it as failed so the user can retry.
          await _database.updateMessage(m.copyWith(status: MessageStatus.failed));
        }
        // Offline: leave queued and try again later.
      }
    }
  }

  // ===================================================================
  // RETRY
  // ===================================================================

  Future<void> retryFailedMessage(ChatMessage message) async {
    if (message.status != MessageStatus.failed) return;

    try {
      final result = await _messageService.sendMessage(
        recipientId: message.recipientId,
        clientMessageId: message.localId,
        message: message.text,
      );

      final authoritativeCreatedAt =
          result.createdAt ?? message.createdAt;

      final updated = message.copyWith(
        serverId: result.serverMessageId,
        status: MessageStatus.sent,
        isMine: true,
        createdAt: authoritativeCreatedAt,
      );

      await _database.updateMessage(updated);

      debugPrint(
        'RETRY: sent localId=${message.localId} '
        'serverId=${result.serverMessageId}',
      );
    } catch (e) {
      debugPrint('RETRY: FAILED localId=${message.localId}: $e');
    }
  }

  // ===================================================================
  // DELETE
  // ===================================================================

  Future<void> deleteMessage(ChatMessage message) async {
    debugPrint('DELETE: localId=${message.localId}');

    await _database.deleteMessage(message.localId);

    debugPrint('DELETE: removed localId=${message.localId}');
  }

  // ===================================================================
  // CONVERSATION ID
  // ===================================================================

  String createConversationId(int userA, int userB) {
    return _makeConversationId(userA, userB);
  }

  String _makeConversationId(int userA, int userB) {
    final ids = [userA, userB]..sort();
    return '${ids[0]}_${ids[1]}';
  }
}