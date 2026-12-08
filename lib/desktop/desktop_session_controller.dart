import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/widgets.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';
import 'package:synchronized/synchronized.dart';

import '../workspace/desktop_controller.dart';
import 'desktop_client_session.dart';
import 'host_display.dart';
import 'lan_desktop_platform.dart';
import 'stream_diagnostics.dart';

/// Состояние экрана и управление входящим и исходящим подключениями
final class DesktopSessionController extends DesktopController {
  DesktopSessionController({
    required this._platform,
    required this._fullscreen,
    this._preferredDisplay,
    this._rememberDisplay,
  }) {
    _discovery = _platform.devices.listen(
      _updateDevices,
      onError: _discoveryFailed,
    );
  }

  final RemoteDesktopPlatform<DesktopClientSession> _platform;
  final Future<void> Function(bool) _fullscreen;
  final Future<void> Function(HostDisplay)? _rememberDisplay;
  final _clientOperations = Lock();
  final _hostOperations = Lock();
  late final StreamSubscription<List<DiscoveredPeer>> _discovery;
  DesktopClientSession? _client;
  HostSession? _host;
  LanPairingRequest? _pairingRequest;
  Completer<bool>? _pairingDecision;
  List<DiscoveredPeer> _devices = const [];
  bool _isConnecting = false;
  bool _isFullscreen = false;
  bool _showStreamDiagnostics = true;
  bool _closed = false;
  HostDisplay? _preferredDisplay;
  StreamProfile? _requestedStreamProfile;
  String? _status;

  @override
  String get localName => _platform.localName;

  @override
  String? get hostInvitation => _host?.invitation.code;

  @override
  bool get supportsVirtualDisplays => _platform.host is DisplaySelectingHost;

  @override
  LanPairingRequest? get pairingRequest => _pairingRequest;

  @override
  void decidePairing(bool approved) {
    final decision = _pairingDecision;
    if (decision != null && !decision.isCompleted) {
      decision.complete(approved);
    }
  }

  @override
  HostDisplay get preferredHostDisplay =>
      _preferredDisplay ?? super.preferredHostDisplay;

  @override
  List<DiscoveredPeer> get devices => _devices;

  @override
  bool get isConnecting => _isConnecting;

  @override
  bool get isConnected => _client != null;

  @override
  bool get isFullscreen => _isFullscreen;

  @override
  String? get statusMessage =>
      _status ??
      switch (_platform) {
        final LanDesktopPlatform platform => platform.trustStorageMessage,
        _ => null,
      };

  @override
  double? get remoteAspectRatio => _client?.aspectRatioChanges.value;

  @override
  ValueListenable<StreamDiagnostics?>? get streamDiagnostics =>
      switch (_client) {
        MediaDesktopClientSession(:final streamDiagnostics) =>
          streamDiagnostics,
        _ => null,
      };

  @override
  bool get showStreamDiagnostics => _showStreamDiagnostics;

  @override
  StreamProfile? get requestedStreamProfile => _requestedStreamProfile;

  @override
  void setShowStreamDiagnostics(bool visible) {
    _showStreamDiagnostics = visible;
    _notify();
  }

  @override
  Future<void> updateStreamProfile(StreamProfile? profile) async {
    final client = _client;
    if (client is! MediaDesktopClientSession) {
      throw StateError('Настройки доступны в активном сеансе');
    }
    final applied = await client.updateStreamProfile(
      profile ?? automaticStreamProfile,
    );
    if (!identical(_client, client)) return;
    _requestedStreamProfile = profile;
    if (profile != null &&
        (applied.width < profile.width || applied.height < profile.height)) {
      _status =
          'Текущий источник ограничивает поток до '
          '${applied.width} × ${applied.height}';
    } else {
      _status = null;
    }
    _notify();
  }

  @override
  Future<void> startHosting({HostDisplay display = HostDisplay.primary}) =>
      _hostOperations.synchronized(() async {
        if (_closed || _host != null) return;
        final host = _platform.host;
        if (host == null) {
          _status =
              'На этой платформе доступен просмотр удалённого рабочего стола';
          _notify();
          return;
        }
        try {
          _host = await switch (host) {
            LanDesktopPlatform() => host.startDiscoverableHosting(
              display: display,
              approve: _approvePairing,
              onInvitationChanged: _notify,
            ),
            DisplaySelectingHost() => host.startHostingOn(display),
            _ => host.startHosting(automaticStreamProfile),
          };
          _status = null;
          await _saveDisplayPreference(display);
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

  Future<void> _saveDisplayPreference(HostDisplay display) async {
    if (!supportsVirtualDisplays) return;
    _preferredDisplay = display;
    try {
      await _rememberDisplay?.call(display);
    } catch (error) {
      stderr.writeln(
        'Не удалось запомнить выбранный дисплей (${error.runtimeType})',
      );
    }
  }

  @override
  Future<void> connect(
    String invitation, {
    StreamProfile? profile,
    Future<bool> Function(String code)? confirm,
  }) => _connect(profile, (onClosed) {
    final parsed = PairingInvitation.parse(invitation);
    final platform = _platform;
    if (confirm != null && platform is LanDesktopPlatform) {
      return platform.connectInvited(
        parsed,
        profile: profile,
        confirm: confirm,
        onClosed: onClosed,
      );
    }
    return platform.connect(parsed, profile: profile, onClosed: onClosed);
  });

  @override
  bool isTrustedDiscovered(String address) => switch (_platform) {
    final LanDesktopPlatform platform => platform.isTrustedDiscovered(address),
    _ => false,
  };

  @override
  Future<void> connectDiscovered(
    String address, {
    StreamProfile? profile,
    required Future<bool> Function(String code) confirm,
  }) => _connect(profile, (onClosed) {
    final platform = _platform;
    if (platform is! LanDesktopPlatform) {
      throw StateError('Подключение из списка недоступно');
    }
    return platform.connectDiscovered(
      address,
      profile: profile,
      confirm: confirm,
      onClosed: onClosed,
    );
  });

  Future<void> _connect(
    StreamProfile? profile,
    Future<DesktopClientSession> Function(VoidCallback onClosed) open,
  ) => _clientOperations.synchronized(() async {
    if (_closed || _client != null) return;
    _isConnecting = true;
    _status = null;
    _notify();
    try {
      await _openClient(open);
      if (_client != null) _requestedStreamProfile = profile;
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

  Future<void> _openClient(
    Future<DesktopClientSession> Function(VoidCallback onClosed) open,
  ) async {
    DesktopClientSession? owner;
    final session = await open(() {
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
    });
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
    decidePairing(false);
    await host?.close();
  }

  Future<bool> _approvePairing(LanPairingRequest request) async {
    if (_closed || _host == null || _pairingDecision != null) return false;
    final decision = Completer<bool>();
    _pairingDecision = decision;
    _pairingRequest = request;
    _notify();
    try {
      return await decision.future.timeout(
        const Duration(seconds: 45),
        onTimeout: () => false,
      );
    } finally {
      _pairingDecision = null;
      _pairingRequest = null;
      _notify();
    }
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
      PlatformException(:final message)
          when error.code.startsWith('macos_host_') && message != null =>
        message,
      SignalException() => error.toString(),
      LanPairingException(status: HttpStatus.notFound) => 'Обновите Punk Stream Hopper на удалённом ПК для сопряжения с подтверждением',
      LanPairingException() => error.toString(),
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
