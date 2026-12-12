import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:stream_core/stream_core.dart';

import '../desktop/stream_diagnostics.dart';

/// Состояние рабочего пространства, команды сеанса и ввод удалённого стола
abstract class DesktopController extends ChangeNotifier {
  String get localName;
  String? get hostInvitation;
  List<({String name, String address})> get devices;
  bool get isConnecting;
  bool get isConnected;
  bool get isFullscreen;
  String? get statusMessage;
  ({String name, String code})? get pairingRequest => null;
  bool isTrustedDiscovered(String address) => false;
  ValueListenable<StreamDiagnostics?>? get streamDiagnostics => null;
  bool get showStreamDiagnostics => true;
  bool get reduceQualityWhenUnfocused => false;
  bool get clipboardSyncEnabled => true;
  bool get backgroundQualityRequested => false;
  int? get automaticFrameRateLimit => null;
  StreamProfile? get requestedStreamProfile => null;
  StreamDesktopSize? get requestedDesktopSize => null;
  StreamDesktopSize? get actualDesktopSize => null;
  StreamProfile? get targetStreamProfile => requestedStreamProfile;

  void decidePairing(bool approved) {}
  void setShowStreamDiagnostics(bool visible) {}
  void setReduceQualityWhenUnfocused(bool enabled) {}
  void setClipboardSyncEnabled(bool enabled) {}
  Future<void> updateStreamProfile(StreamProfile? profile) async {}

  /// Пропорции кадра для расчёта области удалённого ввода
  ///
  /// Может быть null, пока параметры первого кадра не получены
  double? get remoteAspectRatio;

  Future<void> startHosting();
  Future<void> stopHosting();
  Future<void> connect(
    String invitation, {
    StreamProfile? profile,
    StreamDesktopSize? desktopSize,
    StreamDisplayMode? displayMode,
    bool tcpOnly = false,
    bool lanOnly = false,
    Future<bool> Function(String code)? confirm,
  });
  Future<void> connectDiscovered(
    String address, {
    StreamProfile? profile,
    StreamDesktopSize? desktopSize,
    StreamDisplayMode? displayMode,
    bool tcpOnly = false,
    bool lanOnly = false,
    required Future<bool> Function(String code) confirm,
  });
  Future<void> disconnect();
  Future<void> setFullscreen(bool enabled);

  Widget buildSurface();

  void pointerMove(double x, double y);
  void pointerButton(int button, bool pressed, double x, double y);
  void scroll(double dx, double dy);
  void key(int usbHidUsage, bool pressed);
  void releaseInput();
}
