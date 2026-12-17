part of 'lan_pairing.dart';

/// Authenticates pairing transcripts and protects single-use invitations.
abstract final class _PairingCrypto {
  /// Ephemeral key agreement algorithm.
  static final keyExchange = X25519();

  /// Digest for commitments and transcript binding.
  static final sha256 = Sha256();

  /// Message authentication algorithm.
  static final _hmac = Hmac.sha256();

  /// Key derivation for the initial exchange.
  static final _keyDerivation = Hkdf(hmac: _hmac, outputLength: 100);

  /// Key derivation for reconnections.
  static final _trustedKeyDerivation = Hkdf(hmac: _hmac, outputLength: 32);

  /// Authenticated encryption for invitation payloads.
  static final _cipher = Chacha20.poly1305Aead();

  /// Domain separator for first connections.
  static const _context = 'punk-stream-hopper/lan-pair/v2';

  /// Domain separator for trusted connections.
  static const _trustContext = 'punk-stream-hopper/lan-trust/v2';

  /// Derives a confirmation code and separate keys for the agreed transcript.
  static Future<_FirstKeys> deriveKeys({
    required SimpleKeyPair keyPair,
    required List<int> remoteKey,
    required List<int> viewerKey,
    required List<int> hostKey,
    required String id,
    required _Identity viewer,
    required _Identity host,
    String? manualProof,
    String? viewerPlatform,
    String? hostPlatform,
  }) async {
    final transcript = utf8.encode(
      jsonEncode([
        _context,
        id,
        [viewer.id, viewer.name, _PairingMessage.encode(viewerKey)],
        [host.id, host.name, _PairingMessage.encode(hostKey)],
        if (manualProof != null) ['manual', manualProof],
        if (viewerPlatform != null) ['platform', viewerPlatform, hostPlatform],
      ]),
    );
    final salt = await sha256.hash(transcript);
    final SecretKey shared;
    try {
      shared = await keyExchange.sharedSecretKey(
        keyPair: keyPair,
        remotePublicKey: SimplePublicKey(remoteKey, type: KeyPairType.x25519),
      );
    } on ArgumentError {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    try {
      final bytes = await shared.extractBytes();
      if (bytes.every((byte) => byte == 0)) {
        throw const LanPairingException(HttpStatus.forbidden);
      }
      final derived = await _keyDerivation.deriveKey(secretKey: shared, nonce: salt.bytes, info: utf8.encode(_context));
      try {
        final material = derived.bytes;
        final digits = material.getRange(96, 100).fold(0, (value, byte) => (value << 8) | byte);
        return (
          code: (digits % 1000000).toString().padLeft(6, '0'),
          confirmationKey: SecretKey(material.sublist(0, 32)),
          invitationKey: SecretKey(material.sublist(32, 64)),
          trustKey: material.sublist(64, 96),
          transcript: transcript,
        );
      } finally {
        derived.destroy();
      }
    } finally {
      shared.destroy();
    }
  }

  /// Encodes the viewer identity for a manual invitation proof.
  static String manualDescription(_Identity viewer) => jsonEncode([viewer.id, viewer.name]);

  /// Authenticates the confirmation decision.
  static Future<Mac> firstProof(_FirstKeys keys, {required bool confirm}) =>
      _hmac.calculateMac([confirm ? 1 : 0, ...keys.transcript], secretKey: keys.confirmationKey);

  /// Encodes the identities and challenges for a trusted exchange.
  static List<int> trustedTranscript(String purpose, String viewerId, String hostId, String viewerNonce, [String? hostNonce]) =>
      utf8.encode(jsonEncode([_trustContext, purpose, viewerId, hostId, viewerNonce, hostNonce]));

  /// Authenticates a stage of the trusted exchange.
  static Future<Mac> trustedProof(List<int> key, List<int> transcript) async {
    final secret = SecretKey(List<int>.of(key));
    try {
      return await _hmac.calculateMac(transcript, secretKey: secret);
    } finally {
      secret.destroy();
    }
  }

  /// Derives a session invitation key for the authenticated peers.
  static Future<SecretKey> trustedInvitationKey(List<int> key, List<int> transcript) async {
    final shared = SecretKey(List<int>.of(key));
    try {
      final salt = await sha256.hash(transcript);
      return await _trustedKeyDerivation.deriveKey(secretKey: shared, nonce: salt.bytes, info: utf8.encode(_trustContext));
    } finally {
      shared.destroy();
    }
  }

  /// Seals an invitation for the authenticated viewer.
  static Future<Map<String, Object>> encryptInvitation(
    PairingInvitation invitation,
    SecretKey key,
    List<int> transcript, {
    WakeOnLan? wake,
  }) async {
    // Older viewers expect only the invitation code inside the sealed payload.
    final payload = wake == null ? invitation.code : jsonEncode({'code': invitation.code, 'wake': wake.address});
    final box = await _cipher.encrypt(utf8.encode(payload), secretKey: key, aad: transcript);
    return {
      'ciphertext': _PairingMessage.encode(box.cipherText),
      'nonce': _PairingMessage.encode(box.nonce),
      'mac': _PairingMessage.encode(box.mac.bytes),
    };
  }

  /// Authenticates and opens the received invitation.
  static Future<({PairingInvitation invitation, WakeOnLan? wake})> decryptInvitation(
    Map<String, Object?> message,
    SecretKey key,
    List<int> transcript,
    Uri endpoint,
  ) async {
    final List<int> plaintext;
    try {
      plaintext = await _cipher.decrypt(
        SecretBox(
          _PairingMessage.decode(message['ciphertext']),
          nonce: _PairingMessage.decode(message['nonce'], length: 12),
          mac: Mac(_PairingMessage.decode(message['mac'], length: 16)),
        ),
        secretKey: key,
        aad: transcript,
      );
    } on SecretBoxAuthenticationError {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    var code = utf8.decode(plaintext);
    WakeOnLan? wake;
    if (code.startsWith('{')) {
      if (jsonDecode(code) case {'code': final String value, 'wake': final String address}) {
        code = value;
        wake = WakeOnLan.parse(address);
      }
    }
    final invitation = PairingInvitation.parse(code);
    if (invitation.endpoint.port != endpoint.port) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    // Use the interface on which the viewer discovered the host.
    return (invitation: PairingInvitation.parse(Uri.parse(invitation.code).replace(host: endpoint.host).toString()), wake: wake);
  }

  /// Compares authentication bytes without early exit on differing content.
  static bool matches(List<int> expected, List<int> actual) {
    if (expected.length != actual.length) return false;
    var difference = 0;
    for (var index = 0; index < expected.length; index++) {
      difference |= expected[index] ^ actual[index];
    }
    return difference == 0;
  }
}
