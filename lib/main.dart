import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:material_ui/material_ui.dart';
import 'package:punk_windows/punk_windows.dart';
import 'package:stream_lan/stream_lan.dart';

import 'desktop/desktop_session_controller.dart';
import 'desktop/windows_remote_desktop_platform.dart';
import 'workspace/punk_stream_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isWindows) {
    runApp(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: Text('Платформа первого прототипа — Windows')),
        ),
      ),
    );
    return;
  }
  const controls = WindowsDesktopControls();
  final discovery = await _openDiscovery();
  final controller = DesktopSessionController(
    platform: WindowsRemoteDesktopPlatform(
      controls: controls,
      discovery: discovery,
    ),
    fullscreen: controls.setFullscreen,
  );
  runApp(_SessionLifecycle(controller: controller));
}

Future<LanDiscovery?> _openDiscovery() async {
  try {
    return await LanDiscovery.start();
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
