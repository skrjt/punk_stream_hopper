import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_ru.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'generated/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale) : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate = _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegates.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates = <LocalizationsDelegate<dynamic>>[
    delegate,
    ...GlobalMaterialLocalizations.delegates,
  ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[Locale('en'), Locale('ru')];

  /// No description provided for @renewTrust.
  ///
  /// In en, this message translates to:
  /// **'Confirm trust for this computer again.'**
  String get renewTrust;

  /// No description provided for @connectFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not connect'**
  String get connectFailed;

  /// No description provided for @hostingFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not enable incoming connections'**
  String get hostingFailed;

  /// No description provided for @close.
  ///
  /// In en, this message translates to:
  /// **'Close'**
  String get close;

  /// No description provided for @devices.
  ///
  /// In en, this message translates to:
  /// **'Devices'**
  String get devices;

  /// No description provided for @devicesHint.
  ///
  /// In en, this message translates to:
  /// **'Control computers on the same local network.'**
  String get devicesHint;

  /// No description provided for @addDevice.
  ///
  /// In en, this message translates to:
  /// **'Add computer'**
  String get addDevice;

  /// No description provided for @networkDevices.
  ///
  /// In en, this message translates to:
  /// **'Paired and nearby devices'**
  String get networkDevices;

  /// No description provided for @deviceOnline.
  ///
  /// In en, this message translates to:
  /// **'Online'**
  String get deviceOnline;

  /// No description provided for @deviceOffline.
  ///
  /// In en, this message translates to:
  /// **'Offline'**
  String get deviceOffline;

  /// No description provided for @deviceWaking.
  ///
  /// In en, this message translates to:
  /// **'Waking up…'**
  String get deviceWaking;

  /// No description provided for @wakeTimeout.
  ///
  /// In en, this message translates to:
  /// **'The computer did not appear on the network within 20 seconds. Check network wake, the adapter address and PSH hosting.'**
  String get wakeTimeout;

  /// No description provided for @wakeAddress.
  ///
  /// In en, this message translates to:
  /// **'MAC address'**
  String get wakeAddress;

  /// No description provided for @wakeHelp.
  ///
  /// In en, this message translates to:
  /// **'Enter the network adapter’s MAC address once. On the Mac, enable Wake for network access and leave PSH hosting. Use the same local network.'**
  String get wakeHelp;

  /// No description provided for @wakeInvalid.
  ///
  /// In en, this message translates to:
  /// **'Enter a valid network adapter address.'**
  String get wakeInvalid;

  /// No description provided for @wakeFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not send the wake request. Check your local network and try again.'**
  String get wakeFailed;

  /// No description provided for @selectDevice.
  ///
  /// In en, this message translates to:
  /// **'Select a computer to connect. PSH will try to wake it if it’s offline.'**
  String get selectDevice;

  /// No description provided for @noDevices.
  ///
  /// In en, this message translates to:
  /// **'No devices yet'**
  String get noDevices;

  /// No description provided for @enableHostingHint.
  ///
  /// In en, this message translates to:
  /// **'Enable incoming connections on the other computer.'**
  String get enableHostingHint;

  /// No description provided for @deviceOptions.
  ///
  /// In en, this message translates to:
  /// **'Connection settings for {name}'**
  String deviceOptions(String name);

  /// No description provided for @allowConnections.
  ///
  /// In en, this message translates to:
  /// **'Allow connections to this computer'**
  String get allowConnections;

  /// No description provided for @confirmRequests.
  ///
  /// In en, this message translates to:
  /// **'Approve requests from devices on the local network.'**
  String get confirmRequests;

  /// No description provided for @enableRequests.
  ///
  /// In en, this message translates to:
  /// **'Enable incoming connections so other devices can request access.'**
  String get enableRequests;

  /// No description provided for @backgroundHosting.
  ///
  /// In en, this message translates to:
  /// **'Background access on this Mac'**
  String get backgroundHosting;

  /// No description provided for @backgroundHint.
  ///
  /// In en, this message translates to:
  /// **'Keep the Mac awake and wake its main display on connection. The screen can still lock.'**
  String get backgroundHint;

  /// No description provided for @backgroundActive.
  ///
  /// In en, this message translates to:
  /// **'Closing the window keeps hosting active. TCP-DIRECT sends video without encryption, including the lock screen.'**
  String get backgroundActive;

  /// No description provided for @backgroundBusy.
  ///
  /// In en, this message translates to:
  /// **'Disconnect the viewer before changing background access.'**
  String get backgroundBusy;

  /// No description provided for @backgroundDisplay.
  ///
  /// In en, this message translates to:
  /// **'macOS could not share the main screen. Check Screen Recording and Remote Desktop permissions on the Mac.'**
  String get backgroundDisplay;

  /// No description provided for @stopHosting.
  ///
  /// In en, this message translates to:
  /// **'Stop hosting'**
  String get stopHosting;

  /// No description provided for @startHosting.
  ///
  /// In en, this message translates to:
  /// **'Start hosting'**
  String get startHosting;

  /// No description provided for @showInvitation.
  ///
  /// In en, this message translates to:
  /// **'Show invitation'**
  String get showInvitation;

  /// No description provided for @invitationTitle.
  ///
  /// In en, this message translates to:
  /// **'Connection invitation'**
  String get invitationTitle;

  /// No description provided for @invitationExpired.
  ///
  /// In en, this message translates to:
  /// **'This invitation is no longer available.'**
  String get invitationExpired;

  /// No description provided for @done.
  ///
  /// In en, this message translates to:
  /// **'Done'**
  String get done;

  /// No description provided for @copyInvitation.
  ///
  /// In en, this message translates to:
  /// **'Copy invitation'**
  String get copyInvitation;

  /// No description provided for @shareInvitation.
  ///
  /// In en, this message translates to:
  /// **'Share this one-time code with a device you want to allow to view and control your screen.'**
  String get shareInvitation;

  /// No description provided for @copied.
  ///
  /// In en, this message translates to:
  /// **'Invitation copied'**
  String get copied;

  /// No description provided for @copyManually.
  ///
  /// In en, this message translates to:
  /// **'Select and copy the code manually'**
  String get copyManually;

  /// No description provided for @connectionRequest.
  ///
  /// In en, this message translates to:
  /// **'Connection request'**
  String get connectionRequest;

  /// No description provided for @requestAccessFrom.
  ///
  /// In en, this message translates to:
  /// **'{name} is requesting access to this computer.'**
  String requestAccessFrom(String name);

  /// No description provided for @enterCode.
  ///
  /// In en, this message translates to:
  /// **'Enter the code shown on the other computer.'**
  String get enterCode;

  /// No description provided for @pairingCode.
  ///
  /// In en, this message translates to:
  /// **'Pairing code'**
  String get pairingCode;

  /// No description provided for @codeMismatch.
  ///
  /// In en, this message translates to:
  /// **'The code does not match'**
  String get codeMismatch;

  /// No description provided for @deny.
  ///
  /// In en, this message translates to:
  /// **'Deny'**
  String get deny;

  /// No description provided for @allow.
  ///
  /// In en, this message translates to:
  /// **'Allow'**
  String get allow;

  /// No description provided for @automatic.
  ///
  /// In en, this message translates to:
  /// **'Auto'**
  String get automatic;

  /// No description provided for @primaryDisplay.
  ///
  /// In en, this message translates to:
  /// **'Primary display'**
  String get primaryDisplay;

  /// No description provided for @virtualPrimary.
  ///
  /// In en, this message translates to:
  /// **'Virtual primary without mirroring'**
  String get virtualPrimary;

  /// No description provided for @virtualExtended.
  ///
  /// In en, this message translates to:
  /// **'Separate virtual display'**
  String get virtualExtended;

  /// No description provided for @currentPrimary.
  ///
  /// In en, this message translates to:
  /// **'Current primary display'**
  String get currentPrimary;

  /// No description provided for @connectToComputer.
  ///
  /// In en, this message translates to:
  /// **'Connect to a computer'**
  String get connectToComputer;

  /// No description provided for @pairComputer.
  ///
  /// In en, this message translates to:
  /// **'Pair with a computer'**
  String get pairComputer;

  /// No description provided for @cancel.
  ///
  /// In en, this message translates to:
  /// **'Cancel'**
  String get cancel;

  /// No description provided for @confirm.
  ///
  /// In en, this message translates to:
  /// **'Confirm'**
  String get confirm;

  /// No description provided for @connecting.
  ///
  /// In en, this message translates to:
  /// **'Connecting…'**
  String get connecting;

  /// No description provided for @connect.
  ///
  /// In en, this message translates to:
  /// **'Connect'**
  String get connect;

  /// No description provided for @requestAccess.
  ///
  /// In en, this message translates to:
  /// **'Request access'**
  String get requestAccess;

  /// No description provided for @enterOnOther.
  ///
  /// In en, this message translates to:
  /// **'Enter this code on the other computer.'**
  String get enterOnOther;

  /// No description provided for @waitingApproval.
  ///
  /// In en, this message translates to:
  /// **'Waiting for approval on the other computer.'**
  String get waitingApproval;

  /// No description provided for @confirmPairing.
  ///
  /// In en, this message translates to:
  /// **'Confirm pairing on this computer.'**
  String get confirmPairing;

  /// No description provided for @pasteCode.
  ///
  /// In en, this message translates to:
  /// **'Paste the one-time code from the computer accepting connections.'**
  String get pasteCode;

  /// No description provided for @connectionCode.
  ///
  /// In en, this message translates to:
  /// **'Connection code'**
  String get connectionCode;

  /// No description provided for @address.
  ///
  /// In en, this message translates to:
  /// **'IPv4 address (optional)'**
  String get address;

  /// No description provided for @addressHint.
  ///
  /// In en, this message translates to:
  /// **'Leave blank to use the address in the code.'**
  String get addressHint;

  /// No description provided for @pairOnOther.
  ///
  /// In en, this message translates to:
  /// **'Enter the pairing code on the other computer.'**
  String get pairOnOther;

  /// No description provided for @hostDisplay.
  ///
  /// In en, this message translates to:
  /// **'Host display'**
  String get hostDisplay;

  /// No description provided for @hostDisplayHint.
  ///
  /// In en, this message translates to:
  /// **'The host controls the display mode.'**
  String get hostDisplayHint;

  /// No description provided for @macDisplayHint.
  ///
  /// In en, this message translates to:
  /// **'The virtual display becomes the primary Mac display during the session. Connected monitors remain separate.'**
  String get macDisplayHint;

  /// No description provided for @windowsDisplayHint.
  ///
  /// In en, this message translates to:
  /// **'Windows and Linux share the primary screen. A separate virtual display is available on macOS.'**
  String get windowsDisplayHint;

  /// No description provided for @lanOnly.
  ///
  /// In en, this message translates to:
  /// **'Local network only'**
  String get lanOnly;

  /// No description provided for @lanOnlyHint.
  ///
  /// In en, this message translates to:
  /// **'Exclude VPN addresses when selecting a WebRTC route.'**
  String get lanOnlyHint;

  /// No description provided for @keyboardHint.
  ///
  /// In en, this message translates to:
  /// **'Click the remote desktop to control it. Click outside it to stop. Exit full screen with Shift+Esc or the top toolbar.'**
  String get keyboardHint;

  /// No description provided for @remoteDesktop.
  ///
  /// In en, this message translates to:
  /// **'Remote desktop'**
  String get remoteDesktop;

  /// No description provided for @streamSettings.
  ///
  /// In en, this message translates to:
  /// **'Stream settings'**
  String get streamSettings;

  /// No description provided for @exitFullscreen.
  ///
  /// In en, this message translates to:
  /// **'Exit full screen'**
  String get exitFullscreen;

  /// No description provided for @fullscreen.
  ///
  /// In en, this message translates to:
  /// **'Full screen'**
  String get fullscreen;

  /// No description provided for @disconnect.
  ///
  /// In en, this message translates to:
  /// **'End session'**
  String get disconnect;

  /// No description provided for @bitrate.
  ///
  /// In en, this message translates to:
  /// **'{value} Mbps'**
  String bitrate(String value);

  /// No description provided for @desktopSize.
  ///
  /// In en, this message translates to:
  /// **'Desktop {width} × {height}'**
  String desktopSize(int width, int height);

  /// No description provided for @requestedSize.
  ///
  /// In en, this message translates to:
  /// **'Requested desktop {width} × {height}'**
  String requestedSize(int width, int height);

  /// No description provided for @targetSize.
  ///
  /// In en, this message translates to:
  /// **'Video target {width} × {height}'**
  String targetSize(int width, int height);

  /// No description provided for @controlLatency.
  ///
  /// In en, this message translates to:
  /// **'Control latency'**
  String get controlLatency;

  /// No description provided for @networkLatency.
  ///
  /// In en, this message translates to:
  /// **'Network latency'**
  String get networkLatency;

  /// No description provided for @roundTrip.
  ///
  /// In en, this message translates to:
  /// **'{label} (RTT) {value} ms'**
  String roundTrip(String label, String value);

  /// No description provided for @jitter.
  ///
  /// In en, this message translates to:
  /// **'Jitter {value} ms'**
  String jitter(String value);

  /// No description provided for @loss.
  ///
  /// In en, this message translates to:
  /// **'Loss {value}%'**
  String loss(String value);

  /// No description provided for @backgroundMode.
  ///
  /// In en, this message translates to:
  /// **'Background · up to 15 FPS'**
  String get backgroundMode;

  /// No description provided for @autoLimit.
  ///
  /// In en, this message translates to:
  /// **'Auto · up to {value} FPS'**
  String autoLimit(int value);

  /// No description provided for @buffer.
  ///
  /// In en, this message translates to:
  /// **'Buffer {value} ms'**
  String buffer(String value);

  /// No description provided for @droppedCount.
  ///
  /// In en, this message translates to:
  /// **'Dropped frames: {value}'**
  String droppedCount(int value);

  /// No description provided for @decode.
  ///
  /// In en, this message translates to:
  /// **'Decode {value} ms/frame'**
  String decode(String value);

  /// No description provided for @keyFrameCount.
  ///
  /// In en, this message translates to:
  /// **'Keyframes: {value}'**
  String keyFrameCount(int value);

  /// No description provided for @freezeCount.
  ///
  /// In en, this message translates to:
  /// **'Freezes: {value}'**
  String freezeCount(int value);

  /// No description provided for @capture.
  ///
  /// In en, this message translates to:
  /// **'Capture {value} FPS'**
  String capture(String value);

  /// No description provided for @encode.
  ///
  /// In en, this message translates to:
  /// **'Encode {value} FPS'**
  String encode(String value);

  /// No description provided for @encodeTime.
  ///
  /// In en, this message translates to:
  /// **'{value} ms/frame'**
  String encodeTime(String value);

  /// No description provided for @capacity.
  ///
  /// In en, this message translates to:
  /// **'Estimated bandwidth {value} Mbps'**
  String capacity(String value);

  /// No description provided for @bandwidthLimited.
  ///
  /// In en, this message translates to:
  /// **'Limited by bandwidth'**
  String get bandwidthLimited;

  /// No description provided for @cpuLimited.
  ///
  /// In en, this message translates to:
  /// **'Limited by host CPU'**
  String get cpuLimited;

  /// No description provided for @streamStatistics.
  ///
  /// In en, this message translates to:
  /// **'Stream statistics'**
  String get streamStatistics;

  /// No description provided for @stalled.
  ///
  /// In en, this message translates to:
  /// **'Video stalled'**
  String get stalled;

  /// No description provided for @frozen.
  ///
  /// In en, this message translates to:
  /// **'Playback freeze'**
  String get frozen;

  /// No description provided for @severeLoss.
  ///
  /// In en, this message translates to:
  /// **'High packet loss'**
  String get severeLoss;

  /// No description provided for @unstablePlayback.
  ///
  /// In en, this message translates to:
  /// **'High jitter and dropped frames'**
  String get unstablePlayback;

  /// No description provided for @buffering.
  ///
  /// In en, this message translates to:
  /// **'Long buffering delay'**
  String get buffering;

  /// No description provided for @packetLoss.
  ///
  /// In en, this message translates to:
  /// **'Packet loss'**
  String get packetLoss;

  /// No description provided for @elevatedJitter.
  ///
  /// In en, this message translates to:
  /// **'Elevated jitter'**
  String get elevatedJitter;

  /// No description provided for @droppedFrames.
  ///
  /// In en, this message translates to:
  /// **'Dropped frames'**
  String get droppedFrames;

  /// No description provided for @excellent.
  ///
  /// In en, this message translates to:
  /// **'Excellent'**
  String get excellent;

  /// No description provided for @fair.
  ///
  /// In en, this message translates to:
  /// **'Fair'**
  String get fair;

  /// No description provided for @poor.
  ///
  /// In en, this message translates to:
  /// **'Poor'**
  String get poor;

  /// No description provided for @insufficient.
  ///
  /// In en, this message translates to:
  /// **'Not enough data'**
  String get insufficient;

  /// No description provided for @streamQuality.
  ///
  /// In en, this message translates to:
  /// **'Stream quality · '**
  String get streamQuality;

  /// No description provided for @showToolbar.
  ///
  /// In en, this message translates to:
  /// **'Show session controls'**
  String get showToolbar;

  /// No description provided for @waitingVideo.
  ///
  /// In en, this message translates to:
  /// **'Waiting for video…'**
  String get waitingVideo;

  /// No description provided for @customResolution.
  ///
  /// In en, this message translates to:
  /// **'Custom resolution'**
  String get customResolution;

  /// No description provided for @matchRefresh.
  ///
  /// In en, this message translates to:
  /// **'Match monitor refresh rate'**
  String get matchRefresh;

  /// No description provided for @desktopResolution.
  ///
  /// In en, this message translates to:
  /// **'Desktop resolution'**
  String get desktopResolution;

  /// No description provided for @matchMonitor.
  ///
  /// In en, this message translates to:
  /// **'Match this monitor'**
  String get matchMonitor;

  /// No description provided for @invalidDesktop.
  ///
  /// In en, this message translates to:
  /// **'Enter even dimensions of at least 320 × 240. Each side can be up to 7680 pixels, with up to 8,294,400 pixels in total.'**
  String get invalidDesktop;

  /// No description provided for @resolution.
  ///
  /// In en, this message translates to:
  /// **'Resolution'**
  String get resolution;

  /// No description provided for @matchDesktop.
  ///
  /// In en, this message translates to:
  /// **'Match desktop'**
  String get matchDesktop;

  /// No description provided for @invalidVideo.
  ///
  /// In en, this message translates to:
  /// **'Enter positive even dimensions. Each side can be up to 7680 pixels, with up to 8,294,400 pixels in total.'**
  String get invalidVideo;

  /// No description provided for @frameRate.
  ///
  /// In en, this message translates to:
  /// **'Frame rate'**
  String get frameRate;

  /// No description provided for @pixelWidth.
  ///
  /// In en, this message translates to:
  /// **'Width, px'**
  String get pixelWidth;

  /// No description provided for @pixelHeight.
  ///
  /// In en, this message translates to:
  /// **'Height, px'**
  String get pixelHeight;

  /// No description provided for @syncClipboard.
  ///
  /// In en, this message translates to:
  /// **'Sync clipboard'**
  String get syncClipboard;

  /// No description provided for @reduceQuality.
  ///
  /// In en, this message translates to:
  /// **'Reduce quality when unfocused'**
  String get reduceQuality;

  /// No description provided for @statisticsFull.
  ///
  /// In en, this message translates to:
  /// **'Full'**
  String get statisticsFull;

  /// No description provided for @statisticsCompact.
  ///
  /// In en, this message translates to:
  /// **'Compact'**
  String get statisticsCompact;

  /// No description provided for @statisticsHidden.
  ///
  /// In en, this message translates to:
  /// **'Hidden'**
  String get statisticsHidden;

  /// No description provided for @compactRtt.
  ///
  /// In en, this message translates to:
  /// **'RTT {value} ms'**
  String compactRtt(String value);

  /// No description provided for @temporaryTrustShort.
  ///
  /// In en, this message translates to:
  /// **'Trust lasts until you quit PSH'**
  String get temporaryTrustShort;

  /// No description provided for @applying.
  ///
  /// In en, this message translates to:
  /// **'Applying…'**
  String get applying;

  /// No description provided for @apply.
  ///
  /// In en, this message translates to:
  /// **'Apply'**
  String get apply;

  /// No description provided for @settingsTimeout.
  ///
  /// In en, this message translates to:
  /// **'The host did not respond to the quality change request.'**
  String get settingsTimeout;

  /// No description provided for @settingsFailure.
  ///
  /// In en, this message translates to:
  /// **'Could not change stream quality.'**
  String get settingsFailure;

  /// No description provided for @language.
  ///
  /// In en, this message translates to:
  /// **'Language'**
  String get language;

  /// No description provided for @systemLanguage.
  ///
  /// In en, this message translates to:
  /// **'System default'**
  String get systemLanguage;

  /// No description provided for @unsupported.
  ///
  /// In en, this message translates to:
  /// **'PSH supports Windows, macOS and Linux.'**
  String get unsupported;

  /// No description provided for @commandFailed.
  ///
  /// In en, this message translates to:
  /// **'The command failed.'**
  String get commandFailed;

  /// No description provided for @delivery.
  ///
  /// In en, this message translates to:
  /// **'Frame delivery ≈ {value} ms'**
  String delivery(String value);

  /// No description provided for @processing.
  ///
  /// In en, this message translates to:
  /// **'Receiver processing {value} ms'**
  String processing(String value);

  /// No description provided for @temporaryTrust.
  ///
  /// In en, this message translates to:
  /// **'Secure storage is unavailable. Trust lasts until you quit PSH.'**
  String get temporaryTrust;

  /// No description provided for @sourceLimit.
  ///
  /// In en, this message translates to:
  /// **'The source limits video to {width} × {height}'**
  String sourceLimit(int width, int height);

  /// No description provided for @viewerOnly.
  ///
  /// In en, this message translates to:
  /// **'This platform only supports viewing remote desktops.'**
  String get viewerOnly;

  /// No description provided for @startFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not start hosting'**
  String get startFailed;

  /// No description provided for @stopFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not stop hosting cleanly'**
  String get stopFailed;

  /// No description provided for @sessionFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not close the session cleanly'**
  String get sessionFailed;

  /// No description provided for @fullscreenFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not change full-screen mode'**
  String get fullscreenFailed;

  /// No description provided for @sessionEnded.
  ///
  /// In en, this message translates to:
  /// **'The remote session ended'**
  String get sessionEnded;

  /// No description provided for @discoveryFailed.
  ///
  /// In en, this message translates to:
  /// **'Discovery is unavailable. Select “Add computer” to connect by invitation.'**
  String get discoveryFailed;

  /// No description provided for @updateHost.
  ///
  /// In en, this message translates to:
  /// **'Update PSH on the remote computer to use pairing with confirmation.'**
  String get updateHost;

  /// No description provided for @timeout.
  ///
  /// In en, this message translates to:
  /// **'{action}. The device did not respond in time.'**
  String timeout(String action);

  /// No description provided for @checkNetwork.
  ///
  /// In en, this message translates to:
  /// **'{action}. Check the network and make sure hosting is enabled.'**
  String checkNetwork(String action);

  /// No description provided for @invitationMismatch.
  ///
  /// In en, this message translates to:
  /// **'This invitation is for another device.'**
  String get invitationMismatch;

  /// No description provided for @invitationUsed.
  ///
  /// In en, this message translates to:
  /// **'This invitation has already been used. Restart hosting.'**
  String get invitationUsed;

  /// No description provided for @displayUnsupported.
  ///
  /// In en, this message translates to:
  /// **'The host does not support this display mode.'**
  String get displayUnsupported;

  /// No description provided for @negotiationFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not negotiate a connection ({status})'**
  String negotiationFailed(int status);

  /// No description provided for @hostBusy.
  ///
  /// In en, this message translates to:
  /// **'The host already has an active request or session.'**
  String get hostBusy;

  /// No description provided for @denied.
  ///
  /// In en, this message translates to:
  /// **'Connection request declined'**
  String get denied;

  /// No description provided for @approvalExpired.
  ///
  /// In en, this message translates to:
  /// **'Connection request timed out'**
  String get approvalExpired;

  /// No description provided for @notHosting.
  ///
  /// In en, this message translates to:
  /// **'The host is not accepting connections.'**
  String get notHosting;

  /// No description provided for @requestFailed.
  ///
  /// In en, this message translates to:
  /// **'Could not send connection request ({status})'**
  String requestFailed(int status);

  /// No description provided for @screenPermission.
  ///
  /// In en, this message translates to:
  /// **'Allow PSH under Screen & System Audio Recording, then restart the app and enable hosting again.'**
  String get screenPermission;

  /// No description provided for @inputPermission.
  ///
  /// In en, this message translates to:
  /// **'Allow PSH under Accessibility and enable hosting again.'**
  String get inputPermission;

  /// No description provided for @macVersion.
  ///
  /// In en, this message translates to:
  /// **'Screen capture requires macOS 13 or later.'**
  String get macVersion;

  /// No description provided for @macDisplay.
  ///
  /// In en, this message translates to:
  /// **'Could not prepare the Mac display. Check the host display settings.'**
  String get macDisplay;

  /// No description provided for @invalidInvitation.
  ///
  /// In en, this message translates to:
  /// **'Check the complete PSH invitation and local IPv4 address.'**
  String get invalidInvitation;

  /// No description provided for @invalidRoute.
  ///
  /// In en, this message translates to:
  /// **'Check the host LAN address and allow local traffic in the VPN settings.'**
  String get invalidRoute;

  /// No description provided for @unsupportedMode.
  ///
  /// In en, this message translates to:
  /// **'This connection mode is unavailable on this platform.'**
  String get unsupportedMode;

  /// No description provided for @qualityRejected.
  ///
  /// In en, this message translates to:
  /// **'The host could not apply the video settings. Try changing them when reconnecting.'**
  String get qualityRejected;

  /// No description provided for @highFrameRate.
  ///
  /// In en, this message translates to:
  /// **'90 or 120 FPS requires native HEVC.'**
  String get highFrameRate;

  /// No description provided for @nativeResolution.
  ///
  /// In en, this message translates to:
  /// **'Set the native HEVC resolution when connecting.'**
  String get nativeResolution;

  /// No description provided for @languageName.
  ///
  /// In en, this message translates to:
  /// **'English'**
  String get languageName;

  /// No description provided for @linuxX11.
  ///
  /// In en, this message translates to:
  /// **'Hosting requires an X11 desktop with XTest. Sign in to an X11 session to share this computer.'**
  String get linuxX11;

  /// No description provided for @linuxDisplay.
  ///
  /// In en, this message translates to:
  /// **'Sharing on Linux requires a single X11 display. Disable other displays and try again.'**
  String get linuxDisplay;

  /// No description provided for @linuxAudioServer.
  ///
  /// In en, this message translates to:
  /// **'PSH can’t connect to the audio server. Start PulseAudio or PipeWire Pulse and try again.'**
  String get linuxAudioServer;

  /// No description provided for @slowFrames.
  ///
  /// In en, this message translates to:
  /// **'Delayed video frames'**
  String get slowFrames;
}

class _AppLocalizationsDelegate extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) => <String>['en', 'ru'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'ru':
      return AppLocalizationsRu();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
