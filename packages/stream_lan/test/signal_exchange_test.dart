import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';
import 'package:test/test.dart';

void main() {
  group('Обмен параметрами WebRTC', () {
    test('Передаёт предложение и подтверждает ответ на loopback', () async {
      final host = await _open((offer) async => 'Ответ на $offer');

      final answer = await signalOffer(host.invitation, 'v=0');

      expect(answer, 'Ответ на v=0');
    });

    test('Отклоняет неверное приглашение без запуска захвата', () async {
      var offers = 0;
      final host = await _open((_) async => 'answer ${++offers}');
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
        final host = await _open((_) {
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
        final host = await _open((_) async => 'answer');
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
        final host = await _open((_) async {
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
  });
}

Future<SignalHost> _open(Future<String> Function(String) callback) async {
  final host = await SignalHost.open(
    bindAddress: InternetAddress.loopbackIPv4,
    advertisedAddress: '127.0.0.1',
    onOffer: callback,
  );
  addTearDown(host.close);
  return host;
}
