import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse, PlatformDispatcher, Size;

import 'package:material_ui/material_ui.dart';
import 'package:stream_lan/stream_lan.dart';

import 'desktop/desktop_controller.dart';
import 'desktop/desktop_session_controller.dart';
import 'desktop/install_trust_store.dart';
import 'desktop/language_preference.dart';
import 'desktop/linux_remote_desktop_platform.dart';
import 'desktop/macos_remote_desktop_platform.dart';
import 'desktop/viewer_display.dart';
import 'desktop/windows_remote_desktop_platform.dart';
import 'l10n/generated/app_localizations.dart';
import 'l10n/strings.dart';
import 'platform/linux_desktop_controls.dart';
import 'platform/macos_desktop_controls.dart';
import 'platform/windows_desktop_controls.dart';
import 'workspace/punk_stream_app.dart';

/// Starts the desktop workspace on supported systems.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isWindows && !Platform.isMacOS && !Platform.isLinux) {
    runApp(
      MaterialApp(
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Builder(
          builder: (context) => Scaffold(body: Center(child: Text(context.strings.unsupported))),
        ),
      ),
    );
    return;
  }
  runApp(await _SessionLifecycle.create());
}

/// Binds the session lifetime to the application window.
class _SessionLifecycle extends StatefulWidget {
  const _SessionLifecycle({required this.controller, required this.preference, required this.initialLanguage});

  /// Session owner for the lifetime of the application.
  final DesktopSessionController controller;

  /// Per-user storage for the selected language.
  final LanguagePreference preference;

  /// Initial language code or null for the system default.
  final String? initialLanguage;

  /// Initializes discovery and selects the native platform adapters.
  static Future<_SessionLifecycle> create() async {
    final discovery = await _openDiscovery();
    const windows = WindowsDesktopControls();
    const macos = MacOsDesktopControls();
    const linux = LinuxDesktopControls();
    final controller = switch (Platform.operatingSystem) {
      'linux' => DesktopSessionController(
        platform: LinuxRemoteDesktopPlatform(
          controls: linux,
          discovery: discovery,
          trust: await InstallTrustStore.open(cipher: null),
          viewerDisplay: _viewerDisplay,
        ),
        fullscreen: linux.setFullscreen,
        readMonitor: linux.viewerDisplay,
      ),
      'macos' => DesktopSessionController(
        platform: MacOsRemoteDesktopPlatform(
          controls: macos,
          discovery: discovery,
          trust: await InstallTrustStore.open(cipher: (seal: macos.protectTrustState, open: macos.unprotectTrustState)),
          viewerDisplay: _viewerDisplay,
        ),
        fullscreen: macos.setFullscreen,
        readMonitor: _viewerMonitor,
      ),
      'windows' => DesktopSessionController(
        platform: WindowsRemoteDesktopPlatform(
          controls: windows,
          discovery: discovery,
          trust: await InstallTrustStore.open(cipher: (seal: windows.protectTrustState, open: windows.unprotectTrustState)),
          viewerDisplay: _viewerDisplay,
        ),
        fullscreen: windows.setFullscreen,
        systemKeys: windows.systemKeys,
        readMonitor: windows.viewerDisplay,
      ),
      _ => throw UnsupportedError(Platform.operatingSystem),
    };
    final preference = LanguagePreference.forUser();
    return _SessionLifecycle(controller: controller, preference: preference, initialLanguage: await preference.read());
  }

  /// Reports the viewer's physical resolution and refresh rate.
  static Future<ViewerMonitor?> _viewerMonitor() async {
    final view = PlatformDispatcher.instance.implicitView;
    if (view == null) return null;
    final display = ViewerDisplay.screen(view);
    if (display == null || !display.size.isFinite || display.size.isEmpty || !display.refreshRate.isFinite) return null;
    return (width: display.size.width.round(), height: display.size.height.round(), refreshRate: display.refreshRate.round());
  }

  /// Physical display dimensions when a Flutter view is available.
  static Size? _viewerDisplay() {
    final view = PlatformDispatcher.instance.implicitView;
    return view == null ? null : ViewerDisplay.size(view);
  }

  /// Keeps manual connection available when discovery cannot start.
  static Future<LanDiscovery?> _openDiscovery() async {
    try {
      return await LanDiscovery.start();
    } on SocketException catch (error) {
      stderr.writeln('Discovery unavailable (${error.osError?.errorCode})');
      return null;
    }
  }

  @override
  State<_SessionLifecycle> createState() => _SessionLifecycleState();
}

/// Forwards window activity and waits for shutdown before exit.
class _SessionLifecycleState extends State<_SessionLifecycle> {
  /// Window observation released when the application detaches.
  late final AppLifecycleListener _listener;

  @override
  void initState() {
    super.initState();
    _listener = AppLifecycleListener(
      onStateChange: (state) => widget.controller.setViewerActive(state == AppLifecycleState.resumed),
      onExitRequested: () async {
        try {
          await widget.controller.shutdown();
        } catch (error) {
          stderr.writeln('Shutdown failed (${error.runtimeType})');
        }
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _listener.dispose();
    unawaited(widget.controller.shutdown().whenComplete(widget.controller.dispose));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PunkStreamApp(
    controller: widget.controller,
    initialLanguage: widget.initialLanguage,
    onLanguageChanged: (code) => unawaited(widget.preference.save(code)),
  );
}
