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

  /// Channel identifier for peers supporting plain text sharing.
  static const label = 'clipboard-text-v1';

  /// Viewer request to start exchanging text.
  static const _hello = 'hello';

  /// Host acknowledgement of clipboard support.
  static const _ready = 'ready';

  /// Viewer request to stop sharing.
  static const _pause = 'pause';

  /// Distinguishes text from protocol commands.
  static const _textPrefix = 'text:';

  /// UTF-8 payload limit per update.
  static const _maxTextBytes = 60 * 1024;

  /// Reads local plain text or returns null for other formats.
  final Future<String?> Function() readText;

  /// Applies received text to the local clipboard.
  final Future<void> Function(String) writeText;

  /// Attempts delivery and reports whether the message was accepted.
  final Future<bool> Function(String) send;

  /// Delay between local checks and delivery retries.
  final Duration pollInterval;

  /// Active polling schedule.
  Timer? _timer;

  /// Baseline for detecting changes and suppressing echoes.
  String? _lastText;

  /// Latest remote text waiting for local application.
  String? _incoming;

  /// Whether this endpoint controls the sharing preference.
  bool _isViewer = false;

  /// Whether local sharing has been authorized.
  bool _enabled = false;

  /// Withdrawal still awaiting delivery.
  bool _pausePending = false;

  /// Whether a request for the current sharing interval was sent.
  bool _helloSent = false;

  /// Whether the host owes an acknowledgement.
  bool _readyPending = false;

  /// Whether a local baseline has been established.
  bool _initialized = false;

  /// Whether both peers have agreed to exchange text.
  bool _sharing = false;

  /// Prevents concurrent clipboard reads and writes.
  bool _busy = false;

  /// Whether further messages and polls must be ignored.
  bool _closed = false;

  /// Generation invalidating work from earlier preferences.
  int _revision = 0;

  /// Starts negotiation or requests a pause for the viewer.
  void setViewerEnabled(bool enabled) {
    if (_closed) return;
    _isViewer = true;
    if (_enabled == enabled) return;
    if (!enabled && _helloSent) _pausePending = true;
    _reset(enabled: enabled);
    if (enabled || _pausePending) _start();
  }

  /// Accepts protocol messages and queues eligible remote text.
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
    } else if (_sharing && message.length <= _maxTextBytes + _textPrefix.length && message.startsWith(_textPrefix)) {
      final text = message.substring(_textPrefix.length);
      if (_isShareable(text)) {
        _incoming = text;
        unawaited(_poll());
      }
    }
  }

  /// Invalidates outstanding work and clears the previous baseline.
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

  /// Starts periodic checks with an immediate attempt.
  void _start() {
    _timer ??= Timer.periodic(pollInterval, (_) => unawaited(_poll()));
    unawaited(_poll());
  }

  /// Advances negotiation and synchronizes changes without echoing received text.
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
      if (_closed || revision != _revision || _incoming != null || text == _lastText) {
        return;
      }
      if (text == null || !_isShareable(text) || await send('$_textPrefix$text')) {
        if (revision == _revision) _lastText = text;
      }
    } on Exception {
      // The OS or channel may be temporarily unavailable. Retry next tick.
    } finally {
      _busy = false;
    }
  }

  /// Checks whether a plain text update fits the channel budget.
  static bool _isShareable(String text) => text.isNotEmpty && text.length <= _maxTextBytes && utf8.encode(text).length <= _maxTextBytes;

  /// Stops polling and invalidates pending transfers.
  void close() {
    _closed = true;
    _reset(enabled: false);
  }
}
