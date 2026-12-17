import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';
import 'package:test/test.dart';

void main() {
  group('$SignalHost', () {
    group('$SignalClient', () {
      test('Capability queries preserve the session invitation', () async {
        final host = await SignalHost.open(
          bindAddress: InternetAddress.loopbackIPv4,
          advertisedAddress: '127.0.0.1',
          nativeHevc: NativeHevcMode.automatic,
          onOffer: (offer, _) async => 'answer $offer',
        );
        addTearDown(host.close);
        final invitation = host.invitation;
        final otherInvitation = PairingInvitation.create(address: invitation.endpoint.host, port: invitation.endpoint.port);
        expect(await SignalClient.supportsNativeHevc(otherInvitation), isFalse);
        expect(await SignalClient.supportsNativeHevc(invitation), isTrue);
        expect(await SignalClient.sendOffer(invitation, 'offer'), 'answer offer');
      });

      test('High frame rate hosts keep ordinary sessions on WebRTC', () async {
        final host = await SignalHost.open(
          bindAddress: InternetAddress.loopbackIPv4,
          advertisedAddress: '127.0.0.1',
          nativeHevc: NativeHevcMode.highFrameRate,
          onOffer: (offer, _) async => 'answer $offer',
        );
        addTearDown(host.close);
        expect(await SignalClient.supportsNativeHevc(host.invitation), isFalse);
        expect(await SignalClient.supportsNativeHevc(host.invitation, highFrameRate: true), isTrue);
        final wrong = PairingInvitation.create(address: '127.0.0.1', port: host.invitation.endpoint.port);
        expect(await SignalClient.supportsNativeHevc(wrong, highFrameRate: true), isFalse);
      });

      test('Hosts without native HEVC retain standard video', () async {
        final host = await SignalHost.open(
          bindAddress: InternetAddress.loopbackIPv4,
          advertisedAddress: '127.0.0.1',
          onOffer: (offer, _) async => 'answer $offer',
        );
        addTearDown(host.close);
        expect(await SignalClient.supportsNativeHevc(host.invitation), isFalse);
      });
    });

    test('A trusted viewer receives another invitation without repeating approval', () async {
      final hostId = base64UrlEncode(List.filled(16, 1)).substring(0, 22);
      final viewerId = base64UrlEncode(List.filled(16, 2)).substring(0, 22);
      final trustedViewers = <String, LanTrustedPeer>{};
      final learned = <(String, String)>[];
      final target = WakeOnLan.parse('02:11:22:33:44:55')!;
      LanTrustedPeer? savedHost;
      var approvals = 0;
      final host = await SignalHost.open(
        bindAddress: InternetAddress.loopbackIPv4,
        advertisedAddress: '127.0.0.1',
        onOffer: (offer, _) async => 'answer $offer',
        wakeTarget: target,
        pairing: (
          deviceId: hostId,
          deviceName: 'Host',
          findTrusted: (id) => trustedViewers[id],
          saveTrusted: (peer) async {
            trustedViewers[peer.id] = peer;
          },
          approve: (request) async {
            expect(request.address, InternetAddress.loopbackIPv4.address);
            approvals++;
            return true;
          },
        ),
      );
      addTearDown(host.close);

      Future<PairingInvitation> connect({LanTrustedPeer? trusted, PairingInvitation? manualInvitation, bool includeWake = true}) =>
          LanPairingClient.request(
            address: host.invitation.endpoint.host,
            port: host.invitation.endpoint.port,
            deviceId: viewerId,
            name: 'Viewer',
            trustedPeer: trusted,
            manualInvitation: manualInvitation,
            confirm: (code) async {
              expect(trusted, isNull);
              expect(code, isEmpty);
              return true;
            },
            saveTrusted: (peer) async {
              savedHost = peer;
            },
            saveWake: includeWake
                ? (id, wake) async {
                    expect(savedHost?.id, id);
                    learned.add((id, wake.address));
                  }
                : null,
          );

      final manualInvitation = host.invitation;
      await expectLater(
        SignalClient.sendOffer(manualInvitation, 'offer without approval'),
        throwsA(isA<SignalException>().having((error) => error.status, 'status', HttpStatus.forbidden)),
      );
      expect(approvals, 0);

      final first = await connect(manualInvitation: manualInvitation);
      expect(first.code, isNot(manualInvitation.code));
      expect(await SignalClient.sendOffer(first, 'first'), 'answer first');
      expect(savedHost?.id, hostId);
      expect(trustedViewers[viewerId]?.key, savedHost?.key);
      expect(host.rearm(), isTrue);
      expect(host.invitation.code, isNot(manualInvitation.code));
      await expectLater(
        connect(manualInvitation: manualInvitation),
        throwsA(isA<LanPairingException>().having((error) => error.status, 'status', HttpStatus.forbidden)),
      );

      final second = await connect(trusted: savedHost);
      expect(second.code, isNot(first.code));
      expect(await SignalClient.sendOffer(second, 'second'), 'answer second');
      expect(learned, [(hostId, target.address), (hostId, target.address)]);
      expect(host.rearm(), isTrue);
      final legacy = await connect(trusted: savedHost, includeWake: false);
      expect(await SignalClient.sendOffer(legacy, 'legacy'), 'answer legacy');
      expect(learned, hasLength(2));
      expect(approvals, 1);

      expect(host.revokeViewer('unrelated'), isFalse);
      expect(host.revokeViewer(viewerId), isTrue);
      expect(host.rearm(), isTrue);
      final issued = await connect(trusted: savedHost);
      final publicCode = host.invitation.code;
      trustedViewers.remove(viewerId);
      expect(host.revokeViewer(viewerId), isFalse);
      expect(host.invitation.code, publicCode);
      await expectLater(
        SignalClient.sendOffer(issued, 'revoked'),
        throwsA(isA<SignalException>().having((e) => e.status, 'status', HttpStatus.forbidden)),
      );
      await expectLater(
        connect(trusted: savedHost),
        throwsA(isA<LanPairingException>().having((e) => e.savedPairingRejected, 'savedPairingRejected', true)),
      );
      final repaired = await connect();
      expect(await SignalClient.sendOffer(repaired, 'repaired'), 'answer repaired');
      expect(approvals, 2);
    });

    test('Revoking a viewer during negotiation prevents returning the answer', () async {
      final started = Completer<void>();
      final answer = Completer<String>();
      final viewerId = base64UrlEncode(List.filled(16, 2)).substring(0, 22);
      final host = await SignalHost.open(
        bindAddress: InternetAddress.loopbackIPv4,
        advertisedAddress: '127.0.0.1',
        onOffer: (_, _) {
          started.complete();
          return answer.future;
        },
        pairing: (
          deviceId: base64UrlEncode(List.filled(16, 1)).substring(0, 22),
          deviceName: 'Host',
          findTrusted: (_) => null,
          saveTrusted: (_) async {},
          approve: (_) async => true,
        ),
      );
      addTearDown(host.close);
      Future<PairingInvitation> pair() => LanPairingClient.request(
        address: host.invitation.endpoint.host,
        port: host.invitation.endpoint.port,
        deviceId: viewerId,
        name: 'Viewer',
        confirm: (_) async => true,
        saveTrusted: (_) async {},
      );
      final pending = SignalClient.sendOffer(await pair(), 'offer');
      await started.future;
      expect(host.revokeViewer(viewerId), isTrue);
      answer.complete('revoked answer');
      await expectLater(pending, throwsA(isA<SignalException>().having((e) => e.status, 'status', HttpStatus.forbidden)));
      await pair();
    });

    test('Exchanges an offer and verifies the loopback answer', () async {
      final host = await _Signal.open((offer, profile) async {
        expect(profile, isNull);
        return 'Answer to $offer';
      });

      final answer = await SignalClient.sendOffer(host.invitation, 'v=0');

      expect(answer, 'Answer to v=0');
    });

    test('Rejects invalid invitations before capture', () async {
      var offers = 0;
      final host = await _Signal.open((_, _) async => 'answer ${++offers}');
      final wrongInvitation = PairingInvitation.create(address: '127.0.0.1', port: host.invitation.endpoint.port);

      await expectLater(SignalClient.sendOffer(wrongInvitation, 'offer'), throwsA(isA<SignalException>()));

      expect(offers, 0);
      expect(await SignalClient.sendOffer(host.invitation, 'offer'), 'answer 1');
    });

    test('One invitation opens one session even with concurrent requests', () async {
      final inProgress = Completer<void>();
      final response = Completer<String>();
      final host = await _Signal.open((_, _) {
        inProgress.complete();
        return response.future;
      });
      final first = SignalClient.sendOffer(host.invitation, 'first');
      await inProgress.future;

      try {
        await expectLater(SignalClient.sendOffer(host.invitation, 'second'), throwsA(isA<SignalException>()));
      } finally {
        response.complete('answer');
      }

      expect(await first, 'answer');
    });

    test('Rejects oversized bodies without consuming the invitation', () async {
      final host = await _Signal.open((_, _) async => 'answer');
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final request = await client.postUrl(host.invitation.endpoint);
      request.contentLength = 262145;
      request.write('x' * 262145);

      final response = await request.close();

      expect(response.statusCode, HttpStatus.requestEntityTooLarge);
      await response.drain<void>();
      expect(await SignalClient.sendOffer(host.invitation, 'offer'), 'answer');
    });

    test('Allows negotiation retry after capture failure', () async {
      var attempts = 0;
      final host = await _Signal.open((_, _) async {
        attempts++;
        if (attempts == 1) throw StateError('Capture unavailable');
        return 'answer';
      });

      await expectLater(SignalClient.sendOffer(host.invitation, 'offer'), throwsA(isA<SignalException>()));

      expect(await SignalClient.sendOffer(host.invitation, 'offer'), 'answer');
      expect(attempts, 2);
    });

    test('Client rejects incorrectly signed answers', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        await request.drain<void>();
        request.response.write(jsonEncode({'description': 'answer', 'proof': '0' * 64}));
        await request.response.close();
      });
      final invitation = PairingInvitation.create(address: '127.0.0.1', port: server.port);

      await expectLater(SignalClient.sendOffer(invitation, 'offer'), throwsA(isA<SignalException>()));
    });

    test('Transmits signed viewer settings', () async {
      const expected = (width: 2560, height: 1440, fps: 60);
      final host = await _Signal.open((offer, profile) async {
        expect(offer, 'offer');
        expect(profile, expected);
        return 'answer';
      });

      expect(await SignalClient.sendOffer(host.invitation, 'offer', profile: expected), 'answer');
    });

    for (final mode in [...StreamDisplayMode.values, null]) {
      test('Transmits display mode ${mode?.name ?? 'legacy client'}', () async {
        const expected = (width: 2560, height: 1440, fps: 60);
        final host = await _Signal.open(
          (_, _) async => fail('Unexpected handler without a display mode'),
          onDisplayOffer: (offer, profile, displayMode) async {
            expect(offer, 'offer');
            expect(profile, expected);
            expect(displayMode, mode);
            return 'answer';
          },
        );

        expect(await SignalClient.sendOffer(host.invitation, 'offer', profile: expected, displayMode: mode), 'answer');
      });
    }

    for (final size in [(width: 1920, height: 1080), (width: 5120, height: 1440), null]) {
      test('Transmits independent desktop size $size', () async {
        const expected = (width: 5120, height: 1440, fps: 60);
        final host = await _Signal.open(
          (_, _) async => fail('Unexpected handler without a display mode'),
          onDisplayOffer: (_, _, _) async => fail('Unexpected handler without a desktop size'),
          onDesktopOffer: (offer, profile, mode, desktopSize) async {
            expect(offer, 'offer');
            expect(profile, expected);
            expect(mode, StreamDisplayMode.extended);
            expect(desktopSize, size);
            return 'answer';
          },
        );

        expect(
          await SignalClient.sendOffer(
            host.invitation,
            'offer',
            profile: expected,
            displayMode: StreamDisplayMode.extended,
            desktopSize: size,
          ),
          'answer',
        );
      });
    }

    test('Sends the host a 5120 × 1440 profile at 120 FPS', () async {
      const profile = (width: 5120, height: 1440, fps: 120);
      const desktop = (width: 5120, height: 1440);
      final host = await _Signal.open(
        (_, _) async => fail('Unexpected handler without a desktop size'),
        onDesktopOffer: (_, receivedProfile, mode, size) async {
          expect(receivedProfile, profile);
          expect(mode, StreamDisplayMode.extended);
          expect(size, desktop);
          return 'answer';
        },
      );

      expect(
        await SignalClient.sendOffer(
          host.invitation,
          'offer',
          profile: profile,
          displayMode: StreamDisplayMode.extended,
          desktopSize: desktop,
        ),
        'answer',
      );
    });

    test('Selecting a size preserves display mode for legacy handlers', () async {
      final host = await _Signal.open(
        (_, _) async => fail('Unexpected handler without a display mode'),
        onDisplayOffer: (offer, profile, mode) async {
          expect(offer, 'offer');
          expect(profile, isNull);
          expect(mode, StreamDisplayMode.extended);
          return 'answer';
        },
      );

      expect(
        await SignalClient.sendOffer(
          host.invitation,
          'offer',
          displayMode: StreamDisplayMode.extended,
          desktopSize: (width: 3840, height: 2160),
        ),
        'answer',
      );
    });

    test('Legacy hosts accept the old offer and reject display selection', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final invitation = PairingInvitation.create(address: '127.0.0.1', port: server.port);
      server.listen((request) async {
        final json = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        final nonce = json['nonce'] as String;
        if (invitation.verifies(
          signature: json['proof'] as String,
          role: 'offer',
          nonce: nonce,
          description: json['description'] as String,
        )) {
          request.response.write(
            jsonEncode({'description': 'answer', 'proof': invitation.sign(role: 'answer', nonce: nonce, description: 'answer')}),
          );
        } else {
          request.response.statusCode = HttpStatus.forbidden;
        }
        await request.response.close();
      });

      await expectLater(
        SignalClient.sendOffer(invitation, 'offer', profile: (width: 3840, height: 2160, fps: 60), displayMode: StreamDisplayMode.extended),
        throwsA(isA<SignalException>().having((error) => error.status, 'HTTP status', HttpStatus.forbidden)),
      );
      expect(
        await SignalClient.sendOffer(
          invitation,
          'offer',
          profile: (width: 3840, height: 2160, fps: 60),
          desktopSize: (width: 1920, height: 1080),
        ),
        'answer',
      );
    });

    test('Verifies profile signature before capture or consuming the code', () async {
      var offers = 0;
      final host = await _Signal.open((_, _) async => 'answer ${++offers}');
      final invitation = host.invitation;
      const profile = [1920, 1080, 30];
      final proof = _Signal.profileProof(invitation, 'offer', profile);

      for (final request in [
        _Signal.offer(invitation, 'offer', {'profile': profile}),
        _Signal.offer(invitation, 'offer', {
          'profile': [1920, 1080, 60],
          'profileProof': proof,
        }),
        _Signal.offer(invitation, 'different offer', {'profile': profile, 'profileProof': proof}),
      ]) {
        expect(await _Signal.request(invitation, request), HttpStatus.forbidden);
      }

      expect(offers, 0);
      expect(await SignalClient.sendOffer(invitation, 'offer'), 'answer 1');
    });

    test('Verifies mode before capture or consuming the code', () async {
      var offers = 0;
      final host = await _Signal.open(
        (_, _) async => fail('Unexpected handler without a display mode'),
        onDisplayOffer: (_, profile, mode) async {
          expect(profile, isNull);
          expect(mode, StreamDisplayMode.extended);
          return 'answer ${++offers}';
        },
      );
      final invitation = host.invitation;
      const profile = [1920, 1080, 30];
      const otherNonce = 'zyxwvutsrqponmlkjihgfe';
      final signedDescription = jsonEncode(['offer', 'extended', profile]);
      final proof = invitation.sign(role: 'offer-display', nonce: _Signal.testNonce, description: signedDescription);
      final signedProfile = {'profile': profile, 'profileProof': _Signal.profileProof(invitation, 'offer', profile)};
      final signedMode = {'displayMode': 'extended', 'proof': proof};

      for (final request in [
        _Signal.offer(invitation, 'offer', {'displayMode': 'extended'}),
        _Signal.offer(invitation, 'offer', {...signedProfile, 'displayMode': 'primary', 'proof': proof}),
        _Signal.offer(invitation, 'offer', signedMode),
        _Signal.offer(invitation, 'different SDP', {
          'profile': profile,
          'profileProof': _Signal.profileProof(invitation, 'different SDP', profile),
          ...signedMode,
        }),
        _Signal.offer(invitation, 'offer', {
          'profile': profile,
          'profileProof': _Signal.profileProof(invitation, 'offer', profile, nonce: otherNonce),
          ...signedMode,
        }, nonce: otherNonce),
        _Signal.offer(invitation, 'offer', {...signedProfile, 'proof': proof}),
        _Signal.offer(invitation, 'offer', {'proof': proof}),
        _Signal.offer(invitation, signedDescription, {'proof': proof}),
      ]) {
        expect(await _Signal.request(invitation, request), HttpStatus.forbidden);
      }
      for (final fields in [
        {'displayMode': 'unsupported', 'proof': proof},
        {'displayMode': 1, 'proof': proof},
      ]) {
        expect(await _Signal.request(invitation, _Signal.offer(invitation, 'offer', fields)), HttpStatus.badRequest);
      }

      expect(offers, 0);
      expect(await SignalClient.sendOffer(invitation, 'offer', displayMode: StreamDisplayMode.extended), 'answer 1');
    });

    test('Verifies desktop size signature before capture', () async {
      var offers = 0;
      final host = await _Signal.open(
        (_, _) async => fail('Unexpected handler without a desktop size'),
        onDesktopOffer: (_, _, _, size) async {
          expect(size, (width: 1920, height: 1080));
          return 'answer ${++offers}';
        },
      );
      final invitation = host.invitation;
      const desktop = [1920, 1080];
      const originalProfile = [2560, 1440, 60];
      final desktopProof = invitation.sign(
        role: 'desktop',
        nonce: _Signal.testNonce,
        description: jsonEncode(['offer', 'extended', originalProfile, desktop]),
      );
      final desktopFields = {'desktop': desktop, 'desktopProof': desktopProof};

      Map<String, Object> signedOffer(
        Map<String, Object> desktopFields, {
        String description = 'offer',
        String mode = 'extended',
        List<int> profile = originalProfile,
        String nonce = _Signal.testNonce,
      }) => _Signal.offer(invitation, description, {
        'displayMode': mode,
        'profile': profile,
        'profileProof': _Signal.profileProof(invitation, description, profile, nonce: nonce),
        'proof': invitation.sign(role: 'offer-display', nonce: nonce, description: jsonEncode([description, mode, profile])),
        ...desktopFields,
      }, nonce: nonce);

      for (final request in [
        signedOffer({'desktop': desktop}),
        signedOffer({
          ...desktopFields,
          'desktop': [1280, 720],
        }),
        signedOffer(desktopFields, description: 'changed SDP'),
        signedOffer(desktopFields, mode: 'primary'),
        signedOffer(desktopFields, profile: [2560, 1440, 30]),
        signedOffer(desktopFields, nonce: 'z' * 22),
      ]) {
        expect(await _Signal.request(invitation, request), HttpStatus.forbidden);
      }
      expect(await _Signal.request(invitation, signedOffer({'desktopProof': desktopProof})), HttpStatus.badRequest);
      expect(offers, 0);

      expect(await _Signal.request(invitation, signedOffer(desktopFields)), HttpStatus.ok);
      expect(offers, 1);
    });

    test('Validates desktop size shape and range', () async {
      var offers = 0;
      final host = await _Signal.open(
        (_, _) async => fail('Unexpected handler without a desktop size'),
        onDesktopOffer: (_, _, _, size) async {
          expect(size, (width: 320, height: 240));
          return 'answer ${++offers}';
        },
      );
      final invitation = host.invitation;
      const invalidSizes = [
        (width: 318, height: 1080),
        (width: 7682, height: 1080),
        (width: 1921, height: 1080),
        (width: 1920, height: 238),
        (width: 5120, height: 1622),
        (width: 1920, height: 1081),
      ];
      for (final invalid in invalidSizes) {
        await expectLater(SignalClient.sendOffer(invitation, 'offer', desktopSize: invalid), throwsFormatException);
      }
      for (final desktop in [
        for (final size in invalidSizes) [size.width, size.height],
        [320, 240, 60],
        [320.0, 240],
      ]) {
        final proof = invitation.sign(role: 'desktop', nonce: _Signal.testNonce, description: jsonEncode(['offer', null, null, desktop]));
        expect(
          await _Signal.request(invitation, _Signal.offer(invitation, 'offer', {'desktop': desktop, 'desktopProof': proof})),
          HttpStatus.badRequest,
        );
      }

      expect(offers, 0);
      expect(await SignalClient.sendOffer(invitation, 'offer', desktopSize: (width: 320, height: 240)), 'answer 1');
    });

    test('Rejects unsupported display selection before capture', () async {
      var offers = 0;
      final host = await _Signal.open((_, _) async => 'answer ${++offers}');
      final invitation = host.invitation;
      await expectLater(
        SignalClient.sendOffer(invitation, 'offer', displayMode: StreamDisplayMode.extended),
        throwsA(isA<SignalException>().having((error) => error.status, 'HTTP status', HttpStatus.notImplemented)),
      );
      expect(offers, 0);
      expect(await SignalClient.sendOffer(invitation, 'offer'), 'answer 1');
    });

    test('Reports host rejection and preserves the invitation', () async {
      final host = await _Signal.open(
        (_, _) async => fail('Unexpected handler without a display mode'),
        onDisplayOffer: (_, _, mode) async {
          if (mode == StreamDisplayMode.extended) {
            throw const SignalException(HttpStatus.notImplemented);
          }
          return 'answer';
        },
      );
      final invitation = host.invitation;
      await expectLater(
        SignalClient.sendOffer(invitation, 'offer', displayMode: StreamDisplayMode.extended),
        throwsA(
          isA<SignalException>()
              .having((error) => error.status, 'HTTP status', HttpStatus.notImplemented)
              .having((error) => error.toString(), 'message', 'The host does not support this display mode.'),
        ),
      );
      expect(await SignalClient.sendOffer(invitation, 'offer', displayMode: StreamDisplayMode.primary), 'answer');
    });

    test('Signs and preserves non-preset monitor rates', () async {
      for (final fps in [50, 75, 100, 144, 165, 240]) {
        final host = await _Signal.open((_, profile) async => 'answer ${profile!.fps}');
        expect(await SignalClient.sendOffer(host.invitation, 'offer', profile: (width: 1920, height: 1080, fps: fps)), 'answer $fps');
      }
    });

    test('Validates profile ranges before connection and capture', () async {
      var offers = 0;
      final host = await _Signal.open((_, _) async => 'answer ${++offers}');
      final invitation = host.invitation;

      const invalidProfiles = [
        (width: 3842, height: 2160, fps: 60),
        (width: 1921, height: 1080, fps: 60),
        (width: 3840, height: 2162, fps: 60),
        (width: 1920, height: 1080, fps: 241),
        (width: 0, height: 1080, fps: 30),
        (width: 1920, height: 1080, fps: 0),
      ];
      for (final invalid in invalidProfiles) {
        await expectLater(SignalClient.sendOffer(invitation, 'offer', profile: invalid), throwsFormatException);
        final dimensions = [invalid.width, invalid.height, invalid.fps];
        expect(
          await _Signal.request(
            invitation,
            _Signal.offer(invitation, 'offer', {
              'profile': dimensions,
              'profileProof': _Signal.profileProof(invitation, 'offer', dimensions),
            }),
          ),
          HttpStatus.badRequest,
        );
      }
      expect(await _Signal.request(invitation, _Signal.offer(invitation, 'offer', {'profileProof': '0' * 64})), HttpStatus.badRequest);

      expect(offers, 0);
      expect(await SignalClient.sendOffer(invitation, 'offer'), 'answer 1');
    });
  });
}

