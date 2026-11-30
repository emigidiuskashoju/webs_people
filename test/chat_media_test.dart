import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:convert';
import 'package:webs_people/features/chats/models/chat_message.dart';
import 'package:webs_people/features/chats/widgets/audio_message_player.dart';
import 'package:webs_people/features/chats/widgets/image_send_screen.dart';
import 'package:webs_people/features/chats/widgets/photo_album.dart';

ChatMessage photo(String id, {int minute = 0, bool mine = true, String caption = '', String? path, bool reply = false}) {
  return ChatMessage(
    localId: id,
    serverId: null,
    senderId: mine ? 1 : 2,
    recipientId: mine ? 2 : 1,
    conversationId: '1_2',
    text: caption,
    createdAt: DateTime(2026, 11, 30, 10, minute),
    status: MessageStatus.read,
    isMine: mine,
    type: MessageType.image,
    mediaLocalPath: path,
    replyPreview: reply ? 'hi' : null,
  );
}

ChatMessage text(String id, {int minute = 0}) => ChatMessage(
      localId: id,
      serverId: null,
      senderId: 1,
      recipientId: 2,
      conversationId: '1_2',
      text: 'hello',
      createdAt: DateTime(2026, 11, 30, 10, minute),
      status: MessageStatus.read,
      isMine: true,
    );

void main() {
  group('Photos sent together become one album', () {
    test('consecutive photos from the same person are grouped', () {
      final g = groupPhotos([photo('a'), photo('b'), photo('c'), photo('d', minute: 1)]);
      expect(g.length, 1);
      expect(g.first.map((m) => m.localId), ['a', 'b', 'c', 'd']);
    });

    test('a caption on the last photo stays in the album', () {
      final g = groupPhotos([photo('a'), photo('b', caption: 'New shoes')]);
      expect(g.length, 1);
    });

    test('a caption in the middle, another sender, a text, a reply or a long pause start a new group', () {
      expect(groupPhotos([photo('a', caption: 'x'), photo('b')]).length, 2);
      expect(groupPhotos([photo('a'), photo('b', mine: false)]).length, 2);
      expect(groupPhotos([photo('a'), text('t'), photo('b')]).length, 3);
      expect(groupPhotos([photo('a'), photo('b', reply: true)]).length, 2);
      expect(groupPhotos([photo('a'), photo('b', minute: 5)]).length, 2);
    });
  });

  group('Album grid', () {
    late Directory dir;
    late List<String> files;

    setUpAll(() {
      dir = Directory.systemTemp.createTempSync('webs_album');
      // a tiny valid PNG (1x1 pixel)
      final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==');
      files = [for (var i = 0; i < 6; i++) (File('${dir.path}/p$i.png')..writeAsBytesSync(png)).path];
    });
    tearDownAll(() => dir.deleteSync(recursive: true));

    Future<void> pumpAlbum(WidgetTester tester, int n, {void Function(int)? onOpen}) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: RepaintBoundary(
              child: PhotoAlbum(
                photos: [for (var i = 0; i < n; i++) photo('p$i', path: files[i])],
                onOpen: onOpen ?? (_) {},
                onLongPress: (_) {},
              ),
            ),
          ),
        ),
      ));
    }

    testWidgets('6 photos: a 2x2 grid with +2 on the last tile, same size every time', (tester) async {
      await pumpAlbum(tester, 6);
      expect(find.byType(Image), findsNWidgets(4));
      expect(find.text('+2'), findsOneWidget);
      expect(tester.getSize(find.byType(PhotoAlbum)), const Size(PhotoAlbum.width, PhotoAlbum.width));
    });

    testWidgets('2 and 3 photos have their own layouts; tapping opens the right photo', (tester) async {
      await pumpAlbum(tester, 2);
      expect(find.byType(Image), findsNWidgets(2));
      int? opened;
      await pumpAlbum(tester, 3, onOpen: (i) => opened = i);
      expect(find.byType(Image), findsNWidgets(3));
      await tester.tap(find.byType(Image).at(2));
      expect(opened, 2);
    });

    testWidgets('caption screen: each photo keeps its own caption', (tester) async {
      List<PickedPhoto>? sent;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  sent = await Navigator.of(context).push<List<PickedPhoto>>(MaterialPageRoute(
                    builder: (_) => ImageSendScreen(files: files.take(3).map(File.new).toList(), recipientName: 'Amina'),
                  ));
                },
                child: const Text('pick'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('pick'));
      await tester.pumpAndSettle();
      expect(find.text('1 of 3'), findsOneWidget);
      expect(find.text('To Amina'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Red one');
      await tester.drag(find.byType(PageView), const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(find.text('2 of 3'), findsOneWidget);
      expect(find.text('Red one'), findsNothing); // the 2nd photo has its own empty caption
      await tester.enterText(find.byType(TextField), 'Green one');

      // remove the 2nd photo, then send
      await tester.tap(find.byTooltip('Remove this photo'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Send'));
      await tester.pumpAndSettle();

      expect(sent!.length, 2);
      expect(sent![0].caption, 'Red one');
      expect(sent![1].caption, '');
      expect(sent![1].file.path, files[2]);
    });
  });

  testWidgets('now-playing bar is hidden when no voice note is playing', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: NowPlayingBar())));
    expect(find.textContaining('Voice message'), findsNothing);
  });
}
