import 'package:webs_people/core/i18n/tr.dart';
import 'package:flutter/material.dart';

import '../services/voice_player.dart';

/// A compact voice-note player: play/pause, a seek bar and the time.
/// The sound itself is played by [VoicePlayer], so it keeps going after
/// the chat is closed.
class AudioMessagePlayer extends StatelessWidget {
  final String filePath;
  final int? durationMs;
  final Color accent;
  final Color textColor;

  /// Chat and sender, shown in the "now playing" bar.
  final String? conversationId;
  final String title;

  const AudioMessagePlayer({
    super.key,
    required this.filePath,
    required this.durationMs,
    required this.accent,
    required this.textColor,
    this.conversationId,
    this.title = '',
  });

  @override
  Widget build(BuildContext context) {
    final player = VoicePlayer.instance;
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final mine = player.isCurrent(filePath);
        final playing = mine && player.playing;
        final total = mine && player.total > Duration.zero
            ? player.total
            : Duration(milliseconds: durationMs ?? 0);
        final position = mine ? player.position : Duration.zero;
        final totalMs = total.inMilliseconds;
        final value = totalMs == 0
            ? 0.0
            : (position.inMilliseconds / totalMs).clamp(0.0, 1.0);
        final shown = mine && position > Duration.zero ? position : total;

        return SizedBox(
          width: 210,
          child: Row(
            children: [
              GestureDetector(
                onTap: () => player.toggle(
                  filePath,
                  durationMs: durationMs,
                  conversationId: conversationId,
                  title: title,
                ),
                child: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: accent,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    playing ? Icons.pause : Icons.play_arrow,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: 18,
                      child: SliderTheme(
                        data: SliderThemeData(
                          trackHeight: 3,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 6,
                          ),
                          overlayShape: const RoundSliderOverlayShape(
                            overlayRadius: 12,
                          ),
                          activeTrackColor: accent,
                          inactiveTrackColor: accent.withValues(alpha: 0.25),
                          thumbColor: accent,
                        ),
                        child: Slider(
                          value: value,
                          onChanged: (v) {
                            if (!mine || totalMs == 0) return;
                            player.seek(
                              filePath,
                              Duration(milliseconds: (v * totalMs).round()),
                            );
                          },
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        Icon(Icons.mic, size: 13, color: textColor),
                        const SizedBox(width: 4),
                        Text(
                          fmtDuration(shown),
                          style: TextStyle(fontSize: 11, color: textColor),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

String fmtDuration(Duration d) {
  final m = d.inMinutes.remainder(60).toString();
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$m:$s';
}

/// Small bar shown while a voice note plays outside its own chat:
/// who sent it, play/pause, progress and a close button.
class NowPlayingBar extends StatelessWidget {
  /// Hide the bar while inside this chat (its own bubble shows the player).
  final String? hideForConversation;

  const NowPlayingBar({super.key, this.hideForConversation});

  @override
  Widget build(BuildContext context) {
    final player = VoicePlayer.instance;
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final path = player.currentPath;
        if (path == null ||
            (hideForConversation != null &&
                player.conversationId == hideForConversation)) {
          return const SizedBox.shrink();
        }
        final totalMs = player.total.inMilliseconds;
        final value = totalMs == 0
            ? 0.0
            : (player.position.inMilliseconds / totalMs).clamp(0.0, 1.0);
        const green = Color(0xFF2E7D32);
        return Material(
          color: Theme.of(context).colorScheme.surface,
          elevation: 3,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LinearProgressIndicator(
                value: value,
                minHeight: 2,
                color: green,
                backgroundColor: green.withValues(alpha: 0.15),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
                child: Row(
                  children: [
                    const Icon(Icons.mic, color: green, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        player.title.isNotEmpty
                            ? tr('Voice message · {title}', {'title': player.title})
                            : tr('Voice message'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Text(
                      fmtDuration(player.position),
                      style: const TextStyle(fontSize: 12),
                    ),
                    IconButton(
                      tooltip: player.playing ? tr('Pause') : tr('Play'),
                      icon: Icon(
                        player.playing
                            ? Icons.pause_circle_filled
                            : Icons.play_circle_filled,
                        color: green,
                        size: 30,
                      ),
                      onPressed: () => player.toggle(path),
                    ),
                    IconButton(
                      tooltip: tr('Stop'),
                      icon: const Icon(Icons.close),
                      onPressed: player.stop,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
