import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:integration_test/integration_test.dart';
import 'package:punk_stream_hopper/media/desktop_media.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  for (final (name, pinLoopback) in [
    ('Согласует прямой ICE-TCP и передаёт данные', false),
    ('Согласует TCP между закреплёнными адресами loopback', true),
  ]) {
    testWidgets(name, (tester) async {
      await tester.runAsync(() async {
        const timeout = Duration(seconds: 15);
        // Соединение с собственным LAN-адресом ОС может провести через lo0.
        final address = pinLoopback ? InternetAddress.loopbackIPv4 : null;
        final viewer = await const DesktopMedia().openClient(
          onClosed: () {},
          tcpOnly: true,
          localLanAddress: address?.address,
          remoteLanAddress: address?.address,
        );
        RTCPeerConnection? host;
        try {
          final peer = host = await createPeerConnection({
            'iceServers': <Object>[],
            'sdpSemantics': 'unified-plan',
            'bundlePolicy': 'max-bundle',
            'tcpCandidatePolicy': 'enabled',
          });
          final received = Completer<String>();
          final channelReady = Completer<void>();
          peer.onDataChannel = (channel) {
            void checkState(RTCDataChannelState? state) {
              if (state == RTCDataChannelState.RTCDataChannelOpen &&
                  !channelReady.isCompleted) {
                channelReady.complete();
              }
            }

            channel.onDataChannelState = checkState;
            checkState(channel.state);
            channel.onMessage = (message) {
              if (!message.isBinary && !received.isCompleted) {
                received.complete(message.text);
              }
            };
          };

          await peer.setRemoteDescription(
            RTCSessionDescription(viewer.offer, 'offer'),
          );
          final gathered = Completer<void>();
          peer.onIceGatheringState = (state) {
            if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
                !gathered.isCompleted) {
              gathered.complete();
            }
          };
          await peer.setLocalDescription(await peer.createAnswer());
          await gathered.future.timeout(timeout);
          await viewer.complete((await peer.getLocalDescription())!.sdp!);

          await channelReady.future.timeout(timeout);

          final reports = await peer.getStats();
          final transport = reports.firstWhere(
            (report) => report.type == 'transport',
          );
          final pair = reports.firstWhere(
            (report) =>
                report.id == transport.values['selectedCandidatePairId'],
          );
          for (final key in ['localCandidateId', 'remoteCandidateId']) {
            final candidate = reports.firstWhere(
              (report) => report.id == pair.values[key],
            );
            expect(candidate.values['protocol'], 'tcp');
            if (address != null) {
              expect(
                candidate.values['address'] ?? candidate.values['ip'],
                address.address,
                reason: key,
              );
            }
          }

          // Этот тест запускает только канал данных. В обычном сеансе
          // при привязке к LAN ввод разрешается после первого кадра и
          // проверки выбранной пары кандидатов на стороне клиента.
          if (!pinLoopback) {
            final clock = Stopwatch()..start();
            while (!received.isCompleted && clock.elapsed < timeout) {
              viewer.sendInput('Проверка TCP');
              await Future<void>.delayed(const Duration(milliseconds: 100));
            }
            expect(await received.future.timeout(timeout), 'Проверка TCP');
          }
        } finally {
          await viewer.close();
          if (host != null) {
            await host.close();
            await host.dispose();
          }
        }
      });
    }, skip: !Platform.isMacOS && !Platform.isWindows);
  }
}
