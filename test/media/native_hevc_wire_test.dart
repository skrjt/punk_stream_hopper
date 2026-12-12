import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/media/native_hevc_wire.dart';

NativeHevcFrame _frame(int sequence, int size, {bool? keyFrame}) => (
  sequence: sequence,
  timestampUs: sequence * 16667,
  keyFrame: keyFrame ?? sequence.isOdd,
  data: Uint8List(size)..[0] = sequence,
);

void main() {
  test('Короткий всплеск SCTP пережидается без сброса кадра', () async {
    var polls = 0;
    expect(
      await waitForNativeHevcSendWindow(
        bufferedAmount: () async => ++polls == 1 ? 160 * 1024 : 64 * 1024,
        isOpen: () => true,
        budget: const Duration(milliseconds: 100),
      ),
      isTrue,
    );
    expect(polls, 2);
  });

  test('Перегруженный или закрытый канал не задерживает очередь', () async {
    expect(
      await waitForNativeHevcSendWindow(
        bufferedAmount: () async => 160 * 1024,
        isOpen: () => true,
        budget: Duration.zero,
      ),
      isFalse,
    );

    var open = true;
    expect(
      await waitForNativeHevcSendWindow(
        bufferedAmount: () async {
          open = false;
          return 0;
        },
        isOpen: () => open,
        budget: const Duration(milliseconds: 100),
      ),
      isFalse,
    );
  });

  test('Буфер сохраняет порядок зависимых кадров при коротком всплеске', () {
    final buffer = NativeHevcFrameBuffer()
      ..add(_frame(1, 200))
      ..add(_frame(2, 200))
      ..add(_frame(3, 200, keyFrame: false));

    expect(buffer.removeFirst().sequence, 1);
    expect(buffer.add(_frame(4, 200)), 0);
    expect(List.generate(3, (_) => buffer.removeFirst().sequence), [2, 3, 4]);
    expect(buffer.isNotEmpty, isFalse);
    expect(buffer.needsKeyFrame, isFalse);
  });

  test('После переполнения буфер возобновляется с ключевого кадра', () {
    final buffer = NativeHevcFrameBuffer()
      ..add(_frame(1, 200))
      ..add(_frame(2, 200))
      ..add(_frame(3, 200, keyFrame: false));

    expect(buffer.add(_frame(4, 200)), 3);
    expect(buffer.needsKeyFrame, isTrue);
    buffer.add(_frame(5, 200, keyFrame: false));
    expect(buffer.isNotEmpty, isFalse);
    buffer.add(_frame(6, 200, keyFrame: true));
    buffer.add(_frame(7, 200, keyFrame: false));
    expect(List.generate(2, (_) => buffer.removeFirst().sequence), [6, 7]);
    expect(buffer.needsKeyFrame, isFalse);
  });

  test('Собирает фрагменты кадра в произвольном порядке без дубликатов', () {
    final frame = _frame(1, 150000);
    final packets = nativeHevcPackets(frame).toList();
    final assembler = NativeHevcAssembler();

    expect(assembler.push(packets.last), isNull);
    expect(assembler.push(packets.last), isNull);
    NativeHevcFrame? result;
    for (final packet in packets.reversed.skip(1)) {
      result = assembler.push(packet);
    }

    expect(result?.data, frame.data);
    expect(result?.sequence, frame.sequence);
    expect(result?.timestampUs, frame.timestampUs);
    expect(result?.keyFrame, isTrue);
    expect(assembler.push(packets.last), isNull);
  });

  test('Отбрасывает незаконченный старый кадр при получении нового', () {
    final older = nativeHevcPackets(_frame(1, 150000)).toList();
    final newer = nativeHevcPackets(_frame(2, 200));
    final assembler = NativeHevcAssembler();
    expect(assembler.push(older.first), isNull);
    expect(assembler.push(newer.single)?.sequence, 2);
    for (final packet in older.skip(1)) {
      expect(assembler.push(packet), isNull);
    }
  });

  test('Отклоняет неподдерживаемые и неполные пакеты', () {
    final packet = nativeHevcPackets(_frame(1, 200)).single;
    final assembler = NativeHevcAssembler();
    final oversized = Uint8List.fromList(packet);
    ByteData.sublistView(oversized).setUint32(4, 0x7fffffff);
    expect(assembler.push(oversized), isNull);
    expect(assembler.push(Uint8List.sublistView(packet, 0, 4)), isNull);
    expect(assembler.push(Uint8List.sublistView(packet, 0, 40)), isNull);
    expect(assembler.push(packet)?.sequence, 1);
  });
}
