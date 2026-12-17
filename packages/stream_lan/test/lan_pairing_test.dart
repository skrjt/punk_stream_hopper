import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';
import 'package:test/test.dart';

void main() {
  group('$LanPairingHost', () {
    test('Returns an encrypted invitation after approval', () async {
      final host = await _Pairing.open((request) async {
        expect(request.name, 'Work computer');
        expect(request.address, '127.0.0.1');
        expect(request.platform, Platform.operatingSystem);
        return true;
      });

      final saved = <LanTrustedPeer>[];
      final invitation = await _Pairing.request(
        host.invitation.endpoint.port,
        saveTrusted: (peer) async => saved.add(peer),
        confirm: (code) async {
          expect(code, isEmpty);
          return true;
        },
      );

      expect(invitation.code, host.invitation.code);
      expect(saved.single.platform, Platform.operatingSystem);
      expect(host.trusted.values.single.platform, Platform.operatingSystem);
    });

    test('A pasted invitation authenticates pairing before a session', () async {
      final host = await _Pairing.open((request) async {
        expect(request.address, '127.0.0.1');
        expect(request.platform, Platform.operatingSystem);
        return true;
      });
      final invitation = await _Pairing.request(
        host.invitation.endpoint.port,
        manualInvitation: host.manualInvitation,
        confirm: (code) async {
          expect(code, isEmpty);
          return true;
        },
      );

      expect(invitation.code, host.invitation.code);
      expect(invitation.code, isNot(host.manualInvitation.code));
    });

    test('Invalid invitations leave the host prompt closed', () async {
      var prompts = 0;
      final host = await _Pairing.open((_) async {
        prompts++;
        return true;
      });
      final port = host.invitation.endpoint.port;

      await expectLater(
        _Pairing.request(port, manualInvitation: host.invitation, confirm: (_) => fail('Invalid invitations must never show a code')),
        throwsA(_Pairing.failure(HttpStatus.forbidden)),
      );
      expect(prompts, 0);

      final invitation = await _Pairing.request(port, manualInvitation: host.manualInvitation);
      expect(invitation.code, host.invitation.code);
      expect(prompts, 1);
    });

    test('Checks the invitation against the selected address and port', () async {
      final host = await _Pairing.open((_) => fail('Unexpected host request'));
      final port = host.invitation.endpoint.port;
      final url = Uri.parse(host.manualInvitation.code);

      for (final other in [url.replace(host: '127.0.0.2'), url.replace(port: port == 65535 ? port - 1 : port + 1)]) {
        await expectLater(_Pairing.request(port, manualInvitation: PairingInvitation.parse('$other')), throwsFormatException);
      }
    });

    test('Removing the invitation proof prevents pairing', () async {
      final host = await _Pairing.open((_) => fail('Unexpected prompt'));
      final endpoint = host.invitation.endpoint.replace(path: LanPairingHost.path);
      final relay = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => relay.close(force: true));
      relay.listen((request) async {
        final message = jsonDecode(await utf8.decoder.bind(request).join()) as Map<String, Object?>;
        if (message['step'] == 'start') {
          expect(message.remove('manualProof'), isA<String>());
        }
        final (:status, :body) = await _Pairing.post(endpoint, message);
        request.response.statusCode = status;
        request.response.write(body);
        await request.response.close();
      });

      final url = Uri.parse(host.manualInvitation.code).replace(port: relay.port);
      await expectLater(
        _Pairing.request(relay.port, manualInvitation: PairingInvitation.parse('$url')),
        throwsA(_Pairing.failure(HttpStatus.forbidden)),
      );
    });

    test('An expired decision returns a timeout and releases the pending request for retry', () async {
      var expired = true;
      final host = await _Pairing.open((_) async {
        if (expired) throw TimeoutException('Approval expired');
        return true;
      });
      final port = host.invitation.endpoint.port;
      await expectLater(_Pairing.request(port), throwsA(_Pairing.failure(HttpStatus.requestTimeout)));
      expect(host.trusted, isEmpty);
      expired = false;
      expect((await _Pairing.request(port)).code, host.invitation.code);
    });

    test('Host rejection ends the request and permits retry', () async {
      var allowed = false;
      final host = await _Pairing.open((_) async => allowed);
      final port = host.invitation.endpoint.port;
      await expectLater(_Pairing.request(port), throwsA(_Pairing.failure(HttpStatus.forbidden)));

      allowed = true;
      expect((await _Pairing.request(port)).code, host.invitation.code);
    });

    test('Shows only one pending request to the host', () async {
      final incoming = Completer<void>();
      final decision = Completer<bool>();
      final host = await _Pairing.open((_) {
        incoming.complete();
        return decision.future;
      });
      final port = host.invitation.endpoint.port;
      final first = _Pairing.request(port);
      await incoming.future;
      try {
        await expectLater(_Pairing.request(port), throwsA(_Pairing.failure(HttpStatus.conflict)));
      } finally {
        decision.complete(true);
      }
      expect((await first).code, host.invitation.code);
    });

    test('Withdrawal closes the pending host prompt and cannot save either key', () async {
      final shown = Completer<LanPairingRequest>();
      final cancel = Completer<void>();
      final allow = Completer<bool>();
      final host = await _Pairing.open((request) {
        shown.complete(request);
        return allow.future;
      });
      final pending = LanPairingClient.request(
        address: '127.0.0.1',
        port: host.invitation.endpoint.port,
        name: 'Viewer',
        deviceId: _Pairing.viewerId,
        confirm: (_) async => true,
        cancelPairing: cancel.future,
        saveTrusted: (_) => fail('The withdrawn request must not be remembered'),
      );
      final request = await shown.future;
      cancel.complete();
      await expectLater(pending, throwsA(isA<LanPairingException>().having((e) => e.cancelledByViewer, 'cancelledByViewer', true)));
      await request.ended.timeout(const Duration(seconds: 2));
      allow.complete(true);
      expect(host.trusted, isEmpty);
    });

    test('Closing the host cancels a pending approval', () async {
      final incoming = Completer<void>();
      final decision = Completer<bool>();
      final host = await _Pairing.open((_) {
        incoming.complete();
        return decision.future;
      });
      final first = expectLater(_Pairing.request(host.invitation.endpoint.port), throwsA(_Pairing.failure(HttpStatus.serviceUnavailable)));
      await incoming.future;
      await host.pairing.close();

      await first.timeout(const Duration(seconds: 2));
      decision.complete(true);
    });

    test('Skips prompts while hosting is disabled', () async {
      final host = await _Pairing.open((_) {
        fail('Unexpected prompt');
      }, isAvailable: () => false);

      await expectLater(_Pairing.request(host.invitation.endpoint.port), throwsA(_Pairing.failure(HttpStatus.serviceUnavailable)));
    });

    test('Requires proof of the viewer private key', () async {
      final host = await _Pairing.open((_) {
        fail('Unexpected prompt');
      });
      final viewer = await X25519().newKeyPair();
      addTearDown(viewer.destroy);
      final publicKey = await viewer.extractPublicKey();
      final commitment = await Sha256().hash(publicKey.bytes);

      final endpoint = host.invitation.endpoint.replace(path: LanPairingHost.path);
      final (:status, :body) = await _Pairing.post(endpoint, {
        'version': 2,
        'step': 'start',
        'deviceId': _Pairing.viewerId,
        'name': 'PC',
        'commitment': _Pairing.bytes(commitment.bytes),
      });
      expect(status, HttpStatus.ok);

      final finish = await _Pairing.post(endpoint, {
        'version': 2,
        'step': 'finish',
        'id': (jsonDecode(body) as Map)['id'],
        'publicKey': _Pairing.bytes(publicKey.bytes),
        'proof': _Pairing.bytes(List.filled(32, 0)),
      });
      expect(finish.status, HttpStatus.forbidden);
      expect(finish.body, isEmpty);
    });

    test('The viewer rejects a modified encrypted invitation', () async {
      var approvals = 0;
      final host = await _Pairing.open((_) async {
        approvals++;
        return true;
      });
      final endpoint = host.invitation.endpoint.replace(path: LanPairingHost.path);
      final relay = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => relay.close(force: true));
      relay.listen((request) async {
        final message = jsonDecode(await utf8.decoder.bind(request).join()) as Map<String, Object?>;
        final (:status, :body) = await _Pairing.post(endpoint, message);
        final result = jsonDecode(body) as Map<String, Object?>;
        if (message['step'] == 'finish') {
          expect(body, isNot(contains(host.invitation.code)));
          final ciphertext = result['ciphertext'] as String;
          final bytes = base64Url.decode(base64Url.normalize(ciphertext));
          bytes[0] ^= 1;
          result['ciphertext'] = _Pairing.bytes(bytes);
        }
        request.response.statusCode = status;
        request.response.write(jsonEncode(result));
        await request.response.close();
      });

      await expectLater(_Pairing.request(relay.port), throwsA(_Pairing.failure(HttpStatus.forbidden)));
      expect(approvals, 1);
    });

    test('The viewer can cancel pairing before contacting the host', () async {
      var prompts = 0;
      final host = await _Pairing.open((_) async {
        prompts++;
        return true;
      });
      final port = host.invitation.endpoint.port;
      await expectLater(
        _Pairing.request(port, confirm: (_) async => false),
        throwsA(isA<LanPairingException>().having((e) => e.cancelledByViewer, 'cancelledByViewer', isTrue)),
      );
      expect(prompts, 0);
      expect(host.trusted, isEmpty);

      expect((await _Pairing.request(port)).code, host.invitation.code);
      expect(prompts, 1);
    });

    test('A viewer timeout cancels the attempt and allows an immediate retry', () async {
      final host = await _Pairing.open((_) async => true);
      final port = host.invitation.endpoint.port;
      // Expire only the viewer prompt. Keep socket and host deadlines intact.
      final request = runZoned(
        () => _Pairing.request(port, confirm: (_) => Completer<bool>().future),
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, delay, callback) =>
              parent.createTimer(zone, delay == const Duration(seconds: 55) ? Duration.zero : delay, callback),
        ),
      );
      await expectLater(request, throwsA(_Pairing.failure(HttpStatus.requestTimeout)));
      expect(host.trusted, isEmpty);
      expect((await _Pairing.request(port)).code, host.invitation.code);
    });

    test('Both peers persist trust for either direction', () async {
      final viewerTrusted = <String, LanTrustedPeer>{};
      var hostPrompts = 0;
      final host = await _Pairing.open((_) async {
        hostPrompts++;
        return true;
      });
      final first = await _Pairing.request(host.invitation.endpoint.port, saveTrusted: (peer) async => viewerTrusted[peer.id] = peer);
      expect(first.code, host.invitation.code);
      expect(hostPrompts, 1);
      expect(host.trusted[_Pairing.viewerId]?.name, 'Work computer');
      expect(viewerTrusted[_Pairing.hostId]?.name, 'Host');
      expect(host.trusted[_Pairing.viewerId]?.key, viewerTrusted[_Pairing.hostId]?.key);
      expect(viewerTrusted[_Pairing.hostId]?.key, hasLength(32));

      final repeat = await _Pairing.request(
        host.invitation.endpoint.port,
        trustedPeer: viewerTrusted[_Pairing.hostId],
        confirm: (_) => fail('Unexpected code on reconnect'),
        saveTrusted: (_) => fail('Unexpected key change on reconnect'),
      );
      expect(repeat.code, host.invitation.code);
      expect(hostPrompts, 1);

      final reverseHost = await _Pairing.open(
        (_) => fail('Unexpected code on reverse trusted connection'),
        deviceId: _Pairing.viewerId,
        deviceName: 'Work computer',
        trusted: viewerTrusted,
      );
      final reverse = await _Pairing.request(
        reverseHost.invitation.endpoint.port,
        deviceId: _Pairing.hostId,
        trustedPeer: host.trusted[_Pairing.viewerId],
        confirm: (_) => fail('Reverse trust failed'),
        saveTrusted: (_) => fail('Unexpected key change on reconnect'),
      );
      expect(reverse.code, reverseHost.invitation.code);
    });

    test('Rejects obsolete installations and invalid keys without prompting', () async {
      final sharedKey = List.filled(32, 42);
      final record = (id: _Pairing.hostId, name: 'Host', platform: null, key: sharedKey);
      final host = await _Pairing.open(
        (_) => fail('Trust failure must never automatically reveal a code'),
        trusted: {_Pairing.viewerId: (id: _Pairing.viewerId, name: 'Client', platform: null, key: sharedKey)},
      );
      final port = host.invitation.endpoint.port;

      final reinstalled = _Pairing.request(
        port,
        deviceId: _Pairing.bytes(List.filled(16, 3)),
        trustedPeer: record,
        confirm: (_) => fail('Trust must belong to the installation'),
      );
      await expectLater(reinstalled, throwsA(_Pairing.failure(HttpStatus.forbidden)));

      final stale = _Pairing.request(
        port,
        trustedPeer: (id: _Pairing.hostId, name: 'Host', platform: null, key: List.filled(32, 43)),
        confirm: (_) => fail('Invalid keys must never open a prompt'),
      );
      await expectLater(stale, throwsA(_Pairing.failure(HttpStatus.forbidden)));
      expect((await _Pairing.request(port, trustedPeer: record)).code, host.invitation.code);
    });

    test('Rejects replayed trusted requests and challenge responses', () async {
      final key = List.filled(32, 42);
      final host = await _Pairing.open(
        (_) => fail('Trusted connections must skip approval'),
        trusted: {_Pairing.viewerId: (id: _Pairing.viewerId, name: 'Client', platform: null, key: key)},
      );
      final endpoint = host.invitation.endpoint.replace(path: LanPairingHost.path);
      final viewerNonce = _Pairing.bytes(List.filled(16, 4));
      final shared = SecretKey(key);
      addTearDown(shared.destroy);

      Future<String> proof(String purpose, [String? hostNonce]) async {
        final message = utf8.encode(
          jsonEncode(['punk-stream-hopper/lan-trust/v2', purpose, _Pairing.viewerId, _Pairing.hostId, viewerNonce, hostNonce]),
        );
        final mac = await Hmac.sha256().calculateMac(message, secretKey: shared);
        return _Pairing.bytes(mac.bytes);
      }

      final start = {
        'version': 2,
        'step': 'trustedStart',
        'deviceId': _Pairing.viewerId,
        'hostId': _Pairing.hostId,
        'viewerNonce': viewerNonce,
        'proof': await proof('start'),
      };
      final challenge = await _Pairing.post(endpoint, start);
      expect(challenge.status, HttpStatus.ok);
      final hostNonce = (jsonDecode(challenge.body) as Map)['hostNonce'] as String;

      final finish = {...start, 'step': 'trustedFinish', 'hostNonce': hostNonce, 'proof': await proof('finish', hostNonce)};
      expect((await _Pairing.post(endpoint, finish)).status, HttpStatus.ok);
      expect((await _Pairing.post(endpoint, finish)).status, HttpStatus.forbidden);
      expect((await _Pairing.post(endpoint, start)).status, HttpStatus.forbidden);
    });
  });
}

