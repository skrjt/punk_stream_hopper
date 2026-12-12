import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

const maxNativeHevcFrameBytes = 2 * 1024 * 1024;
const _headerBytes = 20;
const _fragmentBytes = 48 * 1024 - _headerBytes;
const _wireVersion = 1;
const _sctpBufferLimit = 128 * 1024;
const _sctpPollInterval = Duration(milliseconds: 2);

typedef NativeHevcFrame = ({
  int sequence,
  int timestampUs,
  bool keyFrame,
  Uint8List data,
});

/// Buffers a short burst without dropping a frame that later frames reference.
final class NativeHevcFrameBuffer {
  static const _capacity = 3;
  final _pending = Queue<NativeHevcFrame>();

  bool _needsKeyFrame = true;
  bool get needsKeyFrame => _needsKeyFrame;
  bool get isNotEmpty => _pending.isNotEmpty;

  int add(NativeHevcFrame frame) {
    var discarded = 0;
    if (_pending.length >= _capacity) {
      discarded = _pending.length;
      waitForKeyFrame();
    }
    if (_needsKeyFrame && !frame.keyFrame) return discarded;
    _needsKeyFrame = false;
    _pending.addLast(frame);
    return discarded;
  }

  NativeHevcFrame removeFirst() => _pending.removeFirst();

  void waitForKeyFrame() {
    _needsKeyFrame = true;
    _pending.clear();
  }
}

/// Waits briefly for a transport burst to drain before restarting the GOP.
Future<bool> waitForNativeHevcSendWindow({
  required Future<int> Function() bufferedAmount,
  required bool Function() isOpen,
  required Duration budget,
}) async {
  if (!isOpen()) return false;
  final buffered = await bufferedAmount();
  if (buffered <= _sctpBufferLimit) return isOpen();

  final clock = Stopwatch()..start();
  while (isOpen()) {
    final remaining = budget - clock.elapsed;
    if (remaining <= Duration.zero) return false;
    await Future<void>.delayed(
      remaining < _sctpPollInterval ? remaining : _sctpPollInterval,
    );
    if (!isOpen()) return false;
    if (await bufferedAmount() <= _sctpBufferLimit) return isOpen();
  }
  return false;
}

Iterable<Uint8List> nativeHevcPackets(NativeHevcFrame frame) sync* {
  final size = frame.data.length;
  if (size == 0 ||
      size > maxNativeHevcFrameBytes ||
      frame.sequence <= 0 ||
      frame.sequence > 0xffffffff ||
      frame.timestampUs < 0) {
    throw ArgumentError('Некорректный кадр HEVC');
  }
  for (var offset = 0; offset < size; offset += _fragmentBytes) {
    final end = math.min(offset + _fragmentBytes, size);
    final packet = Uint8List(_headerBytes + end - offset);
    ByteData.sublistView(packet)
      ..setUint32(0, frame.sequence)
      ..setUint32(4, size)
      ..setInt64(8, frame.timestampUs)
      ..setUint16(16, offset ~/ _fragmentBytes)
      ..setUint8(18, frame.keyFrame ? 1 : 0)
      ..setUint8(19, _wireVersion);
    packet.setRange(_headerBytes, packet.length, frame.data, offset);
    yield packet;
  }
}

/// Хранит максимум один незаконченный кадр и игнорирует запоздавшие части.
final class NativeHevcAssembler {
  _PartialFrame? _pending;
  int _lastSequence = 0;

  bool get isIncomplete => _pending != null;

  NativeHevcFrame? push(Uint8List packet) {
    if (packet.length <= _headerBytes ||
        packet.length > _headerBytes + _fragmentBytes) {
      return null;
    }
    final header = ByteData.sublistView(packet);
    final sequence = header.getUint32(0);
    final size = header.getUint32(4);
    final timestampUs = header.getInt64(8);
    final index = header.getUint16(16);
    final flags = header.getUint8(18);
    final offset = index * _fragmentBytes;
    if (header.getUint8(19) != _wireVersion ||
        sequence <= _lastSequence ||
        size > maxNativeHevcFrameBytes ||
        timestampUs < 0 ||
        flags > 1 ||
        offset >= size ||
        packet.length !=
            _headerBytes + math.min(_fragmentBytes, size - offset)) {
      return null;
    }

    final previous = _pending;
    if (previous != null && sequence < previous.sequence) return null;
    final frame = previous != null && sequence == previous.sequence
        ? previous
        : _pending = _PartialFrame(sequence, timestampUs, flags == 1, size);
    if (frame.data.length != size ||
        frame.timestampUs != timestampUs ||
        frame.keyFrame != (flags == 1) ||
        frame.received[index]) {
      return null;
    }
    frame.data.setRange(
      offset,
      offset + packet.length - _headerBytes,
      packet,
      _headerBytes,
    );
    frame.received[index] = true;
    if (++frame.parts != frame.received.length) return null;

    _lastSequence = frame.sequence;
    _pending = null;
    return (
      sequence: frame.sequence,
      timestampUs: frame.timestampUs,
      keyFrame: frame.keyFrame,
      data: frame.data,
    );
  }
}

final class _PartialFrame {
  _PartialFrame(this.sequence, this.timestampUs, this.keyFrame, int size)
    : data = Uint8List(size),
      received = List.filled(
        (size + _fragmentBytes - 1) ~/ _fragmentBytes,
        false,
      );

  final int sequence;
  final int timestampUs;
  final bool keyFrame;
  final Uint8List data;
  final List<bool> received;
  int parts = 0;
}
