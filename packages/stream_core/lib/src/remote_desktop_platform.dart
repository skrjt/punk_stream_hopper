import 'dart:math' as math;

import 'pairing_invitation.dart';

/// Целевые размеры и частота кадров при захвате экрана
typedef StreamProfile = ({int width, int height, int fps});

/// Какой рабочий стол запрашивает зритель
enum StreamDisplayMode { primary, extended }

const StreamProfile automaticStreamProfile = (
  width: 3840,
  height: 2160,
  fps: 60,
);

/// Подбирает размер рабочего стола под экран зрителя в пределах 4K.
StreamProfile viewerStreamProfile({
  required double width,
  required double height,
  int fps = 60,
}) {
  if (width.isFinite && height.isFinite && width >= 320 && height >= 240) {
    final scale = math.min(
      1.0,
      math.min(
        automaticStreamProfile.width / width,
        automaticStreamProfile.height / height,
      ),
    );
    final pixelsWide = (width * scale).floor() & ~1;
    final pixelsHigh = (height * scale).floor() & ~1;
    if (pixelsWide >= 320 && pixelsHigh >= 240) {
      return (width: pixelsWide, height: pixelsHigh, fps: fps);
    }
  }
  return (
    width: automaticStreamProfile.width,
    height: automaticStreamProfile.height,
    fps: fps,
  );
}

/// Устройство, объявившее адрес в локальной сети
typedef DiscoveredPeer = ({String name, String address});

/// Минимальный прикладной контракт для прямого подключения
abstract interface class RemoteDesktopPlatform<T extends ClientSession> {
  /// Имя локального устройства для отображения
  String get localName;

  /// Видимые хосты без информации о доверии
  Stream<List<DiscoveredPeer>> get devices;

  /// Возможность запустить входящий сеанс
  ///
  /// Может быть null для платформ, которые поддерживают только просмотр
  HostGateway? get host;

  /// Подключается к хосту по одноразовому приглашению
  Future<T> connect(
    PairingInvitation invitation, {
    required void Function() onClosed,
    StreamProfile? profile,
  });

  /// Прекращает обнаружение и закрывает собственные ресурсы
  Future<void> close();
}

/// Возможность принимать подключение и захватывать локальный экран
abstract interface class HostGateway {
  /// Запускает локальный хост с указанными настройками захвата
  Future<HostSession> startHosting(StreamProfile profile);
}

/// Владение активным исходящим подключением
abstract interface class ClientSession {
  /// Закрывает подключение и освобождает его ресурсы
  Future<void> close();
}

/// Владение локальной трансляцией и приглашением
abstract interface class HostSession {
  /// Код для первого подключения
  PairingInvitation get invitation;

  /// Останавливает трансляцию и закрывает текущий сеанс
  Future<void> close();
}
