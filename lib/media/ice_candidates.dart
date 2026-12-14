part of 'desktop_media.dart';

/// Negotiates ICE candidates and applies the same route policy to both SDPs.
abstract final class _IceCandidates {
  /// Matches entire ICE candidate lines including their terminators.
  static final _iceCandidateLine = RegExp(r'^a=candidate:[^\r\n]*(?:\r\n|[\r\n]|$)', multiLine: true);

  /// Extracts the transport and address from a candidate.
  static final _iceCandidateFields = RegExp(
    r'^(?:a=)?candidate:\S+[ \t]+[0-9]+[ \t]+(\S+)[ \t]+[0-9]+[ \t]+(\S+)[ \t]+[0-9]+[ \t]+typ[ \t]+\S+',
    caseSensitive: false,
  );

  /// Returns the local SDP after gathering and applying route restrictions.
  static Future<String> gather(
    RTCPeerConnection peer,
    RTCSessionDescription description, {
    bool tcpOnly = false,
    String? lanAddress,
  }) async {
    final gathered = Completer<void>();
    const complete = RTCIceGatheringState.RTCIceGatheringStateComplete;
    peer.onIceGatheringState = (state) {
      if (state == complete && !gathered.isCompleted) {
        gathered.complete();
      }
    };
    try {
      await peer.setLocalDescription(description);
      if (await peer.getIceGatheringState() != complete) {
        await gathered.future.timeout(
          const Duration(seconds: 5),
          onTimeout: () => throw TimeoutException('Could not gather local ICE candidates'),
        );
      }
      final sdp = (await peer.getLocalDescription())?.sdp;
      if (tcpOnly || lanAddress != null) {
        return restrict(
          sdp ?? '',
          tcpOnly: tcpOnly,
          lanAddress: lanAddress,
          noCandidates: lanAddress != null
              ? 'WebRTC found no local ICE candidates for LAN address $lanAddress.'
              : 'WebRTC found no local TCP ICE candidates.',
        );
      }
      if (sdp == null || !sdp.contains('\na=candidate:')) {
        throw StateError('No local ICE candidates in the WebRTC description');
      }
      return sdp;
    } finally {
      peer.onIceGatheringState = null;
    }
  }

  /// Reads protocol and address from a candidate or SDP attribute.
  static ({String protocol, String address})? parse(String candidate) {
    final fields = _iceCandidateFields.firstMatch(candidate);
    if (fields == null) return null;
    return (protocol: fields[1]!.toLowerCase(), address: fields[2]!);
  }

  /// Checks that the offer contains candidates exclusively for TCP.
  static bool offersOnlyTcp(String offer) {
    final candidates = _iceCandidateLine.allMatches(offer);
    return candidates.isNotEmpty && candidates.every((match) => parse(match[0]!)?.protocol == 'tcp');
  }

  /// Removes disallowed candidates and rejects an empty route set.
  static String restrict(String sdp, {required bool tcpOnly, required String? lanAddress, required String noCandidates}) {
    var foundCandidate = false;
    final filtered = sdp.replaceAllMapped(_iceCandidateLine, (match) {
      final line = match[0]!;
      final candidate = parse(line);
      if (candidate == null ||
          (candidate.protocol != 'tcp' && (tcpOnly || candidate.protocol != 'udp')) ||
          (lanAddress != null && candidate.address != lanAddress)) {
        return '';
      }
      foundCandidate = true;
      return line;
    });
    if (!foundCandidate) throw MediaRouteException(noCandidates);
    return filtered;
  }
}
