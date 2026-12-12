import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/media/native_hevc_wire.dart';

NativeHevcFrame _frame(int sequence, int size) => (
  sequence: sequence,
  timestampUs: sequence * 16667,
  keyFrame: sequence.isOdd,
  data: Uint8List(size)..[0] = sequence,
);

void main() {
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