abstract final class _Pairing {
  static final hostId = bytes(List.filled(16, 1));
  static final viewerId = bytes(List.filled(16, 2));

  static Matcher failure(int status) => isA<LanPairingException>().having((error) => error.status, 'status', status);

  static String bytes(List<int> value) => base64UrlEncode(value).replaceAll('=', '');

  static Future<PairingInvitation> request(
    int port, {
    String? deviceId,
    Future<bool> Function(String)? confirm,
    LanTrustedPeer? trustedPeer,
    PairingInvitation? manualInvitation,
    Future<void> Function(LanTrustedPeer)? saveTrusted,
  }) => LanPairingClient.request(
    address: '127.0.0.1',
    port: port,
    name: 'Work computer',
    deviceId: deviceId ?? viewerId,
    confirm: confirm ?? (_) async => true,
    trustedPeer: trustedPeer,
    manualInvitation: manualInvitation,
    saveTrusted: saveTrusted ?? (_) async {},
  );

  static Future<
    ({PairingInvitation invitation, PairingInvitation manualInvitation, LanPairingHost pairing, Map<String, LanTrustedPeer> trusted})
  >
  open(
    Future<bool> Function(LanPairingRequest) approve, {
    bool Function()? isAvailable,
    String? deviceId,
    String deviceName = 'Host',
    Map<String, LanTrustedPeer>? trusted,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final invitation = PairingInvitation.create(address: '127.0.0.1', port: server.port);
    final manualInvitation = PairingInvitation.create(address: '127.0.0.1', port: server.port);
    final peers = trusted ?? {};
    final pairing = LanPairingHost(
      invitation: (_) => invitation,
      manualInvitation: () => manualInvitation,
      isAvailable: isAvailable ?? () => true,
      deviceId: deviceId ?? hostId,
      deviceName: deviceName,
      findTrusted: (id) => peers[id],
      saveTrusted: (peer) async => peers[peer.id] = peer,
      approve: approve,
    );
    server.listen(pairing.handle);
    addTearDown(() async {
      await pairing.close();
      await server.close(force: true);
    });
    return (invitation: invitation, manualInvitation: manualInvitation, pairing: pairing, trusted: peers);
  }

  static Future<({int status, String body})> post(Uri endpoint, Map<String, Object?> message) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final request = await client.postUrl(endpoint);
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(message));
      final response = await request.close();
      return (status: response.statusCode, body: await utf8.decoder.bind(response).join());
    } finally {
      client.close(force: true);
    }
  }
}
