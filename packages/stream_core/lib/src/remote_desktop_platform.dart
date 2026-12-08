import 'pairing_invitation.dart';

/// Целевые размеры и частота кадров при захвате экрана
typedef StreamProfile = ({int width, int height, int fps});

const StreamProfile automaticStreamProfile = (
  width: 3840,
  height: 2160,
  fps: 60,
);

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
