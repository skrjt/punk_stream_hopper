import 'src/lan_discovery.dart';
import 'src/lan_pairing.dart';
import 'src/signal_exchange.dart';

export 'src/lan_directory.dart';
export 'src/lan_discovery.dart';
export 'src/lan_pairing.dart';
export 'src/peer_identity.dart';
export 'src/signal_exchange.dart';
export 'src/wake_on_lan.dart';

/// Returns the preferred interface for local network discovery.
const preferredLanInterface = LanInterfaces.preferred;

/// Checks whether the source belongs to a physical LAN interface.
const isDirectLanSource = LanInterfaces.isDirectSource;

/// Requests a single-use invitation from a local host.
const requestLanPairing = LanPairingClient.request;

/// Obtains the host's authenticated response to a session offer.
const signalOffer = SignalClient.sendOffer;

/// Checks native video support without consuming an invitation.
const supportsNativeHevc = SignalClient.supportsNativeHevc;
