import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stream_core/stream_core.dart';

import '../desktop/desktop_controller.dart';
import '../l10n/strings.dart';
import 'remote_input_surface.dart';
import 'session_shortcut.dart';
import 'stream_settings.dart';
import 'workspace_panel.dart';

/// Presents the remote desktop with windowed or fullscreen controls.
class RemoteDesktopView extends StatelessWidget {
  const RemoteDesktopView({
    required this.controller,
    required this.status,
    required this.onDisconnect,
    required this.onFullscreen,
    required this.onStopHosting,
    super.key,
  });

  /// Active session and input destination.
  final DesktopController controller;

  /// Feedback associated with the current connection.
  final DesktopStatus? status;

  /// Requests termination of the outgoing session.
  final VoidCallback onDisconnect;

  /// Requests a change in window mode.
  final VoidCallback onFullscreen;

  /// Stops incoming connections when hosting is active.
  final VoidCallback? onStopHosting;

  @override
  Widget build(BuildContext context) {
    final fullscreen = controller.isFullscreen;
    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        switch (SessionShortcut.match(event, fullscreen: fullscreen)) {
          case SessionShortcut.exitFullscreen:
            node.requestFocus();
            onFullscreen();
          case SessionShortcut.cycleStatistics:
            controller.setStatisticsMode(controller.statisticsMode.next);
          case null:
            return KeyEventResult.ignored;
        }
        return KeyEventResult.handled;
      },
      child: fullscreen ? _buildFullscreen(context) : _buildWindowed(context),
    );
  }

  /// Overlays controls without shrinking the video area.
  Widget _buildFullscreen(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      _buildViewport(context),
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        child: Center(child: _FullscreenToolbar(actions: _sessionActions(context, fullscreen: true))),
      ),
    ],
  );

  /// Places session controls alongside the video surface.
  Widget _buildWindowed(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _buildToolbar(context),
      if (status case final message?)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          child: WorkspaceMessage(message: message.describe(context.strings)),
        ),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
          child: ClipRRect(borderRadius: BorderRadius.circular(14), child: _buildViewport(context)),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: Text(context.strings.keyboardHint, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      ),
    ],
  );

  /// Keeps video and pointer input in the same bounds.
  Widget _buildViewport(BuildContext context) {
    final mode = controller.statisticsMode;
    final diagnostics = mode == StreamStatisticsMode.hidden ? null : controller.streamDiagnostics;
    final temporaryTrust = status?.event == DesktopEvent.temporaryTrust;
    final message = controller.isFullscreen && !temporaryTrust ? status?.describe(context.strings) : null;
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
                  if (message != null) ...[WorkspaceMessage(message: message), const SizedBox(height: 8)],
                  if (diagnostics != null)
                    Align(
                      alignment: AlignmentDirectional.bottomEnd,
                      child: _DiagnosticsOverlay(
                        diagnostics: diagnostics,
                        showTrustNotice: controller.isFullscreen && temporaryTrust,
                        controller: controller,
                        backgroundQuality: controller.backgroundQualityRequested,
                        automaticFrameRateLimit: controller.automaticFrameRateLimit,
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  /// Presents the actions available in the active session.
  Widget _buildToolbar(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(bottom: BorderSide(color: theme.colorScheme.outlineVariant)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
        child: Row(
          children: [
            const Icon(Icons.circle, size: 9, color: Color(0xFF7BE0B5)),
            const SizedBox(width: 11),
            Expanded(child: Text(context.strings.remoteDesktop, maxLines: 1, overflow: TextOverflow.ellipsis)),
            ..._sessionActions(context, fullscreen: false),
          ],
        ),
      ),
    );
  }

  /// Commands shared by both window modes.
  List<Widget> _sessionActions(BuildContext context, {required bool fullscreen}) => [
    if (controller.hostInvitation != null)
      TextButton.icon(
        onPressed: onStopHosting,
        icon: const Icon(Icons.stop_circle_outlined, size: 18),
        label: Text(context.strings.stopHosting),
      ),
    IconButton(
      tooltip: context.strings.streamSettings,
      onPressed: () => unawaited(StreamSettingsDialog.show(context, controller)),
      icon: const Icon(Icons.settings_rounded),
    ),
    IconButton(
      tooltip: fullscreen ? context.strings.exitFullscreen : context.strings.fullscreen,
      onPressed: onFullscreen,
      icon: Icon(fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded),
    ),
    const SizedBox(width: 6),
    IconButton(
      tooltip: context.strings.disconnect,
      color: Theme.of(context).colorScheme.error,
      onPressed: onDisconnect,
      icon: const Icon(Icons.link_off_rounded),
    ),
  ];
}

/// Live stream statistics displayed over the remote image.
class _DiagnosticsOverlay extends StatelessWidget {
  const _DiagnosticsOverlay({
    required this.diagnostics,
    required this.showTrustNotice,
    required this.controller,
    required this.backgroundQuality,
    required this.automaticFrameRateLimit,
  });

  /// Latest received network and video measurements.
  final ValueListenable<StreamDiagnostics?> diagnostics;

  /// Whether detailed statistics should include a temporary-trust reminder.
  final bool showTrustNotice;

  /// Source of requested quality and actual geometry.
  final DesktopController controller;

  /// Whether reduced background quality is requested.
  final bool backgroundQuality;

  /// Automatic frame rate ceiling in FPS.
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
        frameDeliveryMs: delivery,
        receiverProcessingMs: processing,
        roundTripMs: roundTrip,
        stalled: _,
        host: host,
        candidateProtocol: protocol,
      ) = sample;
      final strings = context.strings;
      String decimal(double value) =>
          strings.localeName == 'ru' ? value.toStringAsFixed(1).replaceFirst('.', ',') : value.toStringAsFixed(1);
      final health = StreamHealth.assess(sample);
      final frameRate = '${fps?.toStringAsFixed(0) ?? '—'} FPS';
      final directVideo = protocol == 'tcp-direct';
      final latencyLabel = directVideo ? strings.controlLatency : strings.networkLatency;
      if (controller.statisticsMode == StreamStatisticsMode.compact) {
        final theme = Theme.of(context);
        final latency = strings.compactRtt(roundTrip == null ? '—' : decimal(roundTrip));
        final separator = Text('  ·  ', style: TextStyle(color: theme.colorScheme.onSurfaceVariant));
        return Semantics(
          container: true,
          label: strings.streamStatistics,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: DecoratedBox(
              decoration: ShapeDecoration(color: theme.colorScheme.surface.withValues(alpha: 0.9), shape: const StadiumBorder()),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: DefaultTextStyle(
                  style: theme.textTheme.labelMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _StreamQualityIndicator(health: health, latencyLabel: latencyLabel, dotOnly: true),
                      const SizedBox(width: 8),
                      Text(latency, semanticsLabel: '$latencyLabel $latency'),
                      separator,
                      Text(frameRate),
                      separator,
                      Text(strings.bitrate(bitrate == null ? '—' : decimal(bitrate))),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      }
      final video = [
        if (width != null && height != null) '$width × $height',
        if (fps != null) frameRate,
        if (bitrate != null) strings.bitrate(decimal(bitrate)),
        ?codec,
      ];
      final desktop = controller.actualDesktopSize;
      final requested = controller.requestedDesktopSize;
      final target = controller.targetStreamProfile;
      final geometry = [
        if (desktop != null) strings.desktopSize(desktop.width, desktop.height),
        if (requested != null && requested != desktop) strings.requestedSize(requested.width, requested.height),
        if (target != null) strings.targetSize(target.width, target.height),
      ];
      final network = [
        if (protocol != null) directVideo ? 'TCP-DIRECT' : protocol,
        if (roundTrip != null) strings.roundTrip(latencyLabel, decimal(roundTrip)),
        if (jitter != null) strings.jitter(decimal(jitter)),
        if (loss != null) strings.loss(decimal(loss)),
      ];
      final playback = [
        if (backgroundQuality) strings.backgroundMode,
        if (automaticFrameRateLimit case final limit? when !backgroundQuality) strings.autoLimit(limit),
        if (jitterBuffer != null) strings.buffer(decimal(jitterBuffer)),
        if (droppedFrames != null && droppedFrames > 0) strings.droppedCount(droppedFrames),
      ];
      final decode = [
        if (decodeTime != null) strings.decode(decimal(decodeTime)),
        ?decoder,
        if (keyFrames != null && keyFrames > 0) strings.keyFrameCount(keyFrames),
        if (freezes != null && freezes > 0) strings.freezeCount(freezes),
      ];
      final hostVideo = <String>[];
      final hostLink = <String>[];
      if (host != null) {
        if (host.captureFps case final fps?) {
          hostVideo.add(strings.capture(fps.toStringAsFixed(0)));
        }
        if (host.encodedFps case final fps?) {
          hostVideo.add(strings.encode(fps.toStringAsFixed(0)));
        }
        if (host.averageEncodeMs case final delay?) {
          hostVideo.add(strings.encodeTime(decimal(delay)));
        }
        if (host.encoderImplementation case final name?) {
          hostVideo.add(name);
        }
        if (host.availableOutgoingMbps case final capacity?) {
          hostLink.add(strings.capacity(decimal(capacity)));
        }
        if (host.qualityLimitationReason == 'bandwidth' && health != StreamHealth.bandwidthLimited) {
          hostLink.add(strings.bandwidthLimited);
        } else if (host.qualityLimitationReason == 'cpu' && health != StreamHealth.cpuLimited) {
          hostLink.add(strings.cpuLimited);
        }
      }

      final theme = Theme.of(context);
      return Semantics(
        container: true,
        label: context.strings.streamStatistics,
        child: DecoratedBox(
          decoration: BoxDecoration(color: theme.colorScheme.surface.withValues(alpha: 0.9), borderRadius: BorderRadius.circular(10)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: DefaultTextStyle(
              style: theme.textTheme.labelSmall!.copyWith(color: theme.colorScheme.onSurface),
              textAlign: TextAlign.end,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (video.isNotEmpty) Text(video.join(' · ')),
                  if (geometry.isNotEmpty) Text(geometry.join(' · ')),
                  if (network.isNotEmpty) Text(network.join(' · ')),
                  if (delivery != null) Text(strings.delivery(decimal(delivery))),
                  if (processing != null) Text(strings.processing(decimal(processing))),
                  if (playback.isNotEmpty) Text(playback.join(' · ')),
                  if (decode.isNotEmpty) Text(decode.join(' · ')),
                  if (hostVideo.isNotEmpty) Text(hostVideo.join(' · ')),
                  if (hostLink.isNotEmpty) Text(hostLink.join(' · ')),
                  _StreamQualityIndicator(health: health, latencyLabel: latencyLabel),
                  if (showTrustNotice)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        strings.temporaryTrustShort,
                        semanticsLabel: strings.temporaryTrust,
                        style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// Shows the playback rating and the strongest symptom behind it.
class _StreamQualityIndicator extends StatelessWidget {
  const _StreamQualityIndicator({required this.health, required this.latencyLabel, this.dotOnly = false});

  /// Uses a single colored dot in the compact overlay.
  final bool dotOnly;

  /// Playback assessment for the current interval.
  final StreamHealth health;

  /// Identifies the connection used for round-trip measurements.
  final String latencyLabel;

  /// Explanation shown beside a reduced rating.
  String? _reason(BuildContext context) => switch (health) {
    StreamHealth.insufficient || StreamHealth.healthy => null,
    StreamHealth.stalled => context.strings.stalled,
    StreamHealth.frozen => context.strings.frozen,
    StreamHealth.severeLoss => context.strings.severeLoss,
    StreamHealth.highLatency || StreamHealth.elevatedLatency => latencyLabel,
    StreamHealth.unstablePlayback => context.strings.unstablePlayback,
    StreamHealth.excessiveBuffering || StreamHealth.buffering => context.strings.buffering,
    StreamHealth.videoDelay || StreamHealth.severeVideoDelay => context.strings.slowFrames,
    StreamHealth.packetLoss => context.strings.packetLoss,
    StreamHealth.jitter => context.strings.elevatedJitter,
    StreamHealth.droppedFrames => context.strings.droppedFrames,
    StreamHealth.bandwidthLimited => context.strings.bandwidthLimited,
    StreamHealth.cpuLimited => context.strings.cpuLimited,
  };

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (health.quality) {
      StreamQuality.excellent => (context.strings.excellent, const Color(0xFF75E699)),
      StreamQuality.fair => (context.strings.fair, const Color(0xFFFFE066)),
      StreamQuality.poor => (context.strings.poor, const Color(0xFFFF7575)),
      null => (context.strings.insufficient, Theme.of(context).colorScheme.onSurfaceVariant),
    };
    if (dotOnly) {
      return Icon(Icons.circle, size: 9, color: color, semanticLabel: '${context.strings.streamQuality}$label');
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(context.strings.streamQuality),
        Flexible(
          child: Text(
            label,
            style: TextStyle(color: color, fontWeight: FontWeight.w700),
          ),
        ),
        if (_reason(context) case final reason?) Flexible(child: Text(' · $reason')),
      ],
    );
  }
}

/// Controls revealed at the upper edge of fullscreen video.
class _FullscreenToolbar extends StatefulWidget {
  const _FullscreenToolbar({required this.actions});

  /// Available session actions.
  final List<Widget> actions;

  @override
  State<_FullscreenToolbar> createState() => _FullscreenToolbarState();
}

/// Tracks pointer access to the fullscreen controls.
class _FullscreenToolbarState extends State<_FullscreenToolbar> {
  /// Whether the toolbar is visible.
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
              tooltip: context.strings.showToolbar,
              constraints: const BoxConstraints.tightFor(width: 46, height: 28),
              padding: EdgeInsets.zero,
              onPressed: () => setState(() => _isOpen = true),
              icon: const Icon(Icons.keyboard_arrow_down_rounded),
            ),
    ),
  );
}
