import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'lan_directory.dart';

/// Обнаружение устройств по объявлениям в одном сегменте локальной сети
final class LanDiscovery {
  LanDiscovery._(this._socket) {
    _events = _socket.listen(_onEvent, onError: _devices.addError);
    _heartbeat = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  static const _port = 37457;
  static final _group = InternetAddress('239.255.84.71');

  final RawDatagramSocket _socket;
  final _directory = LanDirectory();
  final _devices = StreamController<List<LanDevice>>();
  late final StreamSubscription<RawSocketEvent> _events;
  late final Timer _heartbeat;
  Uint8List? _announcement;
  String? _ownAddress;

  /// Запускает обнаружение, позволяя нескольким процессам слушать один порт
  static Future<LanDiscovery> start() async {
    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      _port,
      reuseAddress: true,
    );
    try {
      socket.multicastHops = 1;
      socket.joinMulticast(_group);
      return LanDiscovery._(socket);
    } catch (_) {
      socket.close();
      rethrow;
    }
  }

  /// Снимки видимых хостов; для одного подписчика
  Stream<List<LanDevice>> get devices => _devices.stream;

  /// Объявляет доступность хоста на указанном адресе
  void advertise({
    required String name,
    required String address,
    required int port,
  }) {
    _ownAddress = '$address:$port';
    _announcement = LanDirectory.announce(name, port);
    _refresh();
  }

  /// Снимает локальное объявление с публикации
  void stopAdvertising() {
    _ownAddress = null;
    _announcement = null;
  }

  /// Останавливает объявления и закрывает сокет
  Future<void> close() async {
    _heartbeat.cancel();
    _socket.close();
    await _events.cancel();
    // Поток может закрываться до появления первого подписчика
    unawaited(_devices.close());
  }

  void _onEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final now = DateTime.now();
    for (
      var packet = _socket.receive();
      packet != null;
      packet = _socket.receive()
    ) {
      _directory.observe(packet.data, packet.address.address, now);
    }
    _devices.add(_directory.visible(now, ownAddress: _ownAddress));
  }

  void _refresh() {
    final announcement = _announcement;
    if (announcement != null) {
      try {
        _socket.send(announcement, _group, _port);
      } on SocketException catch (error, stackTrace) {
        _devices.addError(error, stackTrace);
      }
    }
    _devices.add(_directory.visible(DateTime.now(), ownAddress: _ownAddress));
  }
}
