// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get renewTrust => 'Confirm trust for this computer again.';

  @override
  String get connectFailed => 'Could not connect';

  @override
  String get hostingFailed => 'Could not enable incoming connections';

  @override
  String get close => 'Close';

  @override
  String get devices => 'Devices';

  @override
  String get devicesHint => 'Control computers on the same local network.';

  @override
  String get addDevice => 'Add computer';

  @override
  String get networkDevices => 'Paired and nearby devices';

  @override
  String get deviceOnline => 'Online';

  @override
  String get deviceOffline => 'Offline';

  @override
  String get deviceWaking => 'Waking up…';

  @override
  String get wakeTimeout =>
      'The computer did not appear on the network within 20 seconds. Check network wake, the adapter address and PSH hosting.';

  @override
  String get wakeAddress => 'MAC address';

  @override
  String get wakeHelp =>
      'Enter the network adapter’s MAC address once. On the Mac, enable Wake for network access and leave PSH hosting. Use the same local network.';

  @override
  String get wakeInvalid => 'Enter a valid network adapter address.';

  @override
  String get wakeFailed => 'Could not send the wake request. Check your local network and try again.';

  @override
  String get selectDevice => 'Select a computer to connect. PSH will try to wake it if it’s offline.';

  @override
  String get noDevices => 'No devices yet';

  @override
  String get enableHostingHint => 'Enable incoming connections on the other computer.';

  @override
  String deviceOptions(String name) {
    return 'Connection settings for $name';
  }

  @override
  String get allowConnections => 'Allow connections to this computer';

  @override
  String get confirmRequests => 'Approve requests from devices on the local network.';

  @override
  String get enableRequests => 'Enable incoming connections so other devices can request access.';

  @override
  String get backgroundHosting => 'Background access on this Mac';

  @override
  String get backgroundHint => 'Keep the Mac awake and wake its main display on connection. The screen can still lock.';

  @override
  String get backgroundActive =>
      'Closing the window keeps hosting active. TCP-DIRECT sends video without encryption, including the lock screen.';

  @override
  String get backgroundBusy => 'Disconnect the viewer before changing background access.';

  @override
  String get backgroundDisplay =>
      'macOS could not share the main screen. Check Screen Recording and Remote Desktop permissions on the Mac.';

  @override
  String get stopHosting => 'Stop hosting';

  @override
  String get startHosting => 'Start hosting';

  @override
  String get showInvitation => 'Show invitation';

  @override
  String get invitationTitle => 'Connection invitation';

  @override
  String get invitationExpired => 'This invitation is no longer available.';

  @override
  String get done => 'Done';

  @override
  String get copyInvitation => 'Copy invitation';

  @override
  String get shareInvitation => 'Share this one-time code with a device you want to allow to view and control your screen.';

  @override
  String get copied => 'Invitation copied';

  @override
  String get copyManually => 'Select and copy the code manually';

  @override
  String get connectionRequest => 'Connection request';

  @override
  String requestAccessFrom(String name) {
    return '$name is requesting access to this computer.';
  }

  @override
  String get enterCode => 'Enter the code shown on the other computer.';

  @override
  String get pairingCode => 'Pairing code';

  @override
  String get codeMismatch => 'The code does not match';

  @override
  String get deny => 'Deny';

  @override
  String get allow => 'Allow';

  @override
  String get automatic => 'Auto';

  @override
  String get primaryDisplay => 'Primary display';

  @override
  String get virtualPrimary => 'Virtual primary without mirroring';

  @override
  String get virtualExtended => 'Separate virtual display';

  @override
  String get currentPrimary => 'Current primary display';

  @override
  String get connectToComputer => 'Connect to a computer';

  @override
  String get pairComputer => 'Pair with a computer';

  @override
  String get cancel => 'Cancel';

  @override
  String get confirm => 'Confirm';

  @override
  String get connecting => 'Connecting…';

  @override
  String get connect => 'Connect';

  @override
  String get requestAccess => 'Request access';

  @override
  String get enterOnOther => 'Enter this code on the other computer.';

  @override
  String get waitingApproval => 'Waiting for approval on the other computer.';

  @override
  String get confirmPairing => 'Confirm pairing on this computer.';

  @override
  String get pasteCode => 'Paste the one-time code from the computer accepting connections.';

  @override
  String get connectionCode => 'Connection code';

  @override
  String get address => 'IPv4 address (optional)';

  @override
  String get addressHint => 'Leave blank to use the address in the code.';

  @override
  String get pairOnOther => 'Enter the pairing code on the other computer.';

  @override
  String get hostDisplay => 'Host display';

  @override
  String get hostDisplayHint => 'The host controls the display mode.';

  @override
  String get macDisplayHint =>
      'The virtual display becomes the primary Mac display during the session. Connected monitors remain separate.';

  @override
  String get windowsDisplayHint => 'Windows and Linux share the primary screen. A separate virtual display is available on macOS.';

  @override
  String get lanOnly => 'Local network only';

  @override
  String get lanOnlyHint => 'Exclude VPN addresses when selecting a WebRTC route.';

  @override
  String get keyboardHint =>
      'Click the remote desktop to control it. Click outside it to stop. Exit full screen with Shift+Esc or the top toolbar.';

  @override
  String get remoteDesktop => 'Remote desktop';

  @override
  String get streamSettings => 'Stream settings';

  @override
  String get exitFullscreen => 'Exit full screen';

  @override
  String get fullscreen => 'Full screen';

  @override
  String get disconnect => 'End session';

  @override
  String bitrate(String value) {
    return '$value Mbps';
  }

  @override
  String desktopSize(int width, int height) {
    return 'Desktop $width × $height';
  }

  @override
  String requestedSize(int width, int height) {
    return 'Requested desktop $width × $height';
  }

  @override
  String targetSize(int width, int height) {
    return 'Video target $width × $height';
  }

  @override
  String get controlLatency => 'Control latency';

  @override
  String get networkLatency => 'Network latency';

  @override
  String roundTrip(String label, String value) {
    return '$label (RTT) $value ms';
  }

  @override
  String jitter(String value) {
    return 'Jitter $value ms';
  }

  @override
  String loss(String value) {
    return 'Loss $value%';
  }

  @override
  String get backgroundMode => 'Background · up to 15 FPS';

  @override
  String autoLimit(int value) {
    return 'Auto · up to $value FPS';
  }

  @override
  String buffer(String value) {
    return 'Buffer $value ms';
  }

  @override
  String droppedCount(int value) {
    return 'Dropped frames: $value';
  }

  @override
  String decode(String value) {
    return 'Decode $value ms/frame';
  }

  @override
  String keyFrameCount(int value) {
    return 'Keyframes: $value';
  }

  @override
  String freezeCount(int value) {
    return 'Freezes: $value';
  }

  @override
  String capture(String value) {
    return 'Capture $value FPS';
  }

  @override
  String encode(String value) {
    return 'Encode $value FPS';
  }

  @override
  String encodeTime(String value) {
    return '$value ms/frame';
  }

  @override
  String capacity(String value) {
    return 'Estimated bandwidth $value Mbps';
  }

  @override
  String get bandwidthLimited => 'Limited by bandwidth';

  @override
  String get cpuLimited => 'Limited by host CPU';

  @override
  String get streamStatistics => 'Stream statistics';

  @override
  String get stalled => 'Video stalled';

  @override
  String get frozen => 'Playback freeze';

  @override
  String get severeLoss => 'High packet loss';

  @override
  String get unstablePlayback => 'High jitter and dropped frames';

  @override
  String get buffering => 'Long buffering delay';

  @override
  String get packetLoss => 'Packet loss';

  @override
  String get elevatedJitter => 'Elevated jitter';

  @override
  String get droppedFrames => 'Dropped frames';

  @override
  String get excellent => 'Excellent';

  @override
  String get fair => 'Fair';

  @override
  String get poor => 'Poor';

  @override
  String get insufficient => 'Not enough data';

  @override
  String get streamQuality => 'Stream quality · ';

  @override
  String get showToolbar => 'Show session controls';

  @override
  String get waitingVideo => 'Waiting for video…';

  @override
  String get customResolution => 'Custom resolution';

  @override
  String get matchRefresh => 'Match monitor refresh rate';

  @override
  String get desktopResolution => 'Desktop resolution';

  @override
  String get matchMonitor => 'Match this monitor';

  @override
  String get invalidDesktop =>
      'Enter even dimensions of at least 320 × 240. Each side can be up to 7680 pixels, with up to 8,294,400 pixels in total.';

  @override
  String get resolution => 'Resolution';

  @override
  String get matchDesktop => 'Match desktop';

  @override
  String get invalidVideo => 'Enter positive even dimensions. Each side can be up to 7680 pixels, with up to 8,294,400 pixels in total.';

  @override
  String get frameRate => 'Frame rate';

  @override
  String get pixelWidth => 'Width, px';

  @override
  String get pixelHeight => 'Height, px';

  @override
  String get syncClipboard => 'Sync clipboard';

  @override
  String get reduceQuality => 'Reduce quality when unfocused';

  @override
  String get statisticsFull => 'Full';

  @override
  String get statisticsCompact => 'Compact';

  @override
  String get statisticsHidden => 'Hidden';

  @override
  String compactRtt(String value) {
    return 'RTT $value ms';
  }

  @override
  String get temporaryTrustShort => 'Trust lasts until you quit PSH';

  @override
  String get applying => 'Applying…';

  @override
  String get apply => 'Apply';

  @override
  String get settingsTimeout => 'The host did not respond to the quality change request.';

  @override
  String get settingsFailure => 'Could not change stream quality.';

  @override
  String get language => 'Language';

  @override
  String get systemLanguage => 'System default';

  @override
  String get unsupported => 'PSH supports Windows, macOS and Linux.';

  @override
  String get commandFailed => 'The command failed.';

  @override
  String delivery(String value) {
    return 'Frame delivery ≈ $value ms';
  }

  @override
  String processing(String value) {
    return 'Receiver processing $value ms';
  }

  @override
  String get temporaryTrust => 'Secure storage is unavailable. Trust lasts until you quit PSH.';

  @override
  String sourceLimit(int width, int height) {
    return 'The source limits video to $width × $height';
  }

  @override
  String get viewerOnly => 'This platform only supports viewing remote desktops.';

  @override
  String get startFailed => 'Could not start hosting';

  @override
  String get stopFailed => 'Could not stop hosting cleanly';

  @override
  String get sessionFailed => 'Could not close the session cleanly';

  @override
  String get fullscreenFailed => 'Could not change full-screen mode';

  @override
  String get sessionEnded => 'The remote session ended';

  @override
  String get discoveryFailed => 'Discovery is unavailable. Select “Add computer” to connect by invitation.';

  @override
  String get updateHost => 'Update PSH on the remote computer to use pairing with confirmation.';

  @override
  String timeout(String action) {
    return '$action. The device did not respond in time.';
  }

  @override
  String checkNetwork(String action) {
    return '$action. Check the network and make sure hosting is enabled.';
  }

  @override
  String get invitationMismatch => 'This invitation is for another device.';

  @override
  String get invitationUsed => 'This invitation has already been used. Restart hosting.';

  @override
  String get displayUnsupported => 'The host does not support this display mode.';

  @override
  String negotiationFailed(int status) {
    return 'Could not negotiate a connection ($status)';
  }

  @override
  String get hostBusy => 'The host already has an active request or session.';

  @override
  String get denied => 'Connection request declined';

  @override
  String get approvalExpired => 'Connection request timed out';

  @override
  String get notHosting => 'The host is not accepting connections.';

  @override
  String requestFailed(int status) {
    return 'Could not send connection request ($status)';
  }

  @override
  String get screenPermission => 'Allow PSH under Screen & System Audio Recording, then restart the app and enable hosting again.';

  @override
  String get inputPermission => 'Allow PSH under Accessibility and enable hosting again.';

  @override
  String get macVersion => 'Screen capture requires macOS 13 or later.';

  @override
  String get macDisplay => 'Could not prepare the Mac display. Check the host display settings.';

  @override
  String get invalidInvitation => 'Check the complete PSH invitation and local IPv4 address.';

  @override
  String get invalidRoute => 'Check the host LAN address and allow local traffic in the VPN settings.';

  @override
  String get unsupportedMode => 'This connection mode is unavailable on this platform.';

  @override
  String get qualityRejected => 'The host could not apply the video settings. Try changing them when reconnecting.';

  @override
  String get highFrameRate => '90 or 120 FPS requires native HEVC.';

  @override
  String get nativeResolution => 'Set the native HEVC resolution when connecting.';

  @override
  String get languageName => 'English';

  @override
  String get linuxX11 => 'Hosting requires an X11 desktop with XTest. Sign in to an X11 session to share this computer.';

  @override
  String get linuxDisplay => 'Sharing on Linux requires a single X11 display. Disable other displays and try again.';

  @override
  String get linuxAudioServer => 'PSH can’t connect to the audio server. Start PulseAudio or PipeWire Pulse and try again.';

  @override
  String get slowFrames => 'Delayed video frames';
}
