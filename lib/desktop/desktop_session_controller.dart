import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';
import 'package:synchronized/synchronized.dart';

import '../workspace/desktop_controller.dart';
import 'desktop_client_session.dart';

/// Состояние экрана и управление входящим и исходящим подключениями
final class DesktopSessionController extends DesktopController {
  DesktopSessionController({
    required this._platform,
    required this._fullscreen,
  }) {
    _discovery = _platform.devices.listen(
      _updateDevices,
      onError: _discoveryFailed,
    );
  }

  final RemoteDesktopPlatform<DesktopClientSession> _platform;
  final Future<void> Function(bool) _fullscreen;
  final _clientOperations = Lock();
  final _hostOperations = Lock();
  late final StreamSubscription<List<DiscoveredPeer>> _discovery;
  DesktopClientSession? _client;
  HostSession? _host;
  List<DiscoveredPeer> _devices = const [];
  bool _isConnecting = false;
  bool _isFullscreen = false;
  bool _closed = false;
  String? _status;

  @override
  String get localName => _platform.localName;

  @override
  String? get hostInvitation => _host?.invitation.code;

  @override
  List<DiscoveredPeer> get devices => _devices;

  @override
  bool get isConnecting => _isConnecting;

  @override
  bool get isConnected => _client != null;

  @override
  bool get isFullscreen => _isFullscreen;

  @override
  String? get statusMessage => _status;

  @override
  double? get remoteAspectRatio => _client?.aspectRatioChanges.value;

  @override
  Future<void> startHosting({
    required int width,
    required int height,
    required int fps,
  }) => _hostOperations.synchronized(() async {
    if (_closed || _host != null) return;
    final host = _platform.host;
    if (host == null) {
      _status = 'На этой платформе доступен просмотр удалённого рабочего стола';
      _notify();
      return;
    }
    try {
      _host = await host.startHosting((width: width, height: height, fps: fps));
      _status = null;
    } catch (error, stackTrace) {
      _recordFailure('Не удалось запустить трансляцию', error, stackTrace);
    }
    _notify();
  });

  @override
  Future<void> stopHosting() => _hostOperations.synchronized(() async {
    try {
      await _closeHost();
    } catch (error, stackTrace) {
      _recordFailure(
        'Не удалось корректно завершить трансляцию',
        error,
        stackTrace,
      );
    }
    _notify();
  });

  @override
  Future<void> connect(String invitation) =>
      _clientOperations.synchronized(() async {
        if (_closed || _client != null) return;
        _isConnecting = true;
        _status = null;
        _notify();
        try {
          await _openClient(PairingInvitation.parse(invitation));
        } catch (error, stackTrace) {
          _recordFailure('Не удалось подключиться', error, stackTrace);
        } finally {
          _isConnecting = false;
          _notify();
        }
      });

  @override
  Future<void> disconnect() => _clientOperations.synchronized(() async {
    try {
      await _closeClient();
    } catch (error, stackTrace) {
      _recordFailure('Не удалось корректно завершить сеанс', error, stackTrace);
    }
  });

  @override
  Future<void> setFullscreen(bool enabled) =>
      _clientOperations.synchronized(() async {
        if (_closed || (_client == null && enabled)) return;
        try {
          await _applyFullscreen(enabled);
        } catch (error, stackTrace) {
          _recordFailure(
            'Не удалось изменить полноэкранный режим',
            error,
            stackTrace,
          );
        }
        _notify();
      });

  @override
  Widget buildSurface() => _client?.buildSurface() ?? const SizedBox.shrink();

  @override
  void pointerMove(double x, double y) => _client?.sendInput(MovePointer(x, y));

  @override
  void pointerButton(int button, bool pressed, double x, double y) => _client
      ?.sendInput(PointerButton(button: button, pressed: pressed, x: x, y: y));

  @override
  void scroll(double dx, double dy) => _client?.sendInput(ScrollInput(dx, dy));

  @override
  void key(int usbHidUsage, bool pressed) =>
      _client?.sendInput(KeyboardInput(usbHidUsage, pressed: pressed));

  @override
  void releaseInput() => _client?.sendInput(const ReleaseInput());

  /// Завершает оба сеанса и закрывает сетевые ресурсы приложения
  Future<void> shutdown() async {
    if (_closed) return;
    _closed = true;
    try {
      await Future.wait([
        _discovery.cancel(),
        _clientOperations.synchronized(_closeClient),
        _hostOperations.synchronized(_closeHost),
      ]);
    } finally {
      await _platform.close();
    }
  }

  Future<void> _openClient(PairingInvitation invite) async {
    DesktopClientSession? owner;
    final session = await _platform.connect(
      invite,
      onClosed: () {
        unawaited(
          _clientOperations
              .synchronized(() async {
                if (owner == null || !identical(owner, _client)) return;
                _status = 'Удалённый сеанс завершён';
                await _closeClient();
              })
              .catchError((Object error, StackTrace stackTrace) {
                _recordFailure('Удалённый сеанс завершён', error, stackTrace);
              }),
        );
      },
    );
    owner = session;
    if (_closed) {
      await session.close();
      return;
    }
    _client = session;
    session.aspectRatioChanges.addListener(_notify);
  }

  Future<void> _closeClient() async {
    final session = _client;
    if (session == null) return;
    _client = null;
    session.aspectRatioChanges.removeListener(_notify);
    session.sendInput(const ReleaseInput());
    _notify();
    try {
      await session.close();
    } finally {
      await _applyFullscreen(false);
      _notify();
    }
  }

  Future<void> _closeHost() async {
    final host = _host;
    _host = null;
    await host?.close();
  }

  Future<void> _applyFullscreen(bool enabled) async {
    if (_isFullscreen == enabled) return;
    await _fullscreen(enabled);
    _isFullscreen = enabled;
  }

  void _updateDevices(List<DiscoveredPeer> values) {
    _devices = values;
    _notify();
  }

  void _discoveryFailed(Object error, StackTrace stackTrace) => _recordFailure(
    'Обнаружение устройств недоступно. Можно подключиться по приглашению',
    error,
    stackTrace,
  );

  void _recordFailure(String message, Object error, StackTrace stackTrace) {
    _status = switch (error) {
      SignalException() => error.toString(),
      FormatException() => error.message,
      TimeoutException() => '$message. Устройство не ответило вовремя',
      SocketException() => '$message. Проверьте сеть и запуск трансляции',
      _ => message,
    };
    stderr.writeln('$message (${error.runtimeType})\n$stackTrace');
    _notify();
  }

  void _notify() {
    if (!_closed) notifyListeners();
  }
}
