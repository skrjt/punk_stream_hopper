import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'lan_directory.dart';

/// Интерфейс и IPv4-адрес для объявления и прямого подключения к хосту.
typedef LanInterface = ({NetworkInterface network, InternetAddress address});

/// Выбирает локальный IPv4, отдавая предпочтение физическому адаптеру.
Future<LanInterface?> preferredLanInterface() async {
  final candidates = [
    for (final network in await _ipv4Interfaces())
      for (final address in network.addresses)
        if (_isLanAddress(address.address))
          (network: network, address: address),
  ];
  candidates.sort(
    (left, right) => _addressPriority(left).compareTo(_addressPriority(right)),
  );
  return candidates.firstOrNull;
}

/// Проверяет исходный IPv4, который ОС выбрала для соединения с хостом.
Future<bool> isDirectLanSource(InternetAddress source) async {
  if (!_isLanAddress(source.address)) return false;
  for (final network in await _ipv4Interfaces()) {
    if (!_virtualInterface.hasMatch(network.name) &&
        network.addresses.any((address) => address.address == source.address)) {
      return true;
    }
  }
  return false;
}

Future<List<NetworkInterface>> _ipv4Interfaces() => NetworkInterface.list(
  type: InternetAddressType.IPv4,
  includeLinkLocal: true,
);

bool _isLanAddress(String address) =>
    address.startsWith('192.168.') ||
    address.startsWith('10.') ||
    address.startsWith('169.254.') ||
    RegExp(r'^172\.(1[6-9]|2[0-9]|3[01])\.').hasMatch(address);

final _virtualInterface = RegExp(
  r'vpn|virtual|vethernet|wsl|docker|tunnel|wireguard|wintun|tailscale|zerotier|outline|^utun|^tun\d|^tap\d|^wg\d',
  caseSensitive: false,
);

int _addressPriority(LanInterface candidate) {
  if (candidate.address.isLinkLocal) return 2;
  return _virtualInterface.hasMatch(candidate.network.name) ? 1 : 0;
}

/// Обнаружение устройств по объявлениям в одном сегменте локальной сети
final class LanDiscovery {
  LanDiscovery._(this._receiver, this._fixedInterface) {
    _events = _receiver.listen(_onEvent, onError: _devices.addError);
    _heartbeat = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  static const _port = 37457;
  static final _group = InternetAddress('239.255.84.71');
  static final _broadcast = InternetAddress('255.255.255.255');
  static final _random = Random.secure();

  final RawDatagramSocket _receiver;
  // IP_BOUND_IF из <netinet/in.h>. Закрепляет отправку за интерфейсом macOS.
  static const _darwinBoundInterface = 25;

  final LanInterface? _fixedInterface;
  LanInterface? _joinedInterface;
  bool _joinedMulticast = false;
  bool _refreshing = false;
  Future<void>? _withdrawal;
  final _directory = LanDirectory();
  final _devices = StreamController<List<LanDevice>>();
  late final StreamSubscription<RawSocketEvent> _events;
  late final Timer _heartbeat;
  ({String address, int port, String presence, Uint8List packet})?
  _announcement;
  var _sendFailed = false;
  var _closed = false;

  /// Слушает общий порт, а отправку ведёт через отдельные сокеты.
  static Future<LanDiscovery> start({LanInterface? interface}) async {
    final receiver = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      _port,
      reuseAddress: true,
      reusePort: Platform.isMacOS,
    );
    final discovery = LanDiscovery._(receiver, interface);
    discovery._refresh();
    return discovery;
  }

  void _updateMulticastMembership(LanInterface? interface) {
    final previous = _joinedInterface;
    if (_joinedMulticast &&
        previous?.network.index == interface?.network.index &&
        previous?.address == interface?.address) {
      return;
    }
    if (_joinedMulticast) {
      try {
        _receiver.leaveMulticast(_group, previous?.network);
      } on SocketException {
        // При отключении интерфейса ОС могла уже удалить подписку.
      }
    }
    _joinedMulticast = false;
    _joinedInterface = interface;
    try {
      _receiver.joinMulticast(_group, interface?.network);
      _joinedMulticast = true;
    } on SocketException {
      // Пока доступен широковещательный приём, повторим подписку на следующем такте.
    }
  }

  /// Снимки видимых хостов; для одного подписчика
  Stream<List<LanDevice>> get devices => _devices.stream;

  String? deviceIdFor(String address) =>
      _directory.deviceIdFor(address, DateTime.now());

