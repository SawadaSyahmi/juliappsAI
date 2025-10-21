// lib/voice_chat_page_and_reply_service.dart
// Combines: VoiceChatPage + ReplySpeechService
//
// Requires:
//   - cloud_firestore
//   - flutter_tts
//   - video_player
//   - Your local STT service file: sst_service.dart
//
// If you use the video dialog, ensure pubspec.yaml has:
// flutter:
//   assets:
//     - assets/video/video.mp4

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:video_player/video_player.dart';

import 'sst_service.dart';

// ==========================
//  ReplySpeechService
// ==========================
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
    double rate = 0.45,   // sane defaults for FlutterTTS
    double pitch = 1.05,
    double volume = 1.0,
    // optional: override picker behaviour
    List<String>? localePreferenceOrder, // e.g., ['en-US','en-GB','ms-MY']
  }) async {
    await _tts.setLanguage(language);
    await _tts.setSpeechRate(rate);
    await _tts.setPitch(pitch);
    await _tts.setVolume(volume);
    await _tts.awaitSpeakCompletion(true);

    // Try to select a female voice sensibly.
    await _pickFemaleVoice(
      preferredLocales: localePreferenceOrder ??
          <String>[language, 'en-US', 'en-GB', 'ms-MY'],
    );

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

  /// Attempt to choose a female voice from available TTS voices.
  /// Honors `preferredLocales` ordering. Falls back gracefully if no gender field.
  Future<void> _pickFemaleVoice({required List<String> preferredLocales}) async {
    try {
      final voices = await _tts.getVoices;
      if (voices is! List) return;
      final list = voices.cast<Map>().toList();

      // Try preferred locales in order.
      for (final loc in preferredLocales) {
        final chosen = _chooseVoice(list, loc);
        if (chosen != null) {
          // FlutterTTS expects a Map<String, String> for setVoice on both iOS/Android.
          final v = <String, String>{};
          chosen.forEach((k, val) => v[k.toString()] = val?.toString() ?? '');
          await _tts.setVoice(v);
          return;
        }
      }

      // If none matched locales, try any female voice globally.
      final anyChosen = _chooseVoice(list, null);
      if (anyChosen != null) {
        final v = <String, String>{};
        anyChosen.forEach((k, val) => v[k.toString()] = val?.toString() ?? '');
        await _tts.setVoice(v);
      }
    } catch (_) {
      // If voice picking fails, default system voice will be used.
    }
  }

  /// Picks a female voice from `voices` with optional locale filter.
  /// Heuristics:
  ///  1) Prefer entries where gender == 'female'
  ///  2) Fallback: name hints for common female voices
  ///     - iOS: Samantha, Karen (en-AU), Moira (en-IE)
  ///     - Google TTS: en-US-Standard-F*, en-US-Wavenet-F*, ms-MY-Standard-A/B (Malay often A is female)
  Map<String, dynamic>? _chooseVoice(List<Map> voices, String? locale) {
    bool matchesLocale(Map v) =>
        locale == null ||
        (v['locale']?.toString().toLowerCase() ==
            locale.toLowerCase());

    bool isFemaleByField(Map v) =>
        (v['gender']?.toString().toLowerCase() == 'female');

    bool isFemaleByName(Map v) {
      final name = (v['name'] ?? '').toString().toLowerCase();
      return name.contains('samantha') ||
          name.contains('karen') ||
          name.contains('moira') ||
          name.contains('-f') || // e.g., en-US-Wavenet-F
          name.contains('female') ||
          name.contains('standard-f') ||
          name.contains('wavenet-f') ||
          // Malay common female (often A/B for ms-MY)
          (name.contains('ms-my') && (name.endsWith('-a') || name.endsWith('-b')));
    }

    // 1) exact locale + gender flag
    final a = voices.where((v) => matchesLocale(v) && isFemaleByField(v)).toList();
    if (a.isNotEmpty) return a.first.cast<String, dynamic>();

    // 2) exact locale + name hints
    final b = voices.where((v) => matchesLocale(v) && isFemaleByName(v)).toList();
    if (b.isNotEmpty) return b.first.cast<String, dynamic>();

    if (locale == null) {
      // 3) any female by gender
      final c = voices.where(isFemaleByField).toList();
      if (c.isNotEmpty) return c.first.cast<String, dynamic>();

      // 4) any by name hints
      final d = voices.where(isFemaleByName).toList();
      if (d.isNotEmpty) return d.first.cast<String, dynamic>();
    }

    return null;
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
        _lastSpokenId = id; // mark the first as seen
        if (!speakOnInitial) return; // skip speaking the initial snapshot
      }

      if (id == _lastSpokenId) return; // no change
      _lastSpokenId = id;

      if (_enabled && text.isNotEmpty) {
        await speak(text);
      }
    });
  }

  /// Generic stream (speaks each unseen doc once).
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

  void _log(Object msg) {
    debugPrint('[ReplySpeechService] $msg');
  }

  /// Watch `programm` collection for { status: 'pending', video: true }.
  /// When found:
  ///  1) Plays assets/video/video.mp4 in a dialog.
  ///  2) Immediately updates the doc to { status: 'completed', started_at: serverTimestamp } if playback started.
  void watchProgramm(
    BuildContext context, {
    String assetPath = 'assets/video/video.mp4',
  }) {
    // Cancel any existing watcher
    _programmSub?.cancel();
    bool _fired = false; // one-shot guard to avoid double triggers

    final query = FirebaseFirestore.instance
        .collection('programm')
        .where('status', isEqualTo: 'pending')
        .where('video', isEqualTo: true)
        .limit(1);

    _log('Starting programm watcher…');

    _programmSub = query.snapshots().listen(
      (snap) async {
        _log('Snapshot received: ${snap.docs.length} doc(s)');
        if (_fired) return;
        if (snap.docs.isEmpty) return;

        final doc = snap.docs.first;
        final data = doc.data();
        final status = (data['status'] ?? '').toString().toLowerCase();
        final videoFlag = data['video'] == true;

        _log('Doc ${doc.id} — status=$status, video=$videoFlag');

        if (status == 'pending' && videoFlag) {
          _fired = true; // guard
          await _programmSub?.cancel();
          _programmSub = null;

          // Ensure UI is ready (in case this fired right at initState)
          WidgetsBinding.instance.addPostFrameCallback((_) async {
            final started = await _playAssetVideoDialog(context, assetPath);

            _log('Video started=$started, updating Firestore…');
            if (started) {
              try {
                await doc.reference.update({
                  'status': 'completed',
                  'started_at': FieldValue.serverTimestamp(),
                });
                _log('Firestore updated to completed.');
              } catch (e) {
                _log('Failed to update Firestore: $e');
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Failed to update status.')),
                  );
                }
              }
            } else {
              _log('Playback did not start; keeping status as-is.');
            }
          });
        }
      },
      onError: (e, st) {
        _log('Firestore stream error: $e');
        if (e.toString().contains('FAILED_PRECONDITION')) {
          _log(
              'This query likely needs a composite index on (status, video). Create it in Firestore console.');
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content:
                    Text('Firestore index needed for programm watcher. Check logs.'),
              ),
            );
          }
        }
      },
      cancelOnError: false,
    );
  }

  Future<bool> _playAssetVideoDialog(
      BuildContext context, String assetPath) async {
    _log('Initializing VideoPlayerController for $assetPath');
    final controller = VideoPlayerController.asset(assetPath);

    try {
      await controller.initialize();
      await controller.setLooping(false);

      // Try to start playback
      await controller.play();
      bool playbackStarted = controller.value.isPlaying;
      _log(
          'Controller initialized. isPlaying=$playbackStarted, duration=${controller.value.duration}');

      if (context.mounted) {
        await showDialog<void>(
          context: context,
          barrierDismissible: true,
          builder: (_) => _VideoPlayerDialog(controller: controller),
        );
      } else {
        _log('Context not mounted; skipping dialog.');
      }

      await controller.dispose();
      return playbackStarted;
    } catch (e, st) {
      _log('Video failed to initialize/play: $e\n$st');
      try {
        await controller.dispose();
      } catch (_) {}
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Video error: $e')),
        );
      }
      return false;
    }
  }

  /// Explicit stopper for the programm watcher.
  Future<void> stopWatchingProgramm() async {
    await _programmSub?.cancel();
    _programmSub = null;
  }

  void dispose() {
    _sub?.cancel();
    _programmSub?.cancel();
  }
}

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