abstract final class _Signal {
  static const testNonce = 'abcdefghijklmnopqrstuv';

  static String profileProof(PairingInvitation invitation, String offer, List<int> dimensions, {String nonce = testNonce}) =>
      invitation.sign(role: 'profile', nonce: nonce, description: jsonEncode([offer, dimensions]));

  static Map<String, Object> offer(
    PairingInvitation invitation,
    String description,
    Map<String, Object> extra, {
    String nonce = testNonce,
  }) => {
    'nonce': nonce,
    'description': description,
    'proof': invitation.sign(role: 'offer', nonce: nonce, description: description),
    ...extra,
  };

  static Future<int> request(PairingInvitation invitation, Map<String, Object> body) async {
    final client = HttpClient();
    try {
      final request = await client.postUrl(invitation.endpoint);
      request.write(jsonEncode(body));
      final response = await request.close();
      await response.drain<void>();
      return response.statusCode;
    } finally {
      client.close(force: true);
    }
  }

  static Future<SignalHost> open(
    Future<String> Function(String, StreamProfile?) callback, {
    Future<String> Function(String, StreamProfile?, StreamDisplayMode?)? onDisplayOffer,
    Future<String> Function(String, StreamProfile?, StreamDisplayMode?, StreamDesktopSize?)? onDesktopOffer,
  }) async {
    final host = await SignalHost.open(
      bindAddress: InternetAddress.loopbackIPv4,
      advertisedAddress: '127.0.0.1',
      onOffer: callback,
      onDisplayOffer: onDisplayOffer,
      onDesktopOffer: onDesktopOffer,
    );
    addTearDown(host.close);
    return host;
  }
}
