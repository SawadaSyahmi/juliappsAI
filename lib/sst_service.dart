// lib/stt_service.dart
import 'dart:async';
import 'package:speech_to_text/speech_to_text.dart' as stt;

typedef STTPartialCallback = void Function(String partialText);
typedef STTFinalCallback = void Function(String finalText);

class STTService {
  final stt.SpeechToText _speech = stt.SpeechToText();
  bool _available = false;
  bool get isAvailable => _available;
  bool get isListening => _speech.isListening;

  Future<bool> initialize() async {
    if (_available) return true;
    _available = await _speech.initialize(
      onError: (e) => _lastError = e.errorMsg,
      onStatus: (s) => _lastStatus = s,
    );
    return _available;
  }

  String? _lastError;
  String? _lastStatus;
  String? get lastError => _lastError;
  String? get lastStatus => _lastStatus;

  /// Start listening. Sends partial & final texts via callbacks.
  Future<void> startListening({
    STTPartialCallback? onPartial,
    required STTFinalCallback onFinal,
    String localeId = '',
    Duration listenFor = const Duration(seconds: 60),
    Duration pauseFor  = const Duration(seconds: 3),
  }) async {
    if (!_available) {
      final ok = await initialize();
      if (!ok) throw StateError('STT not available: $_lastError');
    }

    await _speech.listen(
      onResult: (res) {
        final text = res.recognizedWords.trim();
        if (text.isEmpty) return;

        if (res.finalResult) {
          onFinal(text);
        } else {
          onPartial?.call(text);
        }
      },
      listenFor: listenFor,
      pauseFor: pauseFor,
      partialResults: true,
      cancelOnError: true,
      localeId: localeId.isEmpty ? null : localeId,
      listenMode: stt.ListenMode.confirmation,
    );
  }

  Future<void> stopListening() => _speech.stop();
  Future<void> cancel() => _speech.cancel();

  void dispose() {
    // speech_to_text has no dispose, but keep for symmetry
  }
}
