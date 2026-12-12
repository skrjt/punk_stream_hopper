import 'dart:async';
import 'dart:convert';

/// Synchronizes plain text when both endpoints speak the clipboard protocol.
final class ClipboardSync {
  ClipboardSync({
    required this.readText,
    required this.writeText,
    required this.send,
    this.pollInterval = const Duration(milliseconds: 150),
  });

  static const label = 'clipboard-text-v1';
  static const _hello = 'hello';
  static const _ready = 'ready';
  static const _pause = 'pause';
  static const _textPrefix = 'text:';
  static const _maxTextBytes = 60 * 1024;

  final Future<String?> Function() readText;
  final Future<void> Function(String) writeText;
  final Future<bool> Function(String) send;
  final Duration pollInterval;

  Timer? _timer;
  String? _lastText;
  String? _incoming;
  bool _isViewer = false;
  bool _enabled = false;
  bool _pausePending = false;
  bool _helloSent = false;
  bool _readyPending = false;
  bool _initialized = false;
  bool _sharing = false;
  bool _busy = false;
  bool _closed = false;
  int _revision = 0;

  void setViewerEnabled(bool enabled) {
    if (_closed) return;
    _isViewer = true;
    if (_enabled == enabled) return;
    if (!enabled && _helloSent) _pausePending = true;
    _reset(enabled: enabled);
    if (enabled || _pausePending) _start();
  }

  void receive(String message) {
    if (_closed) return;
    if (!_isViewer && message == _hello) {
      if (!_enabled) _reset(enabled: true);
      _readyPending = true;
      _start();
    } else if (!_isViewer && message == _pause) {
      _reset(enabled: false);
    } else if (_isViewer && _enabled && _helloSent && message == _ready) {
      _sharing = true;
    } else if (_sharing &&
        message.length <= _maxTextBytes + _textPrefix.length &&
        message.startsWith(_textPrefix)) {
      final text = message.substring(_textPrefix.length);
      if (_isShareable(text)) {
        _incoming = text;
        unawaited(_poll());
      }
    }
  }

  void _reset({required bool enabled}) {
    _revision++;
    _enabled = enabled;
    _timer?.cancel();
    _timer = null;
    _initialized = false;
    _helloSent = false;
    _sharing = false;
    _readyPending = false;
    _lastText = null;
    _incoming = null;
  }

  void _start() {
    _timer ??= Timer.periodic(pollInterval, (_) => unawaited(_poll()));
    unawaited(_poll());
  }

  Future<void> _poll() async {
    if (_busy || _closed) return;
    _busy = true;
    final revision = _revision;
    try {
      if (_pausePending) {
        if (!await send(_pause)) return;
        _pausePending = false;
      }
      if (_closed || revision != _revision || !_enabled) {
        if (!_enabled && !_pausePending) {
          _timer?.cancel();
          _timer = null;
        }
        return;
      }
      if (!_initialized) {
        final initial = await readText();
        if (_closed || revision != _revision) return;
        _lastText = initial;
        _initialized = true;
      }
      if (_closed) return;
      if (_isViewer && !_helloSent) {
        // Mark before sending so an immediate reply can be accepted.
        _helloSent = true;
        final sent = await send(_hello);
        if (_closed || revision != _revision) return;
        if (!sent) _helloSent = false;
      }
      if (_readyPending) {
        _sharing = true;
        final sent = await send(_ready);
        if (_closed || revision != _revision) return;
        if (sent) _readyPending = false;
      }
      if (_closed || !_sharing) return;
      if (_incoming case final text?) {
        await writeText(text);
        if (_closed || revision != _revision) return;
        _lastText = text;
        if (_incoming == text) _incoming = null;
        return;
      }
      final text = await readText();
      if (_closed ||
          revision != _revision ||
          _incoming != null ||
          text == _lastText) {
        return;
      }
      if (text == null ||
          !_isShareable(text) ||
          await send('$_textPrefix$text')) {
        if (revision == _revision) _lastText = text;
      }
    } on Exception {
      // The OS or channel may be temporarily unavailable. Retry next tick.
    } finally {
      _busy = false;
    }
  }

  static bool _isShareable(String text) =>
      text.isNotEmpty &&
      text.length <= _maxTextBytes &&
      utf8.encode(text).length <= _maxTextBytes;

  void close() {
    _closed = true;
    _reset(enabled: false);
  }
}
