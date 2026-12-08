import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';
import 'package:test/test.dart';

void main() {
  group('LAN-сопряжение', () {
    test('После подтверждения возвращает зашифрованное приглашение', () async {
      String? viewerCode;
      final host = await _open((request) async {
        expect(request.name, 'Рабочий компьютер');
        expect(request.code, viewerCode);
        return true;
      });

      final invitation = await _request(
        host.invitation.endpoint.port,
        confirm: (code) async {
          expect(code, matches(r'^\d{6}$'));
          viewerCode = code;
          return true;
        },
      );

      expect(invitation.code, host.invitation.code);
    });

    test(
      'Вставленное приглашение подтверждает сопряжение, а не сеанс',
      () async {
        String? viewerCode;
        final host = await _open((request) async {
          expect(request.code, viewerCode);
          return true;
        });
        final invitation = await _request(
          host.invitation.endpoint.port,
          manualInvitation: host.manualInvitation,
          confirm: (code) async {
            viewerCode = code;
            return true;
          },
        );

        expect(viewerCode, matches(r'^\d{6}$'));
        expect(invitation.code, host.invitation.code);
        expect(invitation.code, isNot(host.manualInvitation.code));
      },
    );

    test('Неверное приглашение не открывает подтверждение на хосте', () async {
      var prompts = 0;
      final host = await _open((_) async {
        prompts++;
        return true;
      });
      final port = host.invitation.endpoint.port;

      await expectLater(
        _request(
          port,
          manualInvitation: host.invitation,
          confirm: (_) => fail('Неверное приглашение не должно показывать код'),
        ),
        throwsA(_failure(HttpStatus.forbidden)),
      );
      expect(prompts, 0);

      final invitation = await _request(
        port,
        manualInvitation: host.manualInvitation,
      );
      expect(invitation.code, host.invitation.code);
      expect(prompts, 1);
    });

    test('Приглашение проверяется для выбранного адреса и порта', () async {
      final host = await _open((_) => fail('Запрос к хосту не должен дойти'));
      final port = host.invitation.endpoint.port;
      final url = Uri.parse(host.manualInvitation.code);

      for (final other in [
        url.replace(host: '127.0.0.2'),
        url.replace(port: port == 65535 ? port - 1 : port + 1),
      ]) {
        await expectLater(
          _request(port, manualInvitation: PairingInvitation.parse('$other')),
          throwsFormatException,
        );
      }
    });

    test('Удаление доказательства приглашения срывает сопряжение', () async {
      final host = await _open((_) => fail('Диалог был показан'));
      final endpoint = host.invitation.endpoint.replace(
        path: LanPairingHost.path,
      );
      final relay = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => relay.close(force: true));
      relay.listen((request) async {
        final message = jsonDecode(
          await utf8.decoder.bind(request).join(),
        ) as Map<String, Object?>;
        if (message['step'] == 'start') {
          expect(message.remove('manualProof'), isA<String>());
        }
        final (:status, :body) = await _post(endpoint, message);
        request.response.statusCode = status;
        request.response.write(body);
        await request.response.close();
      });

      final url = Uri.parse(host.manualInvitation.code)
          .replace(port: relay.port);
      await expectLater(
        _request(relay.port, manualInvitation: PairingInvitation.parse('$url')),
        throwsA(_failure(HttpStatus.forbidden)),
      );
    });

    test('Отказ хоста завершает запрос и позволяет повторить его', () async {
      var allowed = false;
      final host = await _open((_) async => allowed);
      final port = host.invitation.endpoint.port;
      await expectLater(
        _request(port),
        throwsA(_failure(HttpStatus.forbidden)),
      );

      allowed = true;
      expect((await _request(port)).code, host.invitation.code);
    });

    test(
      'Показывает хосту только один запрос в ожидании подтверждения',
      () async {
        final incoming = Completer<void>();
        final decision = Completer<bool>();
        final host = await _open((_) {
          incoming.complete();
          return decision.future;
        });
        final port = host.invitation.endpoint.port;
        final first = _request(port);
        await incoming.future;
        try {
          await expectLater(
            _request(port),
            throwsA(_failure(HttpStatus.conflict)),
          );
        } finally {
          decision.complete(true);
        }
        expect((await first).code, host.invitation.code);
      },
    );

    test('Закрытие хоста отменяет запрос с открытым подтверждением', () async {
      final incoming = Completer<void>();
      final decision = Completer<bool>();
      final host = await _open((_) {
        incoming.complete();
        return decision.future;
      });
      final first = expectLater(
        _request(host.invitation.endpoint.port),
        throwsA(_failure(HttpStatus.serviceUnavailable)),
      );
      await incoming.future;
      await host.pairing.close();

      await first.timeout(const Duration(seconds: 2));
      decision.complete(true);
    });

    test('Не открывает диалог, когда доступ к хосту выключен', () async {
      final host = await _open((_) {
        fail('Диалог был показан');
      }, isAvailable: () => false);

      await expectLater(
        _request(host.invitation.endpoint.port),
        throwsA(_failure(HttpStatus.serviceUnavailable)),
      );
    });

    test('Требует доказательство владения закрытым ключом зрителя', () async {
      final host = await _open((_) {
        fail('Диалог был показан');
      });
      final viewer = await X25519().newKeyPair();
      addTearDown(viewer.destroy);
      final publicKey = await viewer.extractPublicKey();
      final commitment = await Sha256().hash(publicKey.bytes);

      final endpoint = host.invitation.endpoint.replace(
        path: LanPairingHost.path,
      );
      final (:status, :body) = await _post(endpoint, {
        'version': 2,
        'step': 'start',
        'deviceId': _viewerId,
        'name': 'PC',
        'commitment': _bytes(commitment.bytes),
      });
      expect(status, HttpStatus.ok);

      final finish = await _post(endpoint, {
        'version': 2,
        'step': 'finish',
        'id': (jsonDecode(body) as Map)['id'],
        'publicKey': _bytes(publicKey.bytes),
        'proof': _bytes(List.filled(32, 0)),
      });
      expect(finish.status, HttpStatus.forbidden);
      expect(finish.body, isEmpty);
    });

    test('Зритель отклоняет подмену зашифрованного приглашения', () async {
      var approvals = 0;
      final host = await _open((_) async {
        approvals++;
        return true;
      });
      final endpoint = host.invitation.endpoint.replace(
        path: LanPairingHost.path,
      );
      final relay = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => relay.close(force: true));
      relay.listen((request) async {
        final message = jsonDecode(
          await utf8.decoder.bind(request).join(),
        ) as Map<String, Object?>;
        final (:status, :body) = await _post(endpoint, message);
        final result = jsonDecode(body) as Map<String, Object?>;
        if (message['step'] == 'finish') {
          expect(body, isNot(contains(host.invitation.code)));
          final ciphertext = result['ciphertext'] as String;
          final bytes = base64Url.decode(base64Url.normalize(ciphertext));
          bytes[0] ^= 1;
          result['ciphertext'] = _bytes(bytes);
        }
        request.response.statusCode = status;
        request.response.write(jsonEncode(result));
        await request.response.close();
      });

      await expectLater(
        _request(relay.port),
        throwsA(_failure(HttpStatus.forbidden)),
      );
      expect(approvals, 1);
    });

    test('Зритель может отменить сопряжение до запроса на хосте', () async {
      var prompts = 0;
      final host = await _open((_) async {
        prompts++;
        return true;
      });
      final port = host.invitation.endpoint.port;
      await expectLater(
        _request(port, confirm: (_) async => false),
        throwsA(_failure(HttpStatus.forbidden)),
      );
      expect(prompts, 0);
      expect(host.trusted, isEmpty);

      expect((await _request(port)).code, host.invitation.code);
      expect(prompts, 1);
    });

    test(
      'Доверие сохраняется с обеих сторон и работает в обе стороны',
      () async {
        final viewerTrusted = <String, LanTrustedPeer>{};
        var hostPrompts = 0;
        final host = await _open((_) async {
          hostPrompts++;
          return true;
        });
        final first = await _request(
          host.invitation.endpoint.port,
          saveTrusted: (peer) async => viewerTrusted[peer.id] = peer,
        );
        expect(first.code, host.invitation.code);
        expect(hostPrompts, 1);
        expect(host.trusted[_viewerId]?.name, 'Рабочий компьютер');
        expect(viewerTrusted[_hostId]?.name, 'Хост');
        expect(host.trusted[_viewerId]?.key, viewerTrusted[_hostId]?.key);
        expect(viewerTrusted[_hostId]?.key, hasLength(32));

        final repeat = await _request(
          host.invitation.endpoint.port,
          trustedPeer: viewerTrusted[_hostId],
          confirm: (_) => fail('Повторное подключение просит код'),
          saveTrusted: (_) => fail('Повторное подключение меняет ключ'),
        );
        expect(repeat.code, host.invitation.code);
        expect(hostPrompts, 1);

        final reverseHost = await _open(
          (_) => fail('Обратное доверенное подключение просит код'),
          deviceId: _viewerId,
          deviceName: 'Рабочий компьютер',
          trusted: viewerTrusted,
        );
        final reverse = await _request(
          reverseHost.invitation.endpoint.port,
          deviceId: _hostId,
          trustedPeer: host.trusted[_viewerId],
          confirm: (_) => fail('Доверие должно работать в обратную сторону'),
          saveTrusted: (_) => fail('Повторное подключение меняет ключ'),
        );
        expect(reverse.code, reverseHost.invitation.code);
      },
    );

    test(
      'Старая установка и неверный ключ получают отказ без диалога',
      () async {
        final sharedKey = List.filled(32, 42);
        final record = (id: _hostId, name: 'Хост', key: sharedKey);
        final host = await _open(
          (_) => fail('Ошибка доверия не должна автоматически показывать код'),
          trusted: {_viewerId: (id: _viewerId, name: 'Клиент', key: sharedKey)},
        );
        final port = host.invitation.endpoint.port;

        final reinstalled = _request(
          port,
          deviceId: _bytes(List.filled(16, 3)),
          trustedPeer: record,
          confirm: (_) => fail('Доверие должно быть привязано к установке'),
        );
        await expectLater(reinstalled, throwsA(_failure(HttpStatus.forbidden)));

        final stale = _request(
          port,
          trustedPeer: (id: _hostId, name: 'Хост', key: List.filled(32, 43)),
          confirm: (_) => fail('Неверный ключ не должен открывать диалог'),
        );
        await expectLater(stale, throwsA(_failure(HttpStatus.forbidden)));
        expect(
          (await _request(port, trustedPeer: record)).code,
          host.invitation.code,
        );
      },
    );

    test('Отклоняет повтор доверенного запроса и ответа на вызов', () async {
      final key = List.filled(32, 42);
      final host = await _open(
        (_) => fail('Доверенное подключение не должно открывать диалог'),
        trusted: {_viewerId: (id: _viewerId, name: 'Клиент', key: key)},
      );
      final endpoint = host.invitation.endpoint.replace(
        path: LanPairingHost.path,
      );
      final viewerNonce = _bytes(List.filled(16, 4));
      final shared = SecretKey(key);
      addTearDown(shared.destroy);

      Future<String> proof(String purpose, [String? hostNonce]) async {
        final message = utf8.encode(
          jsonEncode([
            'punk-stream-hopper/lan-trust/v2',
            purpose,
            _viewerId,
            _hostId,
            viewerNonce,
            hostNonce,
          ]),
        );
        final mac = await Hmac.sha256().calculateMac(
          message,
          secretKey: shared,
        );
        return _bytes(mac.bytes);
      }

      final start = {
        'version': 2,
        'step': 'trustedStart',
        'deviceId': _viewerId,
        'hostId': _hostId,
        'viewerNonce': viewerNonce,
        'proof': await proof('start'),
      };
      final challenge = await _post(endpoint, start);
      expect(challenge.status, HttpStatus.ok);
      final hostNonce =
          (jsonDecode(challenge.body) as Map)['hostNonce'] as String;

      final finish = {
        ...start,
        'step': 'trustedFinish',
        'hostNonce': hostNonce,
        'proof': await proof('finish', hostNonce),
      };
      expect((await _post(endpoint, finish)).status, HttpStatus.ok);
      expect((await _post(endpoint, finish)).status, HttpStatus.forbidden);
      expect((await _post(endpoint, start)).status, HttpStatus.forbidden);
    });
  });
}

