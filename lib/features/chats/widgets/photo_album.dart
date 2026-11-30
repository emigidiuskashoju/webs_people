import 'dart:io';

import 'package:flutter/material.dart';

import '../models/chat_message.dart';

/// Photos sent one after another by the same person are shown together
/// in one grid bubble, like a WhatsApp album.
///
/// Rules: same sender, at most 2 minutes apart, no reply quote after the
/// first photo, and a caption only on the last photo (it is shown under
/// the grid). A photo with its own caption in the middle starts a new album.
List<List<ChatMessage>> groupPhotos(List<ChatMessage> messages) {
  final groups = <List<ChatMessage>>[];
  for (final m in messages) {
    final last = groups.isNotEmpty ? groups.last : null;
    final prev = last?.last;
    final joins =
        prev != null &&
        m.isImage &&
        prev.isImage &&
        prev.isMine == m.isMine &&
        prev.senderId == m.senderId &&
        prev.text.trim().isEmpty && // a caption closes the album
        !m.hasReply &&
        m.createdAt.difference(prev.createdAt).abs() <=
            const Duration(minutes: 2);
    if (joins) {
      last!.add(m);
    } else {
      groups.add([m]);
    }
  }
  return groups;
}

bool _hasFile(ChatMessage m) =>
    m.mediaLocalPath != null && File(m.mediaLocalPath!).existsSync();

/// A single photo or a grid of photos inside a chat bubble.
/// Every photo has a fixed size, so the chat doesn't jump while photos load.
class PhotoAlbum extends StatelessWidget {
  final List<ChatMessage> photos;
  final void Function(int index) onOpen;
  final void Function(ChatMessage photo) onLongPress;

  const PhotoAlbum({
    super.key,
    required this.photos,
    required this.onOpen,
    required this.onLongPress,
  });

  static const double width = 240;
  static const double gap = 3;

  Widget _tile(int i, double w, double h, {int more = 0}) {
    final m = photos[i];
    return GestureDetector(
      onTap: () => onOpen(i),
      onLongPress: () => onLongPress(m),
      child: SizedBox(
        width: w,
        height: h,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _hasFile(m)
                ? Image.file(
                    File(m.mediaLocalPath!),
                    fit: BoxFit.cover,
                    cacheWidth: (w * 3).round(),
                    gaplessPlayback: true,
                  )
                : Container(
                    color: Colors.black12,
                    child: const Icon(
                      Icons.photo,
                      size: 36,
                      color: Colors.grey,
                    ),
                  ),
            if (more > 0)
              Container(
                color: Colors.black54,
                alignment: Alignment.center,
                child: Text(
                  '+$more',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 26,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const half = (width - gap) / 2;
    final n = photos.length;
    Widget grid;
    if (n == 1) {
      grid = _tile(0, width, 260);
    } else if (n == 2) {
      grid = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _tile(0, half, 170),
          const SizedBox(width: gap),
          _tile(1, half, 170),
        ],
      );
    } else if (n == 3) {
      grid = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _tile(0, width, 160),
          const SizedBox(height: gap),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _tile(1, half, half),
              const SizedBox(width: gap),
              _tile(2, half, half),
            ],
          ),
        ],
      );
    } else {
      grid = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _tile(0, half, half),
              const SizedBox(width: gap),
              _tile(1, half, half),
            ],
          ),
          const SizedBox(height: gap),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _tile(2, half, half),
              const SizedBox(width: gap),
              _tile(3, half, half, more: n - 4),
            ],
          ),
        ],
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(width: width, child: grid),
    );
  }
}

/// Full-screen viewer: swipe between the photos of an album, pinch to zoom.
class PhotoViewer extends StatefulWidget {
  final List<ChatMessage> photos;
  final int initial;
  final String Function(ChatMessage m)? senderLabel;

  const PhotoViewer({
    super.key,
    required this.photos,
    this.initial = 0,
    this.senderLabel,
  });

  @override
  State<PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<PhotoViewer> {
  late final PageController _pages = PageController(
    initialPage: widget.initial,
  );
  late int _index = widget.initial;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.photos[_index];
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(
          widget.photos.length > 1
              ? '${widget.senderLabel?.call(current) ?? ''}  ${_index + 1} / ${widget.photos.length}'
                    .trim()
              : widget.senderLabel?.call(current) ?? '',
          style: const TextStyle(fontSize: 16),
        ),
      ),
      body: Stack(
        children: [
          PageView.builder(
            controller: _pages,
            itemCount: widget.photos.length,
            onPageChanged: (i) => setState(() => _index = i),
            itemBuilder: (_, i) {
              final m = widget.photos[i];
              return InteractiveViewer(
                child: Center(
                  child: _hasFile(m)
                      ? Image.file(File(m.mediaLocalPath!))
                      : const Icon(
                          Icons.photo,
                          size: 64,
                          color: Colors.white38,
                        ),
                ),
              );
            },
          ),
          if (current.text.trim().isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                color: Colors.black54,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
                child: Text(
                  current.text,
                  style: const TextStyle(color: Colors.white, fontSize: 15),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
