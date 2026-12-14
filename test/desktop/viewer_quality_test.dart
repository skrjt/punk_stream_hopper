import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/desktop/desktop_client_session.dart';
import 'package:punk_stream_hopper/desktop/viewer_quality.dart';
import 'package:stream_core/stream_core.dart';

void main() {
  group('$ViewerQuality', () {
    const manual = (width: 1920, height: 1080, fps: 60);
    const background = (width: 1280, height: 720, fps: 15);
    late _Session session;
    late ViewerQuality quality;
    late int changes;

    setUp(() {
      session = _Session();
      changes = 0;
      quality = ViewerQuality(session, manual, onChanged: () => changes++);
    });

    tearDown(() {
      quality.close();
      session.streamDiagnostics.dispose();
    });

    testWidgets('a brief focus change leaves the encoder untouched', (tester) async {
      quality.setFocus(active: false, reduceWhenUnfocused: true);
      await tester.pump(const Duration(milliseconds: 449));
      quality.setFocus(active: true, reduceWhenUnfocused: true);
      await tester.pump(const Duration(seconds: 1));

      expect(session.requests, isEmpty);
      expect(changes, 0);
    });

    testWidgets('closing prevents a pending background request', (tester) async {
      quality.setFocus(active: false, reduceWhenUnfocused: true);
      quality.close();
      await tester.pump(const Duration(seconds: 1));

      expect(session.requests, isEmpty);
      expect(changes, 0);
    });

    testWidgets('restores the manual profile after the pending background reply', (tester) async {
      final reply = session.nextReply = Completer<StreamProfile>();
      quality.setFocus(active: false, reduceWhenUnfocused: true);
      await tester.pump(const Duration(milliseconds: 450));
      quality.setFocus(active: true, reduceWhenUnfocused: true);
      await tester.pump();
      expect(session.requests, [background]);

      reply.complete(background);
      await tester.pump();

      expect(session.requests, [background, manual]);
      expect(quality.backgroundRequested, isFalse);
    });

    testWidgets('ignores a late reply and queued restoration after close', (tester) async {
      final reply = session.nextReply = Completer<StreamProfile>();
      quality.setFocus(active: false, reduceWhenUnfocused: true);
      await tester.pump(const Duration(milliseconds: 450));
      quality.setFocus(active: true, reduceWhenUnfocused: true);
      quality.close();
      final beforeReply = changes;

      reply.complete(background);
      await tester.pump();

      expect(changes, beforeReply);
      expect(session.requests, [background]);
    });

    test('a rejected selection preserves the last accepted profile', () async {
      final reply = session.nextReply = Completer<StreamProfile>();
      final selection = quality.select(automaticStreamQuality);
      reply.completeError(StateError('rejected'));

      await expectLater(selection, throwsStateError);
      expect(quality.profile, manual);

      await quality.select(null);
      expect(quality.profile, isNull);
    });
  });
}

final class _Session implements StreamingSession {
  @override
  final ValueNotifier<StreamDiagnostics?> streamDiagnostics = ValueNotifier(null);

  final requests = <StreamProfile>[];
  Completer<StreamProfile>? nextReply;

  @override
  StreamProfile encodingProfile(StreamProfile? quality) => quality ?? automaticStreamQuality;

  @override
  Future<StreamProfile> updateStreamProfile(StreamProfile profile) {
    requests.add(profile);
    final reply = nextReply;
    nextReply = null;
    return reply?.future ?? Future.value(profile);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
