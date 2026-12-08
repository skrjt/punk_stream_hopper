import 'package:flutter/widgets.dart';

/// Состояние рабочего пространства, команды сеанса и ввод удалённого стола
abstract class DesktopController extends ChangeNotifier {
  String get localName;
  String? get hostInvitation;
  List<({String name, String address})> get devices;
  bool get isConnecting;
  bool get isConnected;
  bool get isFullscreen;
  String? get statusMessage;

  /// Пропорции кадра для расчёта области удалённого ввода
  ///
  /// Может быть null, пока параметры первого кадра не получены
  double? get remoteAspectRatio;

  Future<void> startHosting({
    required int width,
    required int height,
    required int fps,
  });
  Future<void> stopHosting();
  Future<void> connect(String invitation);
  Future<void> disconnect();
  Future<void> setFullscreen(bool enabled);

  Widget buildSurface();

  void pointerMove(double x, double y);
  void pointerButton(int button, bool pressed, double x, double y);
  void scroll(double dx, double dy);
  void key(int usbHidUsage, bool pressed);
  void releaseInput();
}
