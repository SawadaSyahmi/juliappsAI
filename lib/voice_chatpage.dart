// voice_chat_page.dart (or inside main.dart)
// Requires: stt_service.dart, reply_speech_service.dart

import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'sst_service.dart';
import 'reply_speech_service.dart';

class VoiceChatPage extends StatefulWidget {
  const VoiceChatPage({super.key});

  @override
  State<VoiceChatPage> createState() => _VoiceChatPageState();
}

class _VoiceChatPageState extends State<VoiceChatPage> {
  // -------- Config --------
  static const String convId = 'as';

  // -------- Services --------
  final STTService _stt = STTService();                 // Speech -> Text
  final ReplySpeechService _replySpeech = ReplySpeechService(); // Text -> Speech (replies)

  // -------- UI State --------
  String _partial = '';
  bool _isListening = false;
  bool _autoSend = true;      // auto-send final transcript to Firestore
  bool _speakReplies = true;  // auto-speak the newest reply

  // -------- Firestore --------
  final CollectionReference<Map<String, dynamic>> _messagesRef =
      FirebaseFirestore.instance.collection('messages');
  final CollectionReference<Map<String, dynamic>> _replyRef =
      FirebaseFirestore.instance.collection('reply');

  @override
  void initState() {
    super.initState();
    _setupReplySpeaker();
  }

  Future<void> _setupReplySpeaker() async {
    // Choose your preferred voice: 'en-US', 'en-GB', 'ms-MY', etc.
    await _replySpeech.init(language: 'en-US', rate: 0.45, pitch: 1.0);
    _replySpeech.setEnabled(_speakReplies);

    // Speak ONLY the most recent reply based on created_at
    // Assumes each reply doc has { text: string, created_at: serverTimestamp }
    Query<Map<String, dynamic>> query;

    try {
      query = _replyRef
          .orderBy('created_at', descending: true)
          .limit(1);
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
                      color: scheme.primary.withOpacity(_isListening ? 0.45 : 0.15),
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
                icon: Icon(_isListening ? Icons.stop_rounded : Icons.play_arrow_rounded),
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