Matcher _failure(int status) => isA<LanPairingException>().having(
  (error) => error.status,
  'status',
  status,
);

String _bytes(List<int> value) => base64UrlEncode(value).replaceAll('=', '');

final _hostId = _bytes(List.filled(16, 1));
final _viewerId = _bytes(List.filled(16, 2));

Future<PairingInvitation> _request(
  int port, {
  String? deviceId,
  Future<bool> Function(String)? confirm,
  LanTrustedPeer? trustedPeer,
  PairingInvitation? manualInvitation,
  Future<void> Function(LanTrustedPeer)? saveTrusted,
}) => requestLanPairing(
  address: '127.0.0.1',
  port: port,
  name: 'Рабочий компьютер',
  deviceId: deviceId ?? _viewerId,
  confirm: confirm ?? (_) async => true,
  trustedPeer: trustedPeer,
  manualInvitation: manualInvitation,
  saveTrusted: saveTrusted ?? (_) async {},
);

Future<
  ({
    PairingInvitation invitation,
    PairingInvitation manualInvitation,
    LanPairingHost pairing,
    Map<String, LanTrustedPeer> trusted,
  })
>
_open(
  Future<bool> Function(LanPairingRequest) approve, {
  bool Function()? isAvailable,
  String? deviceId,
  String deviceName = 'Хост',
  Map<String, LanTrustedPeer>? trusted,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final invitation = PairingInvitation.create(
    address: '127.0.0.1',
    port: server.port,
  );
  final manualInvitation = PairingInvitation.create(
    address: '127.0.0.1',
    port: server.port,
  );
  final peers = trusted ?? {};
  final pairing = LanPairingHost(
    invitation: () => invitation,
    manualInvitation: () => manualInvitation,
    isAvailable: isAvailable ?? () => true,
    deviceId: deviceId ?? _hostId,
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
  return (
    invitation: invitation,
    manualInvitation: manualInvitation,
    pairing: pairing,
    trusted: peers,
  );
}

Future<({int status, String body})> _post(
  Uri endpoint,
  Map<String, Object?> message,
) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
  try {
    final request = await client.postUrl(endpoint);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(message));
    final response = await request.close();
    return (
      status: response.statusCode,
      body: await utf8.decoder.bind(response).join(),
    );
  } finally {
    client.close(force: true);
  }
}
