import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';
import 'package:test/test.dart';

void main() {
  test(
    'Проверка возможностей хоста сохраняет приглашение для сеанса',
    () async {
      final host = await SignalHost.open(
        bindAddress: InternetAddress.loopbackIPv4,
        advertisedAddress: '127.0.0.1',
        nativeHevc: true,
        onOffer: (offer, _) async => 'answer $offer',
      );
      addTearDown(host.close);
      final invitation = host.invitation;
      final otherInvitation = PairingInvitation.create(
        address: invitation.endpoint.host,
        port: invitation.endpoint.port,
      );
      expect(await supportsNativeHevc(otherInvitation), isFalse);
      expect(await supportsNativeHevc(invitation), isTrue);
      expect(await signalOffer(invitation, 'offer'), 'answer offer');
    },
  );

  test('Хост без нативного HEVC оставляет штатный видеопоток', () async {
    final host = await SignalHost.open(
      bindAddress: InternetAddress.loopbackIPv4,
      advertisedAddress: '127.0.0.1',
      onOffer: (offer, _) async => 'answer $offer',
    );
    addTearDown(host.close);
    expect(await supportsNativeHevc(host.invitation), isFalse);
  });

  test(
    'Доверенный зритель получает новое приглашение без повторного запроса',
    () async {
      final hostId = base64UrlEncode(List.filled(16, 1)).substring(0, 22);
      final viewerId = base64UrlEncode(List.filled(16, 2)).substring(0, 22);
      final trustedViewers = <String, LanTrustedPeer>{};
      LanTrustedPeer? savedHost;
      String? displayedCode;
      var approvals = 0;
      final host = await SignalHost.open(
        bindAddress: InternetAddress.loopbackIPv4,
        advertisedAddress: '127.0.0.1',
        onOffer: (offer, _) async => 'answer $offer',
        pairing: (
          deviceId: hostId,
          deviceName: 'Хост',
          findTrusted: (id) => trustedViewers[id],
          saveTrusted: (peer) async {
            trustedViewers[peer.id] = peer;
          },
          approve: (request) async {
            expect(request.code, displayedCode);
            approvals++;
            return true;
          },
        ),
      );
      addTearDown(host.close);

      Future<PairingInvitation> connect({
        LanTrustedPeer? trusted,
        PairingInvitation? manualInvitation,
      }) => requestLanPairing(
        address: host.invitation.endpoint.host,
        port: host.invitation.endpoint.port,
        deviceId: viewerId,
        name: 'Зритель',
        trustedPeer: trusted,
        manualInvitation: manualInvitation,
        confirm: (code) async {
          expect(trusted, isNull);
          displayedCode = code;
          return true;
        },
        saveTrusted: (peer) async {
          savedHost = peer;
        },
      );

      final manualInvitation = host.invitation;
      await expectLater(
        signalOffer(manualInvitation, 'offer without approval'),
        throwsA(
          isA<SignalException>().having(
            (error) => error.status,
            'status',
            HttpStatus.forbidden,
          ),
        ),
      );
      expect(approvals, 0);

      final first = await connect(manualInvitation: manualInvitation);
      expect(first.code, isNot(manualInvitation.code));
      expect(await signalOffer(first, 'first'), 'answer first');
      expect(savedHost?.id, hostId);
      expect(trustedViewers[viewerId]?.key, savedHost?.key);
      expect(host.rearm(), isTrue);
      expect(host.invitation.code, isNot(manualInvitation.code));
      await expectLater(
        connect(manualInvitation: manualInvitation),
        throwsA(
          isA<LanPairingException>().having(
            (error) => error.status,
            'status',
            HttpStatus.forbidden,
          ),
        ),
      );

      final second = await connect(trusted: savedHost);
      expect(second.code, isNot(first.code));
      expect(await signalOffer(second, 'second'), 'answer second');
      expect(approvals, 1);
    },
  );

  group('Обмен параметрами WebRTC', () {
    test('Передаёт предложение и подтверждает ответ на loopback', () async {
      final host = await _open((offer, profile) async {
        expect(profile, isNull);
        return 'Ответ на $offer';
      });

      final answer = await signalOffer(host.invitation, 'v=0');

      expect(answer, 'Ответ на v=0');
    });

    test('Отклоняет неверное приглашение без запуска захвата', () async {
      var offers = 0;
      final host = await _open((_, _) async => 'answer ${++offers}');
      final wrongInvitation = PairingInvitation.create(
        address: '127.0.0.1',
        port: host.invitation.endpoint.port,
      );

      await expectLater(
        signalOffer(wrongInvitation, 'offer'),
        throwsA(isA<SignalException>()),
      );

      expect(offers, 0);
      expect(await signalOffer(host.invitation, 'offer'), 'answer 1');
    });

    test(
      'Одно приглашение выдаёт только один сеанс даже при параллельном запросе',
      () async {
        final inProgress = Completer<void>();
        final response = Completer<String>();
        final host = await _open((_, _) {
          inProgress.complete();
          return response.future;
        });
        final first = signalOffer(host.invitation, 'first');
        await inProgress.future;

        try {
          await expectLater(
            signalOffer(host.invitation, 'second'),
            throwsA(isA<SignalException>()),
          );
        } finally {
          response.complete('answer');
        }

        expect(await first, 'answer');
      },
    );

    test(
      'Отклоняет крупное тело и сохраняет действительность приглашения',
      () async {
        final host = await _open((_, _) async => 'answer');
        final client = HttpClient();
        addTearDown(() => client.close(force: true));
        final request = await client.postUrl(host.invitation.endpoint);
        request.contentLength = 262145;
        request.write('x' * 262145);

        final response = await request.close();

        expect(response.statusCode, HttpStatus.requestEntityTooLarge);
        await response.drain<void>();
        expect(await signalOffer(host.invitation, 'offer'), 'answer');
      },
    );

    test(
      'После отказа захвата приглашение позволяет повторить согласование',
      () async {
        var attempts = 0;
        final host = await _open((_, _) async {
          attempts++;
          if (attempts == 1) throw StateError('Захват недоступен');
          return 'answer';
        });

        await expectLater(
          signalOffer(host.invitation, 'offer'),
          throwsA(isA<SignalException>()),
        );

        expect(await signalOffer(host.invitation, 'offer'), 'answer');
        expect(attempts, 2);
      },
    );

    test('Клиент отклоняет ответ с неверной подписью', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        await request.drain<void>();
        request.response.write(
          jsonEncode({'description': 'answer', 'proof': '0' * 64}),
        );
        await request.response.close();
      });
      final invitation = PairingInvitation.create(
        address: '127.0.0.1',
        port: server.port,
      );

      await expectLater(
        signalOffer(invitation, 'offer'),
        throwsA(isA<SignalException>()),
      );
    });

    test('Передаёт подписанные параметры зрителя', () async {
      const expected = (width: 2560, height: 1440, fps: 60);
      final host = await _open((offer, profile) async {
        expect(offer, 'offer');
        expect(profile, expected);
        return 'answer';
      });

      expect(
        await signalOffer(host.invitation, 'offer', profile: expected),
        'answer',
      );
    });

    for (final mode in [...StreamDisplayMode.values, null]) {
      test(
        'Передаёт режим дисплея ${mode?.name ?? 'старого клиента'}',
        () async {
          const expected = (width: 2560, height: 1440, fps: 60);
          final host = await _open(
            (_, _) async => fail('Вызван обработчик без режима дисплея'),
            onDisplayOffer: (offer, profile, displayMode) async {
              expect(offer, 'offer');
              expect(profile, expected);
              expect(displayMode, mode);
              return 'answer';
            },
          );

          expect(
            await signalOffer(
              host.invitation,
              'offer',
              profile: expected,
              displayMode: mode,
            ),
            'answer',
          );
        },
      );
    }

    for (final size in [
      (width: 1920, height: 1080),
      (width: 5120, height: 1440),
      null,
    ]) {
      test('Передаёт независимый размер рабочего стола $size', () async {
        const expected = (width: 5120, height: 1440, fps: 60);
        final host = await _open(
          (_, _) async => fail('Вызван обработчик без режима дисплея'),
          onDisplayOffer: (_, _, _) async =>
              fail('Вызван обработчик без размера рабочего стола'),
          onDesktopOffer: (offer, profile, mode, desktopSize) async {
            expect(offer, 'offer');
            expect(profile, expected);
            expect(mode, StreamDisplayMode.extended);
            expect(desktopSize, size);
            return 'answer';
          },
        );

        expect(
          await signalOffer(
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

    test('Передаёт хосту профиль 5120 × 1440 при 120 FPS', () async {
      const profile = (width: 5120, height: 1440, fps: 120);
      const desktop = (width: 5120, height: 1440);
      final host = await _open(
        (_, _) async => fail('Вызван обработчик без размера рабочего стола'),
        onDesktopOffer: (_, receivedProfile, mode, size) async {
          expect(receivedProfile, profile);
          expect(mode, StreamDisplayMode.extended);
          expect(size, desktop);
          return 'answer';
        },
      );

      expect(
        await signalOffer(
          host.invitation,
          'offer',
          profile: profile,
          displayMode: StreamDisplayMode.extended,
          desktopSize: desktop,
        ),
        'answer',
      );
    });

    test('Выбор размера сохраняет режим для прежнего обработчика', () async {
      final host = await _open(
        (_, _) async => fail('Вызван обработчик без режима дисплея'),
        onDisplayOffer: (offer, profile, mode) async {
          expect(offer, 'offer');
          expect(profile, isNull);
          expect(mode, StreamDisplayMode.extended);
          return 'answer';
        },
      );

      expect(
        await signalOffer(
          host.invitation,
          'offer',
          displayMode: StreamDisplayMode.extended,
          desktopSize: (width: 3840, height: 2160),
        ),
        'answer',
      );
    });

    test(
      'Старый хост принимает прежнее предложение и отклоняет выбор дисплея',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final invitation = PairingInvitation.create(
          address: '127.0.0.1',
          port: server.port,
        );
        server.listen((request) async {
          final json =
              jsonDecode(await utf8.decoder.bind(request).join()) as Map;
          final nonce = json['nonce'] as String;
          if (invitation.verifies(
            signature: json['proof'] as String,
            role: 'offer',
            nonce: nonce,
            description: json['description'] as String,
          )) {
            request.response.write(
              jsonEncode({
                'description': 'answer',
                'proof': invitation.sign(
                  role: 'answer',
                  nonce: nonce,
                  description: 'answer',
                ),
              }),
            );
          } else {
            request.response.statusCode = HttpStatus.forbidden;
          }
          await request.response.close();
        });

        await expectLater(
          signalOffer(
            invitation,
            'offer',
            profile: (width: 3840, height: 2160, fps: 60),
            displayMode: StreamDisplayMode.extended,
          ),
          throwsA(
            isA<SignalException>().having(
              (error) => error.status,
              'HTTP status',
              HttpStatus.forbidden,
            ),
          ),
        );
        expect(
          await signalOffer(
            invitation,
            'offer',
            profile: (width: 3840, height: 2160, fps: 60),
            desktopSize: (width: 1920, height: 1080),
          ),
          'answer',
        );
      },
    );

    test('Проверяет подпись профиля до захвата и расходования кода', () async {
      var offers = 0;
      final host = await _open((_, _) async => 'answer ${++offers}');
      final invitation = host.invitation;
      const profile = [1920, 1080, 30];
      final proof = _profileProof(invitation, 'offer', profile);

      for (final request in [
        _offer(invitation, 'offer', {'profile': profile}),
        _offer(invitation, 'offer', {
          'profile': [1920, 1080, 60],
          'profileProof': proof,
        }),
        _offer(invitation, 'different offer', {
          'profile': profile,
          'profileProof': proof,
        }),
      ]) {
        expect(await _request(invitation, request), HttpStatus.forbidden);
      }

      expect(offers, 0);
      expect(await signalOffer(invitation, 'offer'), 'answer 1');
    });

    test('Проверяет режим до захвата и расходования кода', () async {
      var offers = 0;
      final host = await _open(
        (_, _) async => fail('Вызван обработчик без режима дисплея'),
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
      final proof = invitation.sign(
        role: 'offer-display',
        nonce: _testNonce,
        description: signedDescription,
      );
      final signedProfile = {
        'profile': profile,
        'profileProof': _profileProof(invitation, 'offer', profile),
      };
      final signedMode = {'displayMode': 'extended', 'proof': proof};

      for (final request in [
        _offer(invitation, 'offer', {'displayMode': 'extended'}),
        _offer(invitation, 'offer', {
          ...signedProfile,
          'displayMode': 'primary',
          'proof': proof,
        }),
        _offer(invitation, 'offer', signedMode),
        _offer(invitation, 'different SDP', {
          'profile': profile,
          'profileProof': _profileProof(invitation, 'different SDP', profile),
          ...signedMode,
        }),
        _offer(invitation, 'offer', {
          'profile': profile,
          'profileProof': _profileProof(
            invitation,
            'offer',
            profile,
            nonce: otherNonce,
          ),
          ...signedMode,
        }, nonce: otherNonce),
        _offer(invitation, 'offer', {...signedProfile, 'proof': proof}),
        _offer(invitation, 'offer', {'proof': proof}),
        _offer(invitation, signedDescription, {'proof': proof}),
      ]) {
        expect(await _request(invitation, request), HttpStatus.forbidden);
      }
      for (final fields in [
        {'displayMode': 'unsupported', 'proof': proof},
        {'displayMode': 1, 'proof': proof},
      ]) {
        expect(
          await _request(invitation, _offer(invitation, 'offer', fields)),
          HttpStatus.badRequest,
        );
      }

      expect(offers, 0);
      expect(
        await signalOffer(
          invitation,
          'offer',
          displayMode: StreamDisplayMode.extended,
        ),
        'answer 1',
      );
    });

    test('Проверяет подпись размера рабочего стола до захвата', () async {
      var offers = 0;
      final host = await _open(
        (_, _) async => fail('Вызван обработчик без размера рабочего стола'),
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
        nonce: _testNonce,
        description: jsonEncode([
          'offer',
          'extended',
          originalProfile,
          desktop,
        ]),
      );
      final desktopFields = {'desktop': desktop, 'desktopProof': desktopProof};

      Map<String, Object> signedOffer(
        Map<String, Object> desktopFields, {
        String description = 'offer',
        String mode = 'extended',
        List<int> profile = originalProfile,
        String nonce = _testNonce,
      }) => _offer(invitation, description, {
        'displayMode': mode,
        'profile': profile,
        'profileProof': _profileProof(
          invitation,
          description,
          profile,
          nonce: nonce,
        ),
        'proof': invitation.sign(
          role: 'offer-display',
          nonce: nonce,
          description: jsonEncode([description, mode, profile]),
        ),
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
        expect(await _request(invitation, request), HttpStatus.forbidden);
      }
      expect(
        await _request(invitation, signedOffer({'desktopProof': desktopProof})),
        HttpStatus.badRequest,
      );
      expect(offers, 0);

      expect(
        await _request(invitation, signedOffer(desktopFields)),
        HttpStatus.ok,
      );
      expect(offers, 1);
    });

    test('Проверяет диапазон и форму размера рабочего стола', () async {
      var offers = 0;
      final host = await _open(
        (_, _) async => fail('Вызван обработчик без размера рабочего стола'),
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
        await expectLater(
          signalOffer(invitation, 'offer', desktopSize: invalid),
          throwsFormatException,
        );
      }
      for (final desktop in [
        for (final size in invalidSizes) [size.width, size.height],
        [320, 240, 60],
        [320.0, 240],
      ]) {
        final proof = invitation.sign(
          role: 'desktop',
          nonce: _testNonce,
          description: jsonEncode(['offer', null, null, desktop]),
        );
        expect(
          await _request(
            invitation,
            _offer(invitation, 'offer', {
              'desktop': desktop,
              'desktopProof': proof,
            }),
          ),
          HttpStatus.badRequest,
        );
      }

      expect(offers, 0);
      expect(
        await signalOffer(
          invitation,
          'offer',
          desktopSize: (width: 320, height: 240),
        ),
        'answer 1',
      );
    });

    test('Хост без поддержки режима отклоняет выбор до захвата', () async {
      var offers = 0;
      final host = await _open((_, _) async => 'answer ${++offers}');
      final invitation = host.invitation;
      await expectLater(
        signalOffer(
          invitation,
          'offer',
          displayMode: StreamDisplayMode.extended,
        ),
        throwsA(
          isA<SignalException>().having(
            (error) => error.status,
            'HTTP status',
            HttpStatus.notImplemented,
          ),
        ),
      );
      expect(offers, 0);
      expect(await signalOffer(invitation, 'offer'), 'answer 1');
    });

    test('Сообщает об отказе хоста и сохраняет приглашение', () async {
      final host = await _open(
        (_, _) async => fail('Вызван обработчик без режима дисплея'),
        onDisplayOffer: (_, _, mode) async {
          if (mode == StreamDisplayMode.extended) {
            throw const SignalException(HttpStatus.notImplemented);
          }
          return 'answer';
        },
      );
      final invitation = host.invitation;
      await expectLater(
        signalOffer(
          invitation,
          'offer',
          displayMode: StreamDisplayMode.extended,
        ),
        throwsA(
          isA<SignalException>()
              .having(
                (error) => error.status,
                'HTTP status',
                HttpStatus.notImplemented,
              )
              .having(
                (error) => error.toString(),
                'message',
                'Хост не поддерживает выбранный режим дисплея.',
              ),
        ),
      );
      expect(
        await signalOffer(
          invitation,
          'offer',
          displayMode: StreamDisplayMode.primary,
        ),
        'answer',
      );
    });

    test('Проверяет диапазоны профиля до подключения и захвата', () async {
      var offers = 0;
      final host = await _open((_, _) async => 'answer ${++offers}');
      final invitation = host.invitation;

      const invalidProfiles = [
        (width: 3842, height: 2160, fps: 60),
        (width: 1921, height: 1080, fps: 60),
        (width: 3840, height: 2162, fps: 60),
        (width: 1920, height: 1080, fps: 61),
        (width: 0, height: 1080, fps: 30),
        (width: 1920, height: 1080, fps: 0),
      ];
      for (final invalid in invalidProfiles) {
        await expectLater(
          signalOffer(invitation, 'offer', profile: invalid),
          throwsFormatException,
        );
        final dimensions = [invalid.width, invalid.height, invalid.fps];
        expect(
          await _request(
            invitation,
            _offer(invitation, 'offer', {
              'profile': dimensions,
              'profileProof': _profileProof(invitation, 'offer', dimensions),
            }),
          ),
          HttpStatus.badRequest,
        );
      }
      expect(
        await _request(
          invitation,
          _offer(invitation, 'offer', {'profileProof': '0' * 64}),
        ),
        HttpStatus.badRequest,
      );

      expect(offers, 0);
      expect(await signalOffer(invitation, 'offer'), 'answer 1');
    });
  });
}

const _testNonce = 'abcdefghijklmnopqrstuv';

String _profileProof(
  PairingInvitation invitation,
  String offer,
  List<int> dimensions, {
  String nonce = _testNonce,
}) => invitation.sign(
  role: 'profile',
  nonce: nonce,
  description: jsonEncode([offer, dimensions]),
);

Map<String, Object> _offer(
  PairingInvitation invitation,
  String description,
  Map<String, Object> extra, {
  String nonce = _testNonce,
}) => {
  'nonce': nonce,
  'description': description,
  'proof': invitation.sign(
    role: 'offer',
    nonce: nonce,
    description: description,
  ),
  ...extra,
};

Future<int> _request(
  PairingInvitation invitation,
  Map<String, Object> body,
) async {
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

Future<SignalHost> _open(
  Future<String> Function(String, StreamProfile?) callback, {
  Future<String> Function(String, StreamProfile?, StreamDisplayMode?)?
  onDisplayOffer,
  Future<String> Function(
    String,
    StreamProfile?,
    StreamDisplayMode?,
    StreamDesktopSize?,
  )?
  onDesktopOffer,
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
