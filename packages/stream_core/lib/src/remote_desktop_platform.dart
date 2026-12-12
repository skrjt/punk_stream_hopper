import 'dart:math' as math;

import 'pairing_invitation.dart';

/// Целевые размеры и частота кадров при захвате экрана
typedef StreamProfile = ({int width, int height, int fps});

/// Размер рабочего стола в физических пикселях, отдельно от видеопотока.
typedef StreamDesktopSize = ({int width, int height});

/// Какой рабочий стол запрашивает зритель
enum StreamDisplayMode { primary, extended, existing, virtualPrimary }

const StreamProfile automaticStreamProfile = (
  width: 3840,
  height: 2160,
  fps: 60,
);

const StreamProfile automaticStreamQuality = (
  width: 2560,
  height: 1440,
  fps: 60,
);

const maxStreamDimension = 7680;
const maxStreamPixels = 3840 * 2160;

bool isValidStreamDesktopSize(StreamDesktopSize size) =>
    size.width >= 320 &&
    size.height >= 240 &&
    _isValidStreamFrameSize(size.width, size.height);

bool isValidStreamProfile(StreamProfile profile) =>
    profile.fps >= 1 &&
    (profile.fps <= 60 || profile.fps == 90 || profile.fps == 120) &&
    _isValidStreamFrameSize(profile.width, profile.height);

bool _isValidStreamFrameSize(int width, int height) =>
    width >= 2 &&
    width <= maxStreamDimension &&
    width.isEven &&
    height >= 2 &&
    height <= maxStreamDimension &&
    height.isEven &&
    width * height <= maxStreamPixels;

/// Подбирает размер рабочего стола в пределах бюджета пикселей 4K.
StreamProfile viewerStreamProfile({
  required double width,
  required double height,
  int fps = 60,
}) {
  if (width.isFinite && height.isFinite && width >= 320 && height >= 240) {
    final scale = math.min(
      1.0,
      math.min(
        math.sqrt(maxStreamPixels / width / height),
        math.min(maxStreamDimension / width, maxStreamDimension / height),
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

/// Вписывает видео в заданные размеры, сохраняя пропорции рабочего стола.
StreamProfile encodingProfileForDesktop(
  StreamProfile quality,
  StreamDesktopSize desktop,
) {
  final width = math.min(quality.width, desktop.width);
  final height = math.min(quality.height, desktop.height);
  return (
    width: math.max(
      2,
      math.min(width, height * desktop.width ~/ desktop.height) & ~1,
    ),
    height: math.max(
      2,
      math.min(height, width * desktop.height ~/ desktop.width) & ~1,
    ),
    fps: quality.fps,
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
