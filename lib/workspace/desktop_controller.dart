import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:stream_core/stream_core.dart';

import '../desktop/host_display.dart';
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
  bool get supportsVirtualDisplays => false;
  ({String name, String code})? get pairingRequest => null;
  bool isTrustedDiscovered(String address) => false;
  ValueListenable<StreamDiagnostics?>? get streamDiagnostics => null;
  bool get showStreamDiagnostics => true;
  StreamProfile? get requestedStreamProfile => null;

  void decidePairing(bool approved) {}
  void setShowStreamDiagnostics(bool visible) {}
  Future<void> updateStreamProfile(StreamProfile? profile) async {}

  /// Источник захвата, предлагаемый при открытии хаба.
  HostDisplay get preferredHostDisplay =>
      supportsVirtualDisplays ? HostDisplay.virtual : HostDisplay.primary;

  /// Пропорции кадра для расчёта области удалённого ввода
  ///
  /// Может быть null, пока параметры первого кадра не получены
  double? get remoteAspectRatio;

  Future<void> startHosting({HostDisplay display = HostDisplay.primary});
  Future<void> stopHosting();
  Future<void> connect(
    String invitation, {
    StreamProfile? profile,
    Future<bool> Function(String code)? confirm,
  });
  Future<void> connectDiscovered(
    String address, {
    StreamProfile? profile,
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
