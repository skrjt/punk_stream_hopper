import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../desktop/stream_diagnostics.dart';
import 'desktop_controller.dart';
import 'remote_input_surface.dart';
import 'stream_settings.dart';
import 'workspace_panel.dart';

class RemoteDesktopView extends StatelessWidget {
  const RemoteDesktopView({
    required this.controller,
    required this.status,
    required this.onDisconnect,
    required this.onFullscreen,
    required this.onStopHosting,
    super.key,
  });

  final DesktopController controller;
  final String? status;
  final VoidCallback onDisconnect;
  final VoidCallback onFullscreen;
  final VoidCallback? onStopHosting;

  @override
  Widget build(BuildContext context) {
    final fullscreen = controller.isFullscreen;
    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (!fullscreen || event.logicalKey != LogicalKeyboardKey.escape) {
          return KeyEventResult.ignored;
        }
        if (event is KeyDownEvent) onFullscreen();
        return KeyEventResult.handled;
      },
      child: fullscreen ? _buildFullscreen(context) : _buildWindowed(context),
    );
  }

  Widget _buildFullscreen(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      _buildViewport(message: status),
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: Center(
          child: _FullscreenToolbar(
            actions: _sessionActions(context, fullscreen: true),
          ),
        ),
      ),
    ],
  );

  Widget _buildWindowed(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _buildToolbar(context),
      if (status case final message?)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          child: WorkspaceMessage(message: message),
        ),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: _buildViewport(),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: Text(
          'Щёлкните по кадру, чтобы передать клавиатуру. Ctrl+Shift+F12 вернёт её в приложение.',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    ],
  );

  Widget _buildViewport({String? message}) {
    final diagnostics = controller.showStreamDiagnostics
        ? controller.streamDiagnostics
        : null;
    return Stack(
      fit: StackFit.expand,
      children: [
        RemoteInputSurface(controller: controller),
        if (message != null || diagnostics != null)
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: IgnorePointer(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (message != null) ...[
                    WorkspaceMessage(message: message),
                    const SizedBox(height: 8),
                  ],
                  if (diagnostics != null)
                    Align(
                      alignment: AlignmentDirectional.bottomEnd,
                      child: _DiagnosticsOverlay(
                        diagnostics: diagnostics,
                        controller: controller,
                        backgroundQuality:
                            controller.backgroundQualityRequested,
                        automaticFrameRateLimit:
                            controller.automaticFrameRateLimit,
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildToolbar(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(
          bottom: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
        child: Row(
          children: [
            const Icon(Icons.circle, size: 9, color: Color(0xFF7BE0B5)),
            const SizedBox(width: 11),
            const Expanded(
              child: Text(
                'Удалённый рабочий стол',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            ..._sessionActions(context, fullscreen: false),
          ],
        ),
      ),
    );
  }

  List<Widget> _sessionActions(
    BuildContext context, {
    required bool fullscreen,
  }) => [
    if (controller.hostInvitation != null)
      TextButton.icon(
        onPressed: onStopHosting,
        icon: const Icon(Icons.stop_circle_outlined, size: 18),
        label: const Text('Остановить приём'),
      ),
    IconButton(
      tooltip: 'Настройки стрима',
      onPressed: () => unawaited(showStreamSettings(context, controller)),
      icon: const Icon(Icons.settings_rounded),
    ),
    IconButton(
      tooltip: fullscreen ? 'Выйти из полноэкранного режима' : 'На весь экран',
      onPressed: onFullscreen,
      icon: Icon(
        fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
      ),
    ),
    const SizedBox(width: 6),
    IconButton(
      tooltip: 'Завершить сеанс',
      color: Theme.of(context).colorScheme.error,
      onPressed: onDisconnect,
      icon: const Icon(Icons.link_off_rounded),
    ),
  ];
}

class _DiagnosticsOverlay extends StatelessWidget {
  const _DiagnosticsOverlay({
    required this.diagnostics,
    required this.controller,
    required this.backgroundQuality,
    required this.automaticFrameRateLimit,
  });

  final ValueListenable<StreamDiagnostics?> diagnostics;
  final DesktopController controller;
  final bool backgroundQuality;
  final int? automaticFrameRateLimit;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: diagnostics,
    builder: (context, sample, _) {
      if (sample == null) return const SizedBox.shrink();
      final (
        width: width,
        height: height,
        fps: fps,
        bitrateMbps: bitrate,
        jitterMs: jitter,
        jitterBufferMs: jitterBuffer,
        averageDecodeMs: decodeTime,
        decoderImplementation: decoder,
        droppedFrames: droppedFrames,
        keyFramesDecoded: keyFrames,
        freezeCount: freezes,
        codec: codec,
        packetLossPercent: loss,
        roundTripMs: roundTrip,
        stalled: stalled,
        host: host,
        candidateProtocol: protocol,
      ) = sample;
      final video = [
        if (width != null && height != null) '$width × $height',
        if (fps != null) '${fps.toStringAsFixed(0)} FPS',
        if (bitrate != null) '${_decimal(bitrate)} Мбит/с',
        ?codec,
      ];
      final desktop = controller.actualDesktopSize;
      final requested = controller.requestedDesktopSize;
      final target = controller.targetStreamProfile;
      final geometry = [
        if (desktop != null)
          'Рабочий стол ${desktop.width} × ${desktop.height}',
        if (requested != null && requested != desktop)
          'Запрошен стол ${requested.width} × ${requested.height}',
        if (target != null) 'Цель видео ${target.width} × ${target.height}',
      ];
      final network = [
        ?protocol,
        if (jitter != null) 'Джиттер ${_decimal(jitter)} мс',
        if (loss != null) 'Потери ${_decimal(loss)}%',
        if (roundTrip != null) 'RTT ${roundTrip.toStringAsFixed(0)} мс',
      ];
      final playback = [
        if (backgroundQuality) 'Фоновый режим · до 15 FPS',
        if (automaticFrameRateLimit case final limit? when !backgroundQuality)
          'Авто · до $limit FPS',
        if (jitterBuffer != null) 'Буфер ${_decimal(jitterBuffer)} мс',
        if (droppedFrames != null && droppedFrames > 0)
          'Пропущено кадров: $droppedFrames',
      ];
      final decode = [
        if (decodeTime != null) 'Декодирование ${_decimal(decodeTime)} мс/кадр',
        ?decoder,
        if (keyFrames != null && keyFrames > 0) 'Ключевых кадров: $keyFrames',
        if (freezes != null && freezes > 0) 'Пауз: $freezes',
      ];
      final hostVideo = <String>[];
      final hostLink = <String>[];
      if (host != null) {
        if (host.captureFps case final fps?) {
          hostVideo.add('Захват ${fps.toStringAsFixed(0)} FPS');
        }
        if (host.encodedFps case final fps?) {
          hostVideo.add('Кодирование ${fps.toStringAsFixed(0)} FPS');
        }
        if (host.averageEncodeMs case final delay?) {
          hostVideo.add('${_decimal(delay)} мс/кадр');
        }
        if (host.encoderImplementation case final name?) {
          hostVideo.add(name);
        }
        if (host.availableOutgoingMbps case final capacity?) {
          hostLink.add('Оценка канала ${_decimal(capacity)} Мбит/с');
        }
        if (host.qualityLimitationReason case 'bandwidth') {
          hostLink.add('Поток ограничен сетью');
        } else if (host.qualityLimitationReason case 'cpu') {
          hostLink.add('Поток ограничен нагрузкой хоста');
        }
      }
      final warning = switch ((stalled, loss, jitter, roundTrip)) {
        (true, _, _, _) => 'Задержка кадров',
        (_, final loss?, _, _) when loss >= 2 => 'Высокие потери пакетов',
        (_, _, _, final roundTrip?) when roundTrip >= 150 =>
          'Высокая задержка сети',
        (_, _, final jitter?, _)
            when jitter >= 30 && (droppedFrames ?? 0) > 0 =>
          'Высокий джиттер',
        _ => null,
      };
      if (video.isEmpty &&
          geometry.isEmpty &&
          network.isEmpty &&
          playback.isEmpty &&
          decode.isEmpty &&
          hostVideo.isEmpty &&
          hostLink.isEmpty &&
          warning == null) {
        return const SizedBox.shrink();
      }

      final theme = Theme.of(context);
      return Semantics(
        container: true,
        label: 'Статистика стрима',
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: theme.colorScheme.surface.withValues(alpha: 0.9),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: DefaultTextStyle(
              style: theme.textTheme.labelSmall!.copyWith(
                color: theme.colorScheme.onSurface,
              ),
              textAlign: TextAlign.end,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (video.isNotEmpty) Text(video.join(' · ')),
                  if (geometry.isNotEmpty) Text(geometry.join(' · ')),
                  if (network.isNotEmpty) Text(network.join(' · ')),
                  if (playback.isNotEmpty) Text(playback.join(' · ')),
                  if (decode.isNotEmpty) Text(decode.join(' · ')),
                  if (hostVideo.isNotEmpty) Text(hostVideo.join(' · ')),
                  if (hostLink.isNotEmpty) Text(hostLink.join(' · ')),
                  if (warning != null)
                    Text(
                      warning,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  static String _decimal(double value) =>
      value.toStringAsFixed(1).replaceFirst('.', ',');
}

class _FullscreenToolbar extends StatefulWidget {
  const _FullscreenToolbar({required this.actions});

  final List<Widget> actions;

  @override
  State<_FullscreenToolbar> createState() => _FullscreenToolbarState();
}

class _FullscreenToolbarState extends State<_FullscreenToolbar> {
  bool _isOpen = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    hitTestBehavior: HitTestBehavior.opaque,
    onEnter: (_) => setState(() => _isOpen = true),
    onExit: (_) => setState(() => _isOpen = false),
    child: Material(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: const BorderRadius.vertical(bottom: Radius.circular(12)),
      child: _isOpen
          ? Row(mainAxisSize: MainAxisSize.min, children: widget.actions)
          : IconButton(
              tooltip: 'Показать панель сеанса',
              constraints: const BoxConstraints.tightFor(width: 46, height: 28),
              padding: EdgeInsets.zero,
              onPressed: () => setState(() => _isOpen = true),
              icon: const Icon(Icons.keyboard_arrow_down_rounded),
            ),
    ),
  );
}
