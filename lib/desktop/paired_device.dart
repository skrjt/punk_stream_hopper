import 'package:stream_core/stream_core.dart';

/// Display information for a paired computer, without its authentication key.
typedef PairedDevice = ({String id, String name, String? platform, String? wakeAddress});

/// Why an offline computer could not be reached.
enum WakeFailure implements Exception { network, timeout }

/// Saved devices remain discoverable in the workspace while offline.
abstract interface class PairedDeviceGateway {
  /// Omits paired hosts already present in the discovery snapshot.
  List<PairedDevice> offlineDevices(List<DiscoveredPeer> online);

  /// Matches an announcement to a saved identity before authenticating it.
  String? pairedDeviceId(String address);

  /// Display-only OS tag for a nearby device.
  String? platformFor(String address);

  /// Forgets the pairing and its wake adapter by stable device identity.
  Future<void> forgetDevice(String id);

  /// Sends a wake packet for a known computer and remembers its adapter.
  Future<bool> wakeDevice(String id, String address);
}
