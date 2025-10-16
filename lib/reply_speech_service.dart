// lib/reply_speech_service.dart
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:video_player/video_player.dart';

class ReplySpeechService {
  // -------- TTS --------
  final FlutterTts _tts = FlutterTts();
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _sub;

  // -------- Firestore watcher for `programm` --------
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _programmSub;

  bool _enabled = true;
  String? _lastSpokenId;
  bool _initialized = false;

  bool get enabled => _enabled;

  Future<void> init({
    String language = 'en-US',
    double rate = 1.85,
    double pitch = 1.0,
    double volume = 1.0,
  }) async {
    await _tts.setLanguage(language);
    await _tts.setSpeechRate(rate);
    await _tts.setPitch(pitch);
    await _tts.setVolume(volume);
    await _tts.awaitSpeakCompletion(true);

    // iOS only; wrap to avoid errors on other platforms
    try {
      await _tts.setIosAudioCategory(
        IosTextToSpeechAudioCategory.playAndRecord,
        [
          IosTextToSpeechAudioCategoryOptions.defaultToSpeaker,
          IosTextToSpeechAudioCategoryOptions.allowBluetooth,
        ],
        IosTextToSpeechAudioMode.voicePrompt,
      );
    } catch (_) {}
  }

  /// Speak ONLY the latest document in the query (use orderBy('created_at', desc).limit(1)).
  /// By default, skip the initial historical doc and speak only on NEW updates.
  Future<void> startLatest(
    Query<Map<String, dynamic>> query, {
    bool speakOnInitial = false,
  }) async {
    await stop();
    _initialized = false;

    _sub = query.snapshots().listen((snap) async {
      if (snap.docs.isEmpty) return;

      final latest = snap.docs.first; // newest due to desc + limit(1)
      final id = latest.id;
      final data = latest.data();
      final text = (data['text'] ?? '').toString().trim();

      if (!_initialized) {
        _initialized = true;
        _lastSpokenId = id;          // mark the first as seen
        if (!speakOnInitial) return; // skip speaking the initial snapshot
      }

      if (id == _lastSpokenId) return; // no change
      _lastSpokenId = id;

      if (_enabled && text.isNotEmpty) {
        await speak(text);
      }
    });
  }

  /// Generic stream (speaks each unseen doc once). Not used by your page, but handy to keep.
  Future<void> start(Query<Map<String, dynamic>> query) async {
    await stop();
    final seen = <String>{};
    _sub = query.snapshots().listen((snap) async {
      for (final doc in snap.docs) {
        if (seen.contains(doc.id)) continue;
        seen.add(doc.id);
        final text = (doc.data()['text'] ?? '').toString().trim();
        if (_enabled && text.isNotEmpty) {
          await speak(text);
        }
      }
    });
  }

  Future<void> speak(String text) async {
    if (text.trim().isEmpty) return;
    await _tts.speak(text);
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
  }

  Future<void> stopSpeaking() async {
    await _tts.stop();
  }

  void setEnabled(bool value) {
    _enabled = value;
  }

  // =======================
  //  PROGRAMM WATCH + VIDEO
  // =======================

  /// Watch `programm` collection for a doc with { status: 'pending', video: true }.
  /// When found, this:
  ///  1) Plays assets/video/video.mp4 in a dialog.
  ///  2) Immediately updates the doc to { status: 'completed', started_at: serverTimestamp }.
  ///
  /// Usage:
  ///   ReplySpeechService().watchProgramm(context);
  void watchProgramm(
    BuildContext context, {
    String assetPath = 'assets/video/video.mp4',
  }) {
    _programmSub?.cancel();

    final query = FirebaseFirestore.instance
        .collection('programm')
        .where('status', isEqualTo: 'pending')
        .where('video', isEqualTo: true)
        .limit(1);

    _programmSub = query.snapshots().listen((snap) async {
      if (snap.docs.isEmpty) return;

      final doc = snap.docs.first;
      final data = doc.data();

      final status = (data['status'] ?? '').toString().toLowerCase();
      final video = data['video'] == true;

      if (status == 'pending' && video) {
        // Stop watching to prevent duplicate triggers
        _programmSub?.cancel();
        _programmSub = null;

        // Play video (await until playback has at least started)
        final started = await _playAssetVideoDialog(context, assetPath);

        // If playback started, mark as completed right away
        if (started) {
          await doc.reference.update({
            'status': 'completed',
            'started_at': FieldValue.serverTimestamp(),
          });
        }

        // Optionally resume watching if further triggers are expected:
        // watchProgramm(context, assetPath: assetPath);
      }
    });
  }

