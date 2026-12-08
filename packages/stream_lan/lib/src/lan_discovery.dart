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
  LanDiscovery._(this._receiver, this._multicastSender, this._broadcastSender) {
    _events = _receiver.listen(_onEvent, onError: _devices.addError);
    _heartbeat = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  static const _port = 37457;
  static final _group = InternetAddress('239.255.84.71');
  static final _broadcast = InternetAddress('255.255.255.255');
  static final _random = Random.secure();

  final RawDatagramSocket _receiver;
  final RawDatagramSocket? _multicastSender;
  final RawDatagramSocket? _broadcastSender;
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
    final preferred =
        interface ??
        await preferredLanInterface().onError<SocketException>((_, _) => null);
    final receiver = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      _port,
      reuseAddress: true,
      reusePort: Platform.isMacOS,
    );
    RawDatagramSocket? multicastSender;
    try {
      try {
        receiver.joinMulticast(_group, preferred?.network);
      } on SocketException {
        // Этот сокет уже может принимать широковещательные пакеты.
      }
      final address = preferred?.address ?? InternetAddress.anyIPv4;
      multicastSender = await _openSender(address, (socket) {
        socket.multicastHops = 1;
        if (preferred == null) return;
        socket.setRawOption(
          RawSocketOption(
            RawSocketOption.levelIPv4,
            RawSocketOption.IPv4MulticastInterface,
            preferred.address.rawAddress,
          ),
        );
      });
      final broadcastSender = await _openSender(address, (socket) {
        socket.broadcastEnabled = true;
      });
      return LanDiscovery._(receiver, multicastSender, broadcastSender);
    } catch (_) {
      multicastSender?.close();
      receiver.close();
      rethrow;
    }
  }

  static Future<RawDatagramSocket?> _openSender(
    InternetAddress address,
    void Function(RawDatagramSocket) configure,
  ) async {
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(address, 0);
      configure(socket);
      socket.readEventsEnabled = false;
      socket.writeEventsEnabled = false;
      return socket;
    } on SocketException {
      socket?.close();
      return address == InternetAddress.anyIPv4
          ? null
          : _openSender(InternetAddress.anyIPv4, configure);
    } catch (_) {
      socket?.close();
      rethrow;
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
    _send(packet);
    _publish(now);
  }

  /// Отзывает объявление и закрывает сокеты.
  Future<void> close() async {
    if (_closed) return;
    stopAdvertising();
    _closed = true;
    _heartbeat.cancel();
    _receiver.close();
    _multicastSender?.close();
    _broadcastSender?.close();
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
    if (_announcement case final announcement?) _send(announcement.packet);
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

  void _send(Uint8List packet) {
    // На разных сетях может быть доступен только один из способов доставки.
    final multicastError = _trySend(_multicastSender, packet, _group);
    final broadcastError = _trySend(_broadcastSender, packet, _broadcast);
    final failed = multicastError != null && broadcastError != null;
    if (failed && !_sendFailed) _devices.addError(multicastError);
    _sendFailed = failed;
  }

  SocketException? _trySend(
    RawDatagramSocket? sender,
    Uint8List packet,
    InternetAddress destination,
  ) {
    try {
      if (sender?.send(packet, destination, _port) == packet.length)
        return null;
      return const SocketException('Не удалось отправить объявление хоста');
    } on SocketException catch (error) {
      return error;
    }
  }
}
