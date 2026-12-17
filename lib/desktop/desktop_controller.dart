import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:stream_core/stream_core.dart';

import 'paired_device.dart';

/// Physical dimensions and refresh rate of the viewer window's display.
typedef ViewerMonitor = ({int width, int height, int refreshRate});

/// Detail level of the statistics overlay.
enum StreamStatisticsMode {
  /// All available measurements and their interpretation.
  full,

  /// Quality, round-trip time, frame rate and bitrate on one line.
  compact,

  /// No overlay.
  hidden;

  /// Cycles in the same order as the settings selector.
  StreamStatisticsMode get next => values[(index + 1) % values.length];
}

/// Session events that can be presented in the selected language.
enum DesktopEvent {
  /// Trust cannot be saved beyond this process.
  temporaryTrust,

  /// The current platform cannot host a session.
  viewerOnly,

  /// The video source constrained the requested size.
  sourceLimit,

  /// Incoming connections could not be enabled.
  startFailed,

  /// Hosting stopped with an error.
  stopFailed,

  /// The connection attempt failed.
  connectFailed,

  /// The viewer could not close the session cleanly.
  sessionFailed,

  /// The window rejected a full-screen transition.
  fullscreenFailed,

  /// The peer ended the session.
  sessionEnded,

  /// Nearby devices are unavailable.
  discoveryFailed,

  /// The viewer needs to confirm the saved identity again.
  renewTrust,

  /// Removing a stored pairing failed.
  forgetFailed,

  /// A workspace command failed unexpectedly.
  commandFailed,
}

/// Language-independent session feedback for the viewer.
final class DesktopStatus {
  const DesktopStatus(this.event, {this.error, this.limit});

  /// Operation or condition to describe.
  final DesktopEvent event;

  /// Optional cause for more specific recovery advice.
  final Object? error;

  /// Maximum available video dimensions, in pixels.
  final StreamDesktopSize? limit;
}

/// Observable workspace state and commands for a remote desktop.
abstract class DesktopController extends ChangeNotifier {
  /// Optional native display query for high frame rate viewers.
  Future<ViewerMonitor?> Function()? get readMonitor => null;

  /// Display name of this computer.
  String get localName;

  /// Current invitation code, absent while hosting is disabled.
  String? get hostInvitation;

  /// Nearby devices with their connection endpoints.
  List<DiscoveredPeer> get devices;

  /// Paired computers without a current announcement.
  List<PairedDevice> get offlineDevices => const [];

  String? platformFor(String address) => null;

  /// Whether a wake packet was sent recently and discovery is still pending.
  bool isWaking(String id) => false;

  /// Cancels discovery without scheduling a connection later.
  void cancelWake() {}

  /// Waits for the saved computer to return and connects to its current endpoint.
  Future<void> connectSavedDevice(String id, String address, StreamDesktopSize desktopSize, {int? monitorFps}) async {}

  /// Whether an outgoing handshake is pending.
  bool get isConnecting;

  /// Whether a remote desktop is attached.
  bool get isConnected;

  /// Confirmed window presentation mode.
  bool get isFullscreen;

  /// Current feedback or persistent storage warning.
  DesktopStatus? get statusMessage;

  /// Viewer awaiting the host's approval.
  PairingRequest? get pairingRequest => null;

  /// Observable network and video measurements when supported.
  ValueListenable<StreamDiagnostics?>? get streamDiagnostics => null;

  /// Detail level of the statistics overlay.
  StreamStatisticsMode get statisticsMode => StreamStatisticsMode.full;

  /// Whether losing focus should lower encoding requirements.
  bool get reduceQualityWhenUnfocused => false;

  /// Whether clipboard text may be exchanged.
  bool get clipboardSyncEnabled => true;

  /// Whether to hide the viewer's pointer while controlling the remote image.
  bool get hideLocalCursor => true;

  /// Whether the viewer has requested a background profile.
  bool get backgroundQualityRequested => false;

  /// Auto target negotiated for the current transport and display.
  int? get automaticStreamFps => null;

  /// Automatic FPS cap, absent in manual mode.
  int? get automaticFrameRateLimit => null;

  /// Video settings locked for the lifetime of the current connection.
  StreamProfile? get fixedStreamProfile => null;

  /// Preferred quality or null for automatic adjustment.
  StreamProfile? get requestedStreamProfile => null;

  /// Requested physical desktop dimensions.
  StreamDesktopSize? get requestedDesktopSize => null;

  /// Host-reported desktop dimensions when available.
  StreamDesktopSize? get actualDesktopSize => null;

  /// Effective video bounds after fitting the desktop.
  StreamProfile? get targetStreamProfile => requestedStreamProfile;

  /// Aspect ratio of the remote input area.
  ///
  /// Null until the first frame dimensions are available.
  double? get remoteAspectRatio;

  /// Stable identity for a paired online device.
  String? pairedDeviceId(String address) => null;

  /// Removes a pairing on this computer.
  Future<void> forgetDevice(String id) async {}

  /// Checks for an existing trust record for the discovered identity.
  bool isTrustedDiscovered(String address) => false;

  /// Resolves the current incoming request at most once.
  void decidePairing(bool approved) {}

  /// Changes statistics detail for the current workspace.
  void setStatisticsMode(StreamStatisticsMode mode) {}

  /// Updates the background policy for current and future sessions.
  void setReduceQualityWhenUnfocused(bool enabled) {}

  /// Updates clipboard sharing for current and future sessions.
  void setClipboardSyncEnabled(bool enabled) {}

  /// Changes local cursor visibility for the current workspace.
  void setHideLocalCursor(bool enabled) {}

  /// Commits the selected profile after host acknowledgement.
  Future<void> updateStreamProfile(StreamProfile? profile) async {}

  /// Enables incoming connections and publishes an invitation.
  Future<void> startHosting();

  /// Stops the broadcast and releases its active viewer.
  Future<void> stopHosting();

  /// Opens an invitation with optional verification of the pairing code.
  Future<void> connect(
    String invitation, {
    StreamProfile? profile,
    int? monitorFps,
    Future<void>? cancelPairing,
    StreamDesktopSize? desktopSize,
    bool tcpOnly = false,
    bool lanOnly = false,
    Future<bool> Function(String code)? confirm,
  });

  /// Connects by discovered endpoint and requests confirmation when necessary.
  Future<void> connectDiscovered(
    String address, {
    StreamProfile? profile,
    int? monitorFps,
    Future<void>? cancelPairing,
    StreamDesktopSize? desktopSize,
    bool tcpOnly = false,
    bool lanOnly = false,
    required Future<bool> Function(String code) confirm,
  });

  /// Closes the viewer and restores windowed mode.
  Future<void> disconnect();

  /// Requests a change to the native window presentation.
  Future<void> setFullscreen(bool enabled);

  /// Creates the video surface for the active viewer.
  Widget buildSurface();

  /// Moves the pointer in normalized image coordinates.
  void pointerMove(double x, double y);

  /// Applies a Flutter button mask at a normalized position.
  void pointerButton(int button, bool pressed, double x, double y);

  /// Sends scroll deltas in logical pixels.
  void scroll(double dx, double dy);

  /// Optional native keys captured only while the remote image has focus.
  Stream<KeyboardInput>? get systemKeys => null;

  /// Updates a physical key identified by its USB HID usage.
  void key(int usbHidUsage, bool pressed);

  /// Releases all remote keys and pointer buttons.
  void releaseInput();
}