  /// Stop watching `programm`.
  void stopWatchingProgramm() {
    _programmSub?.cancel();
    _programmSub = null;
  }

  /// Opens a dialog that autoplays a video asset. Returns true once playback has started.
  Future<bool> _playAssetVideoDialog(BuildContext context, String assetPath) async {
    final controller = VideoPlayerController.asset(assetPath);

    try {
      await controller.initialize();
      await controller.setLooping(false);

      // Start playback first; if this succeeds, we consider "started"
      await controller.play();
      bool playbackStarted = controller.value.isPlaying;

      // Show a simple dialog with the player; user can close anytime.
      if (context.mounted) {
        await showDialog<void>(
          context: context,
          barrierDismissible: true,
          builder: (_) {
            return _VideoPlayerDialog(controller: controller);
          },
        );
      }

      await controller.dispose();
      return playbackStarted;
    } catch (e) {
      try {
        await controller.dispose();
      } catch (_) {}
      return false;
    }
  }

  void dispose() {
    _sub?.cancel();
    _programmSub?.cancel();
  }
}

/// Simple dialog that shows the VideoPlayer and a play/pause FAB.
class _VideoPlayerDialog extends StatefulWidget {
  final VideoPlayerController controller;
  const _VideoPlayerDialog({required this.controller});

  @override
  State<_VideoPlayerDialog> createState() => _VideoPlayerDialogState();
}

class _VideoPlayerDialogState extends State<_VideoPlayerDialog> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTick);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTick);
    super.dispose();
  }

  void _onTick() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final isReady = widget.controller.value.isInitialized;
    final isPlaying = widget.controller.value.isPlaying;
    final aspect = isReady ? widget.controller.value.aspectRatio : 16 / 9;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: Stack(
        alignment: Alignment.bottomRight,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 64),
            child: AspectRatio(
              aspectRatio: aspect,
              child: isReady
                  ? VideoPlayer(widget.controller)
                  : const Center(child: CircularProgressIndicator()),
            ),
          ),
          // Controls
          Padding(
            padding: const EdgeInsets.all(12.0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FloatingActionButton(
                  mini: true,
                  onPressed: () {
                    if (isPlaying) {
                      widget.controller.pause();
                    } else {
                      widget.controller.play();
                    }
                    setState(() {});
                  },
                  child: Icon(isPlaying ? Icons.pause : Icons.play_arrow),
                ),
                const SizedBox(width: 8),
                FloatingActionButton(
                  mini: true,
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: const Icon(Icons.close),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/*
Notes:
1) Ensure you have the video asset in your project:
   - File: assets/video/video.mp4
   - pubspec.yaml:
     flutter:
       assets:
         - assets/video/video.mp4

2) Usage from any widget:
   final _replySpeech = ReplySpeechService();
   @override
   void initState() {
     super.initState();
     // Optional: initialize TTS if you also use speech features
     _replySpeech.init();
     // Start watching the programm collection and auto-play the video on trigger
     _replySpeech.watchProgramm(context);
   }

   @override
   void dispose() {
     _replySpeech.stopWatchingProgramm();
     _replySpeech.dispose();
     super.dispose();
   }
*/
