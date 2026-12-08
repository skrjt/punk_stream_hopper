/// Последние измерения входящего видео и соединения WebRTC.
typedef StreamDiagnostics = ({
  int? width,
  int? height,
  double? fps,
  double? bitrateMbps,
  double? jitterMs,
  double? packetLossPercent,
  double? roundTripMs,
  bool stalled,
});
