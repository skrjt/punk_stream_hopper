import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/widgets.dart';
import 'package:stream_core/stream_core.dart';
import 'package:stream_lan/stream_lan.dart';
import 'package:synchronized/synchronized.dart';

import '../workspace/desktop_controller.dart';
import 'desktop_client_session.dart';
import 'lan_desktop_platform.dart';
import 'stream_diagnostics.dart';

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
  final _qualityOperations = Lock();
  final _automaticFrameRate = AutomaticStreamFrameRate();
  late final StreamSubscription<List<DiscoveredPeer>> _discovery;
  DesktopClientSession? _client;
  HostSession? _host;
  LanPairingRequest? _pairingRequest;
  Completer<bool>? _pairingDecision;
  List<DiscoveredPeer> _devices = const [];
  bool _isConnecting = false;
  bool _isFullscreen = false;
  bool _showStreamDiagnostics = true;
  bool _clipboardSyncEnabled = true;
  bool _closed = false;
  bool _viewerActive = true;
  bool _reduceQualityWhenUnfocused = false;
  Timer? _backgroundDelay;
  MediaDesktopClientSession? _backgroundClient;
  int? _appliedAutomaticLimit;
  StreamProfile? _requestedStreamProfile;
  String? _status;

  @override
  String get localName => _platform.localName;

  @override
  String? get hostInvitation => _host?.invitation.code;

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
  bool get reduceQualityWhenUnfocused => _reduceQualityWhenUnfocused;

  @override
  bool get backgroundQualityRequested =>
      _shouldReduceQuality && _backgroundClient != null;

  @override
  int? get automaticFrameRateLimit =>
      _requestedStreamProfile == null ? _appliedAutomaticLimit : null;

  int? get _desiredAutomaticLimit =>
      _requestedStreamProfile == null ? _automaticFrameRate.limit : null;

  bool get _shouldReduceQuality =>
      _reduceQualityWhenUnfocused && !_viewerActive;

  @override
  StreamProfile? get requestedStreamProfile => _requestedStreamProfile;

  @override
  StreamDesktopSize? get requestedDesktopSize => switch (_client) {
    MediaDesktopClientSession(:final requestedDesktopSize) =>
      requestedDesktopSize,
    _ => null,
  };

  @override
  StreamDesktopSize? get actualDesktopSize => switch (_client) {
    MediaDesktopClientSession(:final actualDesktopSize) => actualDesktopSize,
    _ => null,
  };

  @override
  StreamProfile? get targetStreamProfile => switch (_client) {
    final MediaDesktopClientSession client => client.encodingProfile(
      _requestedStreamProfile,
    ),
    _ => _requestedStreamProfile,
  };

  @override
  void setShowStreamDiagnostics(bool visible) {
    _showStreamDiagnostics = visible;
    _notify();
  }

  @override
  bool get clipboardSyncEnabled => _clipboardSyncEnabled;

  @override
  void setClipboardSyncEnabled(bool enabled) {
    if (_clipboardSyncEnabled == enabled) return;
    _clipboardSyncEnabled = enabled;
    if (_client case final MediaDesktopClientSession client) {
      client.media.setClipboardSyncEnabled(enabled);
    }
    _notify();
  }

  @override
  void setReduceQualityWhenUnfocused(bool enabled) {
    if (_closed || _reduceQualityWhenUnfocused == enabled) return;
    _reduceQualityWhenUnfocused = enabled;
    final client = _client;
    if (client is MediaDesktopClientSession) _scheduleViewerQuality(client);
    _notify();
  }

  @override
  Future<void> updateStreamProfile(StreamProfile? profile) =>
      _qualityOperations.synchronized(() async {
        final client = _client;
        if (client is! MediaDesktopClientSession) {
          throw StateError('Настройки доступны в активном сеансе');
        }
        final encoding = client.encodingProfile(profile);
        final background = _shouldReduceQuality;
        if (background) _backgroundClient = client;
        final applied = await client.updateStreamProfile(
          background ? _backgroundProfile(encoding) : encoding,
        );
        if (!identical(_client, client)) return;
        _backgroundClient = background ? client : null;
        _requestedStreamProfile = profile;
        _automaticFrameRate.reset();
        _appliedAutomaticLimit = null;
        if (!background &&
            profile != null &&
            (applied.width < encoding.width ||
                applied.height < encoding.height)) {
          _status =
              'Текущий источник ограничивает поток до '
              '${applied.width} × ${applied.height}';
        } else {
          _status = null;
        }
        _notify();
      });

  /// Снижает нагрузку на видеотракт только у активного сеанса просмотра.
  void setViewerActive(bool active) {
    if (_closed || _viewerActive == active) return;
    _viewerActive = active;
    final client = _client;
    if (client is MediaDesktopClientSession) _scheduleViewerQuality(client);
    _notify();
  }

  void _scheduleViewerQuality(MediaDesktopClientSession client) {
    _backgroundDelay?.cancel();
    _backgroundDelay = null;
    if (!_shouldReduceQuality) {
      unawaited(_adjustViewerQuality(client));
    } else {
      _backgroundDelay = Timer(const Duration(milliseconds: 450), () {
        _backgroundDelay = null;
        unawaited(_adjustViewerQuality(client));
      });
    }
  }

  Future<void> _adjustViewerQuality(MediaDesktopClientSession client) =>
      _qualityOperations.synchronized(() async {
        if (_closed || !identical(_client, client)) return;
        final background = _shouldReduceQuality;
        final limit = _desiredAutomaticLimit;
        if (background == identical(_backgroundClient, client) &&
            (background || limit == _appliedAutomaticLimit)) {
          return;
        }
        final encoding = _currentEncoding(client);
        if (background) {
          _backgroundClient = client;
          _notify();
        }
        try {
          await client.updateStreamProfile(
            background ? _backgroundProfile(encoding) : encoding,
          );
          if (!background && identical(_client, client)) {
            _backgroundClient = null;
            _appliedAutomaticLimit = limit;
            _notify();
          }
        } catch (error) {
          if (!background && identical(_client, client)) {
            _automaticFrameRate.reset(_appliedAutomaticLimit);
          }
          stderr.writeln(
            'Не удалось автоматически изменить качество (${error.runtimeType})',
          );
        }
      });

  StreamProfile _backgroundProfile(StreamProfile encoding) {
    return encodingProfileForDesktop(
      (width: 1280, height: 720, fps: math.min(15, encoding.fps)),
      (width: encoding.width, height: encoding.height),
    );
  }

  StreamProfile _currentEncoding(MediaDesktopClientSession client) {
    final profile = client.encodingProfile(_requestedStreamProfile);
    final limit = _desiredAutomaticLimit;
    return limit == null
        ? profile
        : (width: profile.width, height: profile.height, fps: limit);
  }

  void _observeViewerDiagnostics() {
    final client = _client;
    if (client is! MediaDesktopClientSession ||
        !_viewerActive ||
        _requestedStreamProfile != null ||
        _backgroundClient != null) {
      return;
    }
    final sample = client.streamDiagnostics.value;
    if (sample == null || !_automaticFrameRate.observe(sample)) return;
    unawaited(_adjustViewerQuality(client));
  }

  @override
  Future<void> startHosting() => _hostOperations.synchronized(() async {
    if (_closed || _host != null) return;
    final host = _platform.host;
    if (host == null) {
      _status = 'На этой платформе доступен просмотр удалённого рабочего стола';
      _notify();
      return;
    }
    try {
      _host = await switch (host) {
        LanDesktopPlatform() => host.startDiscoverableHosting(
          approve: _approvePairing,
          onInvitationChanged: _notify,
        ),
        _ => host.startHosting(automaticStreamProfile),
      };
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
  Future<void> connect(
    String invitation, {
    StreamProfile? profile,
    StreamDesktopSize? desktopSize,
    StreamDisplayMode? displayMode,
    bool tcpOnly = false,
    bool lanOnly = false,
    Future<bool> Function(String code)? confirm,
  }) => _connect(profile, (onClosed) {
    final parsed = PairingInvitation.parse(invitation);
    final platform = _platform;
    if (platform is LanDesktopPlatform) {
      if (confirm == null) {
        return platform.connect(
          parsed,
          profile: profile,
          desktopSize: desktopSize,
          displayMode: displayMode,
          tcpOnly: tcpOnly,
          lanOnly: lanOnly,
          onClosed: onClosed,
        );
      }
      return platform.connectInvited(
        parsed,
        profile: profile,
        desktopSize: desktopSize,
        displayMode: displayMode,
        tcpOnly: tcpOnly,
        lanOnly: lanOnly,
        confirm: confirm,
        onClosed: onClosed,
      );
    }
    if (tcpOnly || lanOnly) {
      throw UnsupportedError(
        tcpOnly
            ? 'TCP-режим недоступен на этой платформе'
            : 'Локальный маршрут недоступен на этой платформе',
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
    StreamDesktopSize? desktopSize,
    StreamDisplayMode? displayMode,
    bool tcpOnly = false,
    bool lanOnly = false,
    required Future<bool> Function(String code) confirm,
  }) => _connect(profile, (onClosed) {
    final platform = _platform;
    if (platform is! LanDesktopPlatform) {
      throw StateError('Подключение из списка недоступно');
    }
    return platform.connectDiscovered(
      address,
      profile: profile,
      desktopSize: desktopSize,
      displayMode: displayMode,
      tcpOnly: tcpOnly,
      lanOnly: lanOnly,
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
      if (_client case final MediaDesktopClientSession client
          when _shouldReduceQuality) {
        _scheduleViewerQuality(client);
      }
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
    if (session is MediaDesktopClientSession) {
      session.media.setClipboardSyncEnabled(_clipboardSyncEnabled);
      session.streamDiagnostics.addListener(_observeViewerDiagnostics);
    }
  }

  Future<void> _closeClient() async {
    final session = _client;
    if (session == null) return;
    _client = null;
    _backgroundDelay?.cancel();
    _backgroundDelay = null;
    _backgroundClient = null;
    _automaticFrameRate.reset();
    _appliedAutomaticLimit = null;
    if (session is MediaDesktopClientSession) {
      session.streamDiagnostics.removeListener(_observeViewerDiagnostics);
    }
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
      UnsupportedError(:final message) => message,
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
