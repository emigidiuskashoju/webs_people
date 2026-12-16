import 'package:webs_people/core/i18n/tr.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

/// One picked photo and the caption typed for it.
class PickedPhoto {
  final File file;
  String caption;
  PickedPhoto(this.file, [this.caption = '']);
}

/// WhatsApp-style preview after picking photos: swipe through them, type a
/// caption for each one, remove or add photos, then send.
/// Pops with the list to send, or null when cancelled.
class ImageSendScreen extends StatefulWidget {
  final List<File> files;
  final String recipientName;
  final int maxPhotos;

  const ImageSendScreen({
    super.key,
    required this.files,
    required this.recipientName,
    this.maxPhotos = 30,
  });

  @override
  State<ImageSendScreen> createState() => _ImageSendScreenState();
}

class _ImageSendScreenState extends State<ImageSendScreen> {
  static const _green = Color(0xFF2E7D32);

  late final List<PickedPhoto> _photos = widget.files
      .map((f) => PickedPhoto(f))
      .toList();
  final PageController _pages = PageController();
  final TextEditingController _caption = TextEditingController();
  final ImagePicker _picker = ImagePicker();
  int _index = 0;

  @override
  void initState() {
    super.initState();
    _caption.addListener(() {
      if (_photos.isNotEmpty) _photos[_index].caption = _caption.text;
    });
  }

  @override
  void dispose() {
    _pages.dispose();
    _caption.dispose();
    super.dispose();
  }

  void _show(int i) {
    setState(() => _index = i);
    _caption.text = _photos[i].caption;
    _caption.selection = TextSelection.collapsed(offset: _caption.text.length);
  }

  void _goTo(int i) {
    _pages.animateToPage(
      i,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  void _remove() {
    if (_photos.length == 1) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _photos.removeAt(_index);
      _index = _index.clamp(0, _photos.length - 1);
    });
    _caption.text = _photos[_index].caption;
    _pages.jumpToPage(_index);
  }

  Future<void> _addMore() async {
    final room = widget.maxPhotos - _photos.length;
    if (room <= 0) return;
    final more = await _picker.pickMultiImage(
      imageQuality: 70,
      maxWidth: 1600,
      maxHeight: 1600,
    );
    if (more.isEmpty || !mounted) return;
    setState(
      () =>
          _photos.addAll(more.take(room).map((x) => PickedPhoto(File(x.path)))),
    );
    _goTo(_photos.length - 1);
  }

  void _send() {
    if (_photos.isNotEmpty) _photos[_index].caption = _caption.text;
    Navigator.of(context).pop(_photos);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        leading: IconButton(
          icon: const Icon(Icons.close),
          tooltip: tr('Cancel'),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          _photos.length > 1 ? tr('{n} of {total}', {'n': _index + 1, 'total': _photos.length}) : tr('Photo'),
          style: const TextStyle(fontSize: 16),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: tr('Remove this photo'),
            onPressed: _remove,
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: PageView.builder(
              controller: _pages,
              itemCount: _photos.length,
              onPageChanged: _show,
              itemBuilder: (_, i) => InteractiveViewer(
                child: Center(
                  child: Image.file(_photos[i].file, fit: BoxFit.contain),
                ),
              ),
            ),
          ),

          // Thumbnails (tap to jump) + add more
          SizedBox(
            height: 64,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              children: [
                for (var i = 0; i < _photos.length; i++)
                  GestureDetector(
                    onTap: () => _goTo(i),
                    child: Container(
                      width: 52,
                      margin: const EdgeInsets.only(right: 6),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: i == _index ? _green : Colors.white24,
                          width: i == _index ? 3 : 1,
                        ),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Image.file(
                              _photos[i].file,
                              fit: BoxFit.cover,
                              cacheWidth: 120,
                            ),
                            if (_photos[i].caption.trim().isNotEmpty)
                              const Positioned(
                                right: 2,
                                bottom: 2,
                                child: Icon(
                                  Icons.short_text,
                                  size: 14,
                                  color: Colors.white,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (_photos.length < widget.maxPhotos)
                  GestureDetector(
                    onTap: _addMore,
                    child: Container(
                      width: 52,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.white38),
                      ),
                      child: const Icon(
                        Icons.add_photo_alternate_outlined,
                        color: Colors.white,
                      ),
                    ),
                  ),
              ],
            ),
          ),

          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              tr('To {recipientName}', {'recipientName': widget.recipientName}),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ),

          // Caption + send
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _caption,
                      minLines: 1,
                      maxLines: 4,
                      textCapitalization: TextCapitalization.sentences,
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        hintText: tr('Add a caption…'),
                        hintStyle: const TextStyle(color: Colors.white60),
                        filled: true,
                        fillColor: Colors.white12,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(24),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FloatingActionButton(
                    heroTag: 'send_photos',
                    onPressed: _send,
                    backgroundColor: _green,
                    foregroundColor: Colors.white,
                    tooltip: tr('Send'),
                    child: const Icon(Icons.send),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