// ==========================
//  VoiceChatPage Widget
// ==========================
class VoiceChatPage extends StatefulWidget {
  const VoiceChatPage({super.key});

  @override
  State<VoiceChatPage> createState() => _VoiceChatPageState();
}

class _VoiceChatPageState extends State<VoiceChatPage> {
  // -------- Config --------
  static const String convId = 'as';

  // -------- Services --------
  final STTService _stt = STTService(); // Speech -> Text
  final ReplySpeechService _replySpeech =
      ReplySpeechService(); // Text -> Speech (replies)

  // -------- UI State --------
  String _partial = '';
  bool _isListening = false;
  bool _autoSend = false; // auto-send final transcript to Firestore
  bool _speakReplies = true; // auto-speak the newest reply

  // -------- Firestore --------
  final CollectionReference<Map<String, dynamic>> _messagesRef =
      FirebaseFirestore.instance.collection('messages');
  final CollectionReference<Map<String, dynamic>> _replyRef =
      FirebaseFirestore.instance.collection('reply');

  @override
  void initState() {
    super.initState();
    _setupReplySpeaker();

    // OPTIONAL: If you want to enable the programm watcher from here:
    // WidgetsBinding.instance.addPostFrameCallback((_) {
    //   _replySpeech.watchProgramm(context);
    // });
  }

