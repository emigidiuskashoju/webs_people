import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

/// One voice-note player for the whole app (like WhatsApp):
/// - only one voice message plays at a time
/// - it keeps playing when you leave the chat; the "now playing" bar
///   lets you pause or stop it from anywhere
class VoicePlayer extends ChangeNotifier {
  VoicePlayer._() {
    _player.onDurationChanged.listen((d) {
      if (d > Duration.zero) {
        total = d;
        notifyListeners();
      }
    });
    _player.onPositionChanged.listen((p) {
      position = p;
      notifyListeners();
    });
    _player.onPlayerStateChanged.listen((s) {
      playing = s == PlayerState.playing;
      notifyListeners();
    });
    _player.onPlayerComplete.listen((_) => _finished());
  }

  static final VoicePlayer instance = VoicePlayer._();

  final AudioPlayer _player = AudioPlayer();

  /// File of the voice note that is loaded (playing or paused), or null.
  String? currentPath;

  /// Chat it belongs to, and who sent it (for the "now playing" bar).
  String? conversationId;
  String title = '';

  bool playing = false;
  Duration position = Duration.zero;
  Duration total = Duration.zero;

  bool isCurrent(String path) => currentPath == path;

  /// Play or pause [path]. Starting a new one stops the previous one.
  Future<void> toggle(
    String path, {
    int? durationMs,
    String? conversationId,
    String title = '',
  }) async {
    try {
      if (currentPath == path) {
        if (playing) {
          await _player.pause();
        } else {
          await _player.resume();
        }
        return;
      }
      if (!File(path).existsSync()) return;
      await _player.stop();
      currentPath = path;
      this.conversationId = conversationId;
      this.title = title;
      position = Duration.zero;
      total = durationMs != null
          ? Duration(milliseconds: durationMs)
          : Duration.zero;
      notifyListeners();
      await _player.play(DeviceFileSource(path));
    } catch (_) {}
  }

  Future<void> seek(String path, Duration to) async {
    if (currentPath != path) return;
    try {
      await _player.seek(to);
      position = to;
      notifyListeners();
    } catch (_) {}
  }

  /// Stop and forget the current voice note (closes the bar).
  Future<void> stop() async {
    try {
      await _player.stop();
    } catch (_) {}
    _finished();
  }

  void _finished() {
    currentPath = null;
    conversationId = null;
    title = '';
    playing = false;
    position = Duration.zero;
    total = Duration.zero;
    notifyListeners();
  }
}
