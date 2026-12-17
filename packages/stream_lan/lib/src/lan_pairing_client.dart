part of 'lan_pairing.dart';

/// Associates a decrypted wake address with the authenticated host.
typedef _SaveWake = Future<void> Function(String hostId, WakeOnLan target);

/// Requests access from a new or previously trusted host.
abstract final class LanPairingClient {
  /// Obtains a single-use invitation using host approval or existing trust.
  static Future<PairingInvitation> request({
    required String address,
    required int port,
    required String name,
    required String deviceId,
    required Future<bool> Function(String code) confirm,
    LanTrustedPeer? trustedPeer,
    Future<void>? cancelPairing,
    PairingInvitation? manualInvitation,
    required Future<void> Function(LanTrustedPeer) saveTrusted,
    _SaveWake? saveWake,
  }) async {
    final endpoint = _pairingEndpoint(address, port);
    if (manualInvitation != null && (manualInvitation.endpoint.host != endpoint.host || manualInvitation.endpoint.port != endpoint.port)) {
      throw const FormatException('The invitation specifies another address or port');
    }
    final viewer = (id: _PairingMessage.validId(deviceId), name: _PairingMessage.validName(name));
    final client = HttpClient()..connectionTimeout = _ioTimeout;
    client.findProxy = (_) => 'DIRECT';
    try {
      if (trustedPeer != null) {
        try {
          return await _requestTrusted(client, endpoint, viewer.id, trustedPeer, saveWake);
        } on LanPairingException catch (error) {
          if (error.status != HttpStatus.forbidden) rethrow;
          throw const LanPairingException(HttpStatus.forbidden, savedPairingRejected: true);
        }
      }
      return await _requestFirst(client, endpoint, viewer, confirm, saveTrusted, manualInvitation, saveWake, cancelPairing);
    } finally {
      client.close(force: true);
    }
  }

  /// Requests approval from a new host. Older hosts still need the legacy code.
  static Future<PairingInvitation> _requestFirst(
    HttpClient client,
    Uri endpoint,
    _Identity viewer,
    Future<bool> Function(String code) confirm,
    Future<void> Function(LanTrustedPeer) saveTrusted,
    PairingInvitation? manualInvitation,
    _SaveWake? saveWake,
    Future<void>? cancelPairing,
  ) async {
    final keyPair = await _PairingCrypto.keyExchange.newKeyPair();
    try {
      final viewerKey = (await keyPair.extractPublicKey()).bytes;
      final commitment = _PairingMessage.encode((await _PairingCrypto.sha256.hash(viewerKey)).bytes);
      final manualProof = manualInvitation?.sign(role: 'pair', nonce: commitment, description: _PairingCrypto.manualDescription(viewer));
      final start = await _post(client, endpoint, {
        'step': 'start',
        'platform': _localPlatform,
        'deviceId': viewer.id,
        'name': viewer.name,
        'commitment': commitment,
        if (manualProof != null) 'manualProof': manualProof,
      }).timeout(_ioTimeout);
      final id = _PairingMessage.validId(start['id']);
      final host = (id: _PairingMessage.validId(start['deviceId']), name: _PairingMessage.validName(start['name']));
      if (host.id == viewer.id) {
        throw const LanPairingException(HttpStatus.forbidden);
      }
      final hostPlatform = PeerIdentity.platform(start['hostPlatform']);
      final hostKey = _PairingMessage.decode(start['publicKey'], length: 32);
      final keys = await _PairingCrypto.deriveKeys(
        keyPair: keyPair,
        remoteKey: hostKey,
        viewerKey: viewerKey,
        hostKey: hostKey,
        id: id,
        viewer: viewer,
        host: host,
        manualProof: manualProof,
        viewerPlatform: hostPlatform == null ? null : _localPlatform,
        hostPlatform: hostPlatform,
      );
      try {
        var expired = false;
        final confirmed = await confirm(hostPlatform != null ? '' : keys.code).timeout(
          _commitTimeout - _ioTimeout,
          onTimeout: () {
            expired = true;
            return false;
          },
        );
        final proof = await _PairingCrypto.firstProof(keys, confirm: confirmed);
        final request = {
          'step': confirmed ? 'finish' : 'cancel',
          if (confirmed && saveWake != null) 'includeWake': true,
          'id': id,
          'publicKey': _PairingMessage.encode(viewerKey),
          'proof': _PairingMessage.encode(proof.bytes),
        };
        if (!confirmed) {
          await _cancelFirst(client, endpoint, request);
          if (expired) throw const LanPairingException(HttpStatus.requestTimeout);
          throw const LanPairingException.cancelledByViewer();
        }
        final pending = _post(
          client,
          endpoint,
          request,
        ).timeout(_approvalTimeout + _ioTimeout, onTimeout: () => throw const LanPairingException(HttpStatus.requestTimeout));
        final finish = await Future.any([pending, if (cancelPairing != null) cancelPairing.then<Map<String, Object?>?>((_) => null)]);
        if (finish == null) {
          final cancelProof = await _PairingCrypto.firstProof(keys, confirm: false);
          await _cancelFirst(client, endpoint, {...request, 'step': 'cancel', 'proof': _PairingMessage.encode(cancelProof.bytes)});
          throw const LanPairingException.cancelledByViewer();
        }
        final response = await _PairingCrypto.decryptInvitation(finish, keys.invitationKey, keys.transcript, endpoint);
        await saveTrusted((id: host.id, name: host.name, platform: hostPlatform, key: keys.trustKey));
        if (response.wake case final wake?) await saveWake?.call(host.id, wake);
        return response.invitation;
      } finally {
        keys.invitationKey.destroy();
        keys.confirmationKey.destroy();
      }
    } finally {
      keyPair.destroy();
    }
  }

