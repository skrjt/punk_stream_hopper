import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:stream_core/stream_core.dart';

import '../desktop/stream_diagnostics.dart';

enum StreamPresentation { contain, cover }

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
  StreamPresentation get streamPresentation => StreamPresentation.contain;
  StreamProfile? get requestedStreamProfile => null;

  void decidePairing(bool approved) {}
  void setShowStreamDiagnostics(bool visible) {}
  void setStreamPresentation(StreamPresentation presentation) {}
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
    StreamDisplayMode? displayMode,
    Future<bool> Function(String code)? confirm,
  });
  Future<void> connectDiscovered(
    String address, {
    StreamProfile? profile,
    StreamDisplayMode? displayMode,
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
