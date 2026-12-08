import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';
import 'package:punk_macos/punk_macos.dart';
import 'package:punk_windows/punk_windows.dart';
import 'package:stream_lan/stream_lan.dart';

import 'desktop/desktop_session_controller.dart';
import 'desktop/host_display.dart';
import 'desktop/install_trust_store.dart';
import 'desktop/macos_remote_desktop_platform.dart';
import 'desktop/windows_remote_desktop_platform.dart';
import 'workspace/punk_stream_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isWindows && !Platform.isMacOS) {
    runApp(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: Text('Поддерживаются Windows и macOS')),
        ),
      ),
    );
    return;
  }
  final discovery = await _openDiscovery();
  const windows = WindowsDesktopControls();
  const macos = MacOsDesktopControls();
  final trust = await InstallTrustStore.open(
    cipher: Platform.isMacOS
        ? (seal: macos.protectTrustState, open: macos.unprotectTrustState)
        : (seal: windows.protectTrustState, open: windows.unprotectTrustState),
  );
  final controller = Platform.isMacOS
      ? DesktopSessionController(
          platform: MacOsRemoteDesktopPlatform(
            controls: macos,
            discovery: discovery,
            trust: trust,
          ),
          fullscreen: macos.setFullscreen,
          preferredDisplay: await _preferredMacDisplay(macos),
          rememberDisplay: (display) => macos.rememberHostDisplay(display.name),
        )
      : DesktopSessionController(
          platform: WindowsRemoteDesktopPlatform(
            controls: windows,
            discovery: discovery,
            trust: trust,
          ),
          fullscreen: windows.setFullscreen,
        );
  runApp(_SessionLifecycle(controller: controller));
}

Future<HostDisplay?> _preferredMacDisplay(MacOsDesktopControls controls) async {
  try {
    final name = await controls.preferredHostDisplay();
    return switch (name) {
      'primary' => HostDisplay.primary,
      'virtual' || 'virtual1440p' || 'virtual4K' => HostDisplay.virtual,
      _ => null,
    };
  } catch (error) {
    stderr.writeln(
      'Не удалось прочитать выбранный дисплей (${error.runtimeType})',
    );
    return null;
  }
}

Future<LanDiscovery?> _openDiscovery() async {
  try {
    return await LanDiscovery.start(
      interface: Platform.isMacOS ? await preferredLanInterface() : null,
    );
  } on SocketException catch (error) {
    stderr.writeln('Обнаружение недоступно (${error.osError?.errorCode})');
    return null;
  }
}

class _SessionLifecycle extends StatefulWidget {
  const _SessionLifecycle({required this.controller});

  final DesktopSessionController controller;

  @override
  State<_SessionLifecycle> createState() => _SessionLifecycleState();
}

class _SessionLifecycleState extends State<_SessionLifecycle> {
  late final AppLifecycleListener _listener;

  @override
  void initState() {
    super.initState();
    _listener = AppLifecycleListener(
      onExitRequested: () async {
        try {
          await widget.controller.shutdown();
        } catch (error) {
          stderr.writeln(
            'Ошибка при остановке приложения (${error.runtimeType})',
          );
        }
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _listener.dispose();
    unawaited(
      widget.controller.shutdown().whenComplete(widget.controller.dispose),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      PunkStreamApp(controller: widget.controller);
}
