import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/media/direct_hevc_tcp.dart';

void main() {
  test('TCP доставляет целые кадры после аутентификации и паузы', () async {
    final server = await DirectHevcTcpServer.bind(InternetAddress.loopbackIPv4);
    addTearDown(server.close);
    final client = await DirectHevcTcpConnection.connect(
      InternetAddress.loopbackIPv4,
      server.port,
      server.key,
    );
    addTearDown(client.close);
    final host = await server.accepted;
    addTearDown(host.close);

    final first = (
      sequence: 1,
      timestampUs: 0,
      keyFrame: true,
      data: Uint8List.fromList(List.generate(225000, (i) => i & 255)),
    );
    final second = (
      sequence: 2,
      timestampUs: 1000000,
      keyFrame: false,
      data: Uint8List.fromList([1, 4, 6]),
    );
    var clock = 0;
    final headers = <(int, int, bool, int)>[];
    final received = client
        .readFrames(
          nowUs: () => ++clock,
          onHeader: (seq, length, key, time) =>
              headers.add((seq, length, key, time)),
        )
        .take(2)
        .toList();
    await host.send(first);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    await host.send(second);
    final frames = await received;
    expect(headers, [(1, 225000, true, 1), (2, 3, false, 2)]);

    expect(frames.map((frame) => frame.sequence), [1, 2]);
    expect(frames.map((frame) => frame.keyFrame), [true, false]);
    expect(frames.last.timestampUs, 1000000);
    expect(frames.first.data, first.data);
    expect(frames.last.data, second.data);
  });

  test('Ошибочный ключ не расходует адрес одноразового подключения', () async {
    final server = await DirectHevcTcpServer.bind(InternetAddress.loopbackIPv4);
    addTearDown(server.close);
    final differentKey = Uint8List.fromList(server.key);
    differentKey[0] ^= 1;
    await expectLater(
      DirectHevcTcpConnection.connect(
        InternetAddress.loopbackIPv4,
        server.port,
        differentKey,
      ),
      throwsA(isA<FormatException>()),
    );
    final client = await DirectHevcTcpConnection.connect(
      InternetAddress.loopbackIPv4,
      server.port,
      server.key,
    );
    addTearDown(client.close);
    addTearDown((await server.accepted).close);
  });
}