  Future<void> _setupReplySpeaker() async {
    // Choose your preferred voice locale order; female voice will be picked automatically.
    await _replySpeech.init(
      language: 'en-US',
      rate: 0.45,
      pitch: 1.05,
      volume: 1.0,
      localePreferenceOrder: const ['en-US', 'en-GB', 'ms-MY'],
    );
    _replySpeech.setEnabled(_speakReplies);

    // Speak ONLY the most recent reply based on created_at
    Query<Map<String, dynamic>> query;

    try {
      query = _replyRef.orderBy('created_at', descending: true).limit(1);
    } catch (_) {
      // Fallback if some docs lack created_at (ordering may be inconsistent)
      query = _replyRef.limit(1);
    }

    // Skip reading the initial historical item; only speak on NEW updates.
    await _replySpeech.startLatest(query, speakOnInitial: false);
  }

  // -------- STT Controls --------
  Future<void> _start() async {
    try {
      final ok = await _stt.initialize();
      if (!ok) {
        _toast('Speech not available');
        return;
      }
      setState(() => _isListening = true);

      await _stt.startListening(
        onPartial: (t) => setState(() => _partial = t),
        onFinal: (t) async {
          setState(() {
            _partial = t;
            _isListening = false;
          });
          if (_autoSend) {
            await _sendTranscript(t);
          }
        },
        // localeId: 'en_US', // uncomment to force a locale
      );
    } catch (e) {
      setState(() => _isListening = false);
      _toast('STT error: $e');
    }
  }

  Future<void> _stop() async {
    await _stt.stopListening();
    setState(() => _isListening = false);
  }

  Future<void> _sendTranscript(String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    try {
      await _messagesRef.add({
        'text': t,
        'status': 'pending',
        'conv_id': convId,
        'created_at': FieldValue.serverTimestamp(),
        'source': 'voice',
      });
      _toast('Transcript sent');
      setState(() => _partial = '');
    } catch (e) {
      _toast('Send failed: $e');
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  void dispose() {
    _replySpeech.dispose();
    _stt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Julia • Voice Chat'),
        actions: [
          Row(
            children: [
              const Text('Speak replies', style: TextStyle(fontSize: 12)),
              Switch(
                value: _speakReplies,
                onChanged: (v) {
                  setState(() => _speakReplies = v);
                  _replySpeech.setEnabled(v);
                  if (!v) _replySpeech.stopSpeaking();
                },
              ),
              const SizedBox(width: 12),
              const Text('Auto-send', style: TextStyle(fontSize: 12)),
              Switch(
                value: _autoSend,
                onChanged: (v) => setState(() => _autoSend = v),
              ),
            ],
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 400),
                curve: Curves.easeOut,
                width: _isListening ? 220 : 180,
                height: _isListening ? 220 : 180,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: scheme.primary
                          .withOpacity(_isListening ? 0.45 : 0.15),
                      blurRadius: _isListening ? 40 : 16,
                      spreadRadius: _isListening ? 8 : 2,
                    ),
                  ],
                  gradient: RadialGradient(
                    colors: [
                      scheme.primary.withOpacity(0.15),
                      scheme.primaryContainer.withOpacity(0.35),
                    ],
                  ),
                ),
                child: Icon(
                  _isListening ? Icons.mic_rounded : Icons.mic_none_rounded,
                  size: 84,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(height: 20),
              Text(
                _isListening ? 'Listening… speak now' : 'Tap to start voice chat',
                style: TextStyle(fontSize: 16, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),

              if (_partial.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12.0),
                      child: Text(
                        _partial,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 16),
                      ),
                    ),
                  ),
                ),

              const SizedBox(height: 18),
              FilledButton.icon(
                icon: Icon(
                    _isListening ? Icons.stop_rounded : Icons.play_arrow_rounded),
                label: Text(_isListening ? 'Stop' : 'Start'),
                onPressed: () => _isListening ? _stop() : _start(),
              ),

              if (_partial.isNotEmpty && !_autoSend) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  icon: const Icon(Icons.send),
                  label: const Text('Send Transcript'),
                  onPressed: () => _sendTranscript(_partial),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
