// lib/program_trigger_service.dart
import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';

typedef VideoTrigger = Future<void> Function(
  DocumentSnapshot<Map<String, dynamic>> doc,
);

class ProgramTriggerService {
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _sub;
  bool _initialized = false;
  final _seen = <String>{}; // guards against duplicates by doc.id

  Future<void> startLatest(
    Query<Map<String, dynamic>> query, {
    required VideoTrigger onVideoTrigger,
    bool triggerOnInitial = false,
  }) async {
    await stop();
    _initialized = false;

    _sub = query.snapshots().listen((snap) async {
      if (!_initialized) {
        _initialized = true;
        if (!triggerOnInitial) return;
      }

      for (final change in snap.docChanges) {
        if (change.type != DocumentChangeType.added) continue;

        final doc = change.doc;
        if (_seen.contains(doc.id)) continue;  // dedupe
        _seen.add(doc.id);

        final data = doc.data();
        if (data == null) continue;

        final isVideo = data['video'] == true;
        final status  = (data['status'] ?? '').toString().toLowerCase();

        if (isVideo && status == 'pending') {
          await onVideoTrigger(doc);
        }
      }
    });
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    _seen.clear();
  }

  void dispose() {
    _sub?.cancel();
  }
}