  /// Notifies the host that the viewer abandoned the attempt.
  static Future<void> _cancelFirst(HttpClient client, Uri endpoint, Map<String, Object> request) async {
    try {
      await _post(client, endpoint, request).timeout(_ioTimeout);
    } on Object catch (error) {
      if (error is! LanPairingException && error is! TimeoutException && error is! IOException && error is! FormatException) {
        rethrow;
      }
      // The host expires the request if cancellation fails to arrive.
    }
  }

  /// Authenticates both trusted peers and opens the returned invitation.
  static Future<PairingInvitation> _requestTrusted(
    HttpClient client,
    Uri endpoint,
    String viewerId,
    LanTrustedPeer peer,
    _SaveWake? saveWake,
  ) async {
    final hostId = _PairingMessage.validId(peer.id);
    if (viewerId == hostId || !PeerIdentity.isValidKey(peer.key)) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    final key = List<int>.of(peer.key);
    final viewerNonce = _PairingMessage.nonce();
    final startProof = await _PairingCrypto.trustedProof(key, _PairingCrypto.trustedTranscript('start', viewerId, hostId, viewerNonce));
    final start = await _post(client, endpoint, {
      'step': 'trustedStart',
      'deviceId': viewerId,
      'hostId': hostId,
      'viewerNonce': viewerNonce,
      'proof': _PairingMessage.encode(startProof.bytes),
    }).timeout(_ioTimeout);
    final hostNonce = _PairingMessage.validId(start['hostNonce']);
    final expected = await _PairingCrypto.trustedProof(
      key,
      _PairingCrypto.trustedTranscript('challenge', viewerId, hostId, viewerNonce, hostNonce),
    );
    if (!_PairingCrypto.matches(expected.bytes, _PairingMessage.decode(start['proof'], length: 32))) {
      throw const LanPairingException(HttpStatus.forbidden);
    }

    final proof = await _PairingCrypto.trustedProof(
      key,
      _PairingCrypto.trustedTranscript('finish', viewerId, hostId, viewerNonce, hostNonce),
    );
    final result = await _post(client, endpoint, {
      'step': 'trustedFinish',
      if (saveWake != null) 'includeWake': true,
      'deviceId': viewerId,
      'hostId': hostId,
      'viewerNonce': viewerNonce,
      'hostNonce': hostNonce,
      'proof': _PairingMessage.encode(proof.bytes),
    }).timeout(_ioTimeout);
    final transcript = _PairingCrypto.trustedTranscript('invitation', viewerId, hostId, viewerNonce, hostNonce);
    final invitationKey = await _PairingCrypto.trustedInvitationKey(key, transcript);
    try {
      final response = await _PairingCrypto.decryptInvitation(result, invitationKey, transcript, endpoint);
      if (response.wake case final wake?) await saveWake?.call(hostId, wake);
      return response.invitation;
    } finally {
      invitationKey.destroy();
    }
  }

  /// Sends one pairing request and rejects unsuccessful responses.
  static Future<Map<String, Object?>> _post(HttpClient client, Uri endpoint, Map<String, Object> body) async {
    final request = await client.postUrl(endpoint);
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode({'version': _version, ...body}));
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw LanPairingException(response.statusCode);
    }
    return _PairingMessage.readObject(response);
  }

  /// Builds a local endpoint for pairing requests.
  static Uri _pairingEndpoint(String address, int port) {
    if (!LocalIpv4.accepts(address) || port < 1 || port > 65535) {
      throw const FormatException('A local IPv4 host address is required');
    }
    return Uri(scheme: 'http', host: address, port: port, path: LanPairingHost.path);
  }
}
