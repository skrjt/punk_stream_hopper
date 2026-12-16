import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

/// Maximum accepted encoded access unit size in bytes.
const maxNativeHevcFrameBytes = 2 * 1024 * 1024;

/// Bytes reserved for fragment metadata.
const _headerBytes = 20;

/// Payload budget per fragment after framing.
const _fragmentBytes = 48 * 1024 - _headerBytes;

/// Fragment format understood by the assembler.
const _wireVersion = 1;

/// Queued byte threshold for resuming transmission.
const _sctpBufferLimit = 128 * 1024;

/// Delay between transport capacity checks.
const _sctpPollInterval = Duration(milliseconds: 2);

/// Encoded access unit with sequence and microsecond timestamp.
typedef NativeHevcFrame = ({int sequence, int timestampUs, bool keyFrame, Uint8List data});

/// Buffers a short burst without dropping a frame that later frames reference.
/// Large keyframes can delay several dependent frames at high refresh rates.
final class NativeHevcFrameBuffer {
  NativeHevcFrameBuffer(int fps, {int Function()? nowUs, bool allowSmallBursts = false})
    : _capacity = (fps / 12).ceil().clamp(_normalCapacity, 10),
      _allowSmallBursts = allowSmallBursts && fps == 120,
      _clock = nowUs ?? _monotonicClock();

  /// Steady-state queue depth for dependent frames.
  static const _normalCapacity = 3;

  /// Maximum queue age in microseconds during a burst.
  static const _burstBudgetUs = 50000;

  /// Maximum frames retained before resynchronization.
  final int _capacity;

  /// Allow a short series of small delta frames after a late TCP read.
  final bool _allowSmallBursts;

  /// Monotonic timestamp source for queue age limits.
  final int Function() _clock;

  /// Frames awaiting consumption and their enqueue times.
  final _pending = Queue<({NativeHevcFrame frame, int queuedUs})>();

  /// Whether dependent frames must be discarded.
  bool _needsKeyFrame = true;

  /// Whether decoding requires a fresh independent frame.
  bool get needsKeyFrame => _needsKeyFrame;

  /// Whether a frame is available for immediate consumption.
  bool get isNotEmpty => _pending.isNotEmpty;

  /// Size in bytes of the next access unit.
  int get firstBytes => _pending.first.frame.data.length;

  /// Queued sequence numbers in delivery order.
  Iterable<int> get pendingSequences => _pending.map((entry) => entry.frame.sequence);

  /// Creates a relative microsecond clock for one buffer.
  static int Function() _monotonicClock() {
    final clock = Stopwatch()..start();
    return () => clock.elapsedMicroseconds;
  }

  /// A 104 ms stall on Linux released twelve tiny HEVC frames at once.
  /// Avoid losing the reference chain while the worker catches up. Keep the
  /// original deadline and capacity for large frames or sustained overload.
  bool _atCapacity(NativeHevcFrame next) {
    if (_pending.length < _capacity) return false;
    if (!_allowSmallBursts || _pending.length >= 14) return true;
    bool smallDelta(NativeHevcFrame frame) => !frame.keyFrame && frame.data.length <= 4096;
    return !smallDelta(next) || !_pending.every((entry) => smallDelta(entry.frame));
  }

  /// Enqueues a decodable frame and returns the number evicted on overflow.
  int add(NativeHevcFrame frame) {
    var discarded = 0;
    final now = _clock();
    if (_atCapacity(frame) || (_pending.length >= _normalCapacity && now - _pending.first.queuedUs >= _burstBudgetUs)) {
      discarded = _pending.length;
      waitForKeyFrame();
    }
    if (_needsKeyFrame && !frame.keyFrame) return discarded;
    _needsKeyFrame = false;
    _pending.addLast((frame: frame, queuedUs: now));
    return discarded;
  }

  /// Consumes the oldest buffered access unit.
  NativeHevcFrame removeFirst() => _pending.removeFirst().frame;

  /// Discards dependent frames until an independent frame arrives.
  void waitForKeyFrame() {
    _needsKeyFrame = true;
    _pending.clear();
  }
}

/// Flow control and packet framing for the HEVC data channel.
abstract final class NativeHevcWire {
  /// Waits briefly for a transport burst to drain before restarting the GOP.
  static Future<bool> waitForSendWindow({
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
      await Future<void>.delayed(remaining < _sctpPollInterval ? remaining : _sctpPollInterval);
      if (!isOpen()) return false;
      if (await bufferedAmount() <= _sctpBufferLimit) return isOpen();
    }
    return false;
  }

  /// Fragments a complete frame in transport order.
  static Iterable<Uint8List> packets(NativeHevcFrame frame) sync* {
    final size = frame.data.length;
    if (size == 0 || size > maxNativeHevcFrameBytes || frame.sequence <= 0 || frame.sequence > 0xffffffff || frame.timestampUs < 0) {
      throw ArgumentError('Invalid HEVC frame');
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
}

/// Keeps one incomplete frame and ignores late fragments.
final class NativeHevcAssembler {
  NativeHevcAssembler({this.onFirstFragment});

  /// Reports arrival of the first fragment for timing measurements.
  final void Function(int sequence, int size, bool keyFrame)? onFirstFragment;

  /// Partially assembled access unit.
  _PartialFrame? _pending;

  /// Sequence of the last fully assembled frame.
  int _lastSequence = 0;

  /// Whether a frame is awaiting additional fragments.
  bool get isIncomplete => _pending != null;

  /// Identifier of the incomplete frame when present.
  int? get partialSequence => _pending?.sequence;

  /// Consumes a fragment and returns a frame only when complete.
  NativeHevcFrame? push(Uint8List packet) {
    if (packet.length <= _headerBytes || packet.length > _headerBytes + _fragmentBytes) {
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
        packet.length != _headerBytes + math.min(_fragmentBytes, size - offset)) {
      return null;
    }

    final previous = _pending;
    if (previous != null && sequence < previous.sequence) return null;
    if (previous?.sequence != sequence) {
      onFirstFragment?.call(sequence, size, flags == 1);
    }
    final frame = previous != null && sequence == previous.sequence
        ? previous
        : _pending = _PartialFrame(sequence, timestampUs, flags == 1, size);
    if (frame.data.length != size || frame.timestampUs != timestampUs || frame.keyFrame != (flags == 1) || frame.received[index]) {
      return null;
    }
    frame.data.setRange(offset, offset + packet.length - _headerBytes, packet, _headerBytes);
    frame.received[index] = true;
    if (++frame.parts != frame.received.length) return null;

    _lastSequence = frame.sequence;
    _pending = null;
    return (sequence: frame.sequence, timestampUs: frame.timestampUs, keyFrame: frame.keyFrame, data: frame.data);
  }
}

/// Storage for one in-progress access unit.
final class _PartialFrame {
  _PartialFrame(this.sequence, this.timestampUs, this.keyFrame, int size)
    : data = Uint8List(size),
      received = List.filled((size + _fragmentBytes - 1) ~/ _fragmentBytes, false);

  /// Frame identifier shared by all fragments.
  final int sequence;

  /// Presentation time in microseconds.
  final int timestampUs;

  /// Whether the frame can start a decoding sequence.
  final bool keyFrame;

  /// Destination buffer sized to the declared frame length.
  final Uint8List data;

  /// Bitmap of the fragments already assembled.
  final List<bool> received;

  /// Number of fragments already accepted.
  int parts = 0;
}
