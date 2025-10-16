// lib/reply_speech_service.dart
import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_tts/flutter_tts.dart';

class ReplySpeechService {
  final FlutterTts _tts = FlutterTts();
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _sub;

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

  void dispose() {
    _sub?.cancel();
  }
}