  /// Объявляет доступность хоста на указанном адресе
  void advertise({
    required String name,
    required String address,
    required int port,
    String? deviceId,
  }) {
    if (_closed) return;
    final previous = _announcement;
    final sameEndpoint = previous?.address == address && previous?.port == port;
    if (!sameEndpoint) stopAdvertising();
    final presence = sameEndpoint
        ? previous!.presence
        : List.generate(
            8,
            (_) => _random.nextInt(256),
          ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    _announcement = (
      address: address,
      port: port,
      presence: presence,
      packet: LanDirectory.announce(
        name,
        port,
        presence: presence,
        deviceId: deviceId,
      ),
    );
    _refresh();
  }

  /// Снимает локальное объявление с публикации
  void stopAdvertising() {
    final announcement = _announcement;
    if (announcement == null) return;
    _announcement = null;
    final now = DateTime.now();
    final packet = LanDirectory.withdraw(
      announcement.port,
      presence: announcement.presence,
    );
    _directory.observe(packet, announcement.address, now);
    _withdrawal = _withdraw(packet);
    _publish(now);
  }

  /// Отзывает объявление и закрывает сокеты.
  Future<void> close() async {
    if (_closed) return;
    stopAdvertising();
    _closed = true;
    _heartbeat.cancel();
    _receiver.close();
    await _withdrawal;
    await _events.cancel();
    // Поток может закрываться до появления первого подписчика
    unawaited(_devices.close());
  }

  void _onEvent(RawSocketEvent event) {
    if (_closed || event != RawSocketEvent.read) return;
    final now = DateTime.now();
    for (
      var packet = _receiver.receive();
      packet != null;
      packet = _receiver.receive()
    ) {
      _directory.observe(packet.data, packet.address.address, now);
    }
    _publish(now);
  }

  void _refresh() {
    if (!_refreshing) unawaited(_refreshNetwork());
    _publish(DateTime.now());
  }

  void _publish(DateTime now) {
    final announcement = _announcement;
    _devices.add(
      _directory.visible(
        now,
        ownAddress: announcement == null
            ? null
            : '${announcement.address}:${announcement.port}',
      ),
    );
  }

  Future<void> _refreshNetwork() async {
    _refreshing = true;
    try {
      final interface = _fixedInterface ?? await preferredLanInterface();
      if (_closed) return;
      _updateMulticastMembership(interface);
      final announcement = _announcement;
      if (announcement == null) return;
      bool isCurrent() => !_closed && identical(_announcement, announcement);
      final sent = await _send(announcement.packet, interface, isCurrent);
      if (isCurrent()) {
        if (!sent && !_sendFailed) {
          _devices.addError(
            const SocketException('Не удалось отправить объявление хоста'),
          );
        }
        _sendFailed = !sent;
      }
    } on SocketException catch (error) {
      if (!_closed && !_sendFailed) _devices.addError(error);
      _sendFailed = true;
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _withdraw(Uint8List packet) async {
    // Без подписки на multicast интерфейс всё ещё может принимать broadcast.
    final interface = _fixedInterface ?? _joinedInterface;
    await _send(packet, interface, () => true);
  }

  Future<bool> _send(
    Uint8List packet,
    LanInterface? interface,
    bool Function() isCurrent,
  ) async {
    final results = await Future.wait([
      _sendTo(packet, interface, _group, isCurrent),
      _sendTo(packet, interface, _broadcast, isCurrent),
    ]);
    return results.contains(true);
  }

  Future<bool> _sendTo(
    Uint8List packet,
    LanInterface? interface,
    InternetAddress destination,
    bool Function() isCurrent,
  ) async {
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(
        interface?.address ?? InternetAddress.anyIPv4,
        0,
      );
      if (!isCurrent()) return false;
      if (Platform.isMacOS && interface != null) {
        socket.setRawOption(
          RawSocketOption.fromInt(
            RawSocketOption.levelIPv4,
            _darwinBoundInterface,
            interface.network.index,
          ),
        );
      }
      if (destination == _group) {
        socket.multicastHops = 1;
        if (interface != null) {
          socket.setRawOption(
            RawSocketOption(
              RawSocketOption.levelIPv4,
              RawSocketOption.IPv4MulticastInterface,
              interface.address.rawAddress,
            ),
          );
        }
      } else {
        socket.broadcastEnabled = true;
      }
      // Ошибка send() может прийти через поток событий и закрыть сокет.
      // Следующее объявление использует новые сокеты.
      socket.readEventsEnabled = false;
      socket.writeEventsEnabled = false;
      socket.listen(null, onError: (Object _) {});
      return socket.send(packet, destination, _port) == packet.length;
    } on SocketException {
      return false;
    } finally {
      socket?.close();
    }
  }
}
