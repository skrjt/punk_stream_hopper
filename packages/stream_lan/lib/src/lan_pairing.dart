import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:stream_core/stream_core.dart';

import 'lan_message.dart';
import 'peer_identity.dart';
import 'wake_on_lan.dart';

part 'lan_pairing_client.dart';
part 'pairing_crypto.dart';

/// Request for explicit host approval.
typedef LanPairingRequest = PairingRequest;

/// Shared pairing key indexed by device identity.
typedef LanTrustedPeer = ({String id, String name, String? platform, List<int> key});

/// Local pairing and authenticated reconnection.
final class LanPairingHost {
  LanPairingHost({
    this._wakeTarget,
    required PairingInvitation Function(String viewerId) invitation,
    PairingInvitation Function()? manualInvitation,
    required bool Function() isAvailable,
    required String deviceId,
    required String deviceName,
    required LanTrustedPeer? Function(String id) findTrusted,
    required Future<void> Function(LanTrustedPeer) saveTrusted,
    required Future<bool> Function(LanPairingRequest) approve,
  }) : _invitation = invitation,
       _manualInvitation = manualInvitation,
       _isAvailable = isAvailable,
       _identity = (id: _PairingMessage.validId(deviceId), name: _PairingMessage.validName(deviceName)),
       _findTrusted = findTrusted,
       _saveTrusted = saveTrusted,
       _approve = approve;

  /// Optional host adapter, sent only to authenticated viewers.
  final WakeOnLan? _wakeTarget;

  /// HTTP path for pairing requests.
  static const path = '/pair';

  /// Current invitation for an approved viewer.
  final PairingInvitation Function(String viewerId) _invitation;

  /// Optional invitation required for manual pairing.
  final PairingInvitation Function()? _manualInvitation;

  /// Whether the host can accept a new connection.
  final bool Function() _isAvailable;

  /// Device identity presented by the host.
  final _Identity _identity;

  /// Looks up an existing trust record by device identifier.
  final LanTrustedPeer? Function(String id) _findTrusted;

  /// Persists trust after a successful exchange.
  final Future<void> Function(LanTrustedPeer) _saveTrusted;

  /// Asks for approval of a first connection.
  final Future<bool> Function(LanPairingRequest) _approve;

  /// Monotonic time for challenge expiry.
  final _clock = Stopwatch()..start();

  /// Recent viewer challenges retained to prevent replay.
  final _seenTrustedNonces = <(String, String), Duration>{};

  /// First connection awaiting confirmation.
  _PairingAttempt? _pending;

  /// Outstanding challenge for a trusted viewer.
  _TrustedAttempt? _pendingTrusted;

  /// Whether the host has stopped accepting requests.
  var _closed = false;

  /// Number of requests being processed.
  var _requests = 0;

  /// Returns the current trusted challenge and discards expired state.
  _TrustedAttempt? get _activeTrusted {
    if (_pendingTrusted case final pending? when _clock.elapsed >= pending.expires) {
      _pendingTrusted = null;
    }
    return _pendingTrusted;
  }

  /// Handles both pairing stages on the invitation port.
  Future<void> handle(HttpRequest request) async {
    final response = request.response;
    response.persistentConnection = false;
    if (_requests >= 4) {
      await LanMessage.abort(response);
      return;
    }
    _requests++;
    try {
      if (request.method != 'POST' || request.uri.path != path || request.uri.hasQuery) {
        throw const LanPairingException(HttpStatus.notFound);
      }
      _requireAvailable();
      if (request.contentLength > _maxBody) {
        throw const LanPairingException(HttpStatus.requestEntityTooLarge);
      }
      final address = request.connectionInfo?.remoteAddress.address;
      final body = await _PairingMessage.readObject(request);
      if (body['version'] != _version) {
        throw const FormatException('Unknown LAN pairing version');
      }
      final result = switch (body['step']) {
        'start' => await _start(body),
        'finish' => await _finish(body, address, confirm: true),
        'cancel' => await _finish(body, address, confirm: false),
        'trustedStart' => await _trustedStart(body),
        'trustedFinish' => await _trustedFinish(body),
        _ => throw const FormatException('Unknown LAN pairing phase'),
      };
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode(result));
    } on LanPairingException catch (error) {
      response.statusCode = error.status;
    } on FormatException {
      response.statusCode = HttpStatus.badRequest;
    } on TimeoutException {
      response.statusCode = HttpStatus.requestTimeout;
    } on IOException {
      return;
    } catch (_) {
      response.statusCode = HttpStatus.serviceUnavailable;
    } finally {
      _requests--;
      try {
        await response.close();
      } on Object catch (error) {
        if (error is! IOException && error is! StateError) rethrow;
      }
    }
  }

  /// Cancels pending approval and releases the ephemeral host key.
  Future<void> close() async {
    _closed = true;
    if (_pending case final attempt?) _release(attempt);
    _pendingTrusted = null;
    _seenTrustedNonces.clear();
  }

  /// Issues a challenge for the viewer commitment.
  Future<Map<String, Object>> _start(Map<String, Object?> body) async {
    _requireIdle();
    final viewer = (id: _PairingMessage.validId(body['deviceId']), name: _PairingMessage.validName(body['name']));
    if (viewer.id == _identity.id) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    final platform = PeerIdentity.platform(body['platform']);
    if (body.containsKey('platform') && platform == null) throw const FormatException('Unknown viewer platform');
    final commitment = _PairingMessage.decode(body['commitment'], length: 32);
    String? manualProof;
    if (body.containsKey('manualProof')) {
      final value = body['manualProof'];
      if (value is! String) {
        throw const FormatException('Invalid invitation proof');
      }
      manualProof = value;
      _requireManualProof(manualProof, commitment, viewer);
    }
    final keyPair = await _PairingCrypto.keyExchange.newKeyPair();
    try {
      final publicKey = await keyPair.extractPublicKey();
      _requireIdle();
      final id = _PairingMessage.nonce();
      final attempt = _PairingAttempt(id, viewer, platform, commitment, manualProof, keyPair, publicKey);
      _pending = attempt;
      attempt.expire = Timer(_commitTimeout, () => _release(attempt));
      return {
        'id': id,
        if (platform != null) 'hostPlatform': _localPlatform,
        'deviceId': _identity.id,
        'name': _identity.name,
        'publicKey': _PairingMessage.encode(publicKey.bytes),
      };
    } catch (_) {
      keyPair.destroy();
      rethrow;
    }
  }

  /// Checks the commitment and confirmation before requesting approval.
  Future<Map<String, Object>> _finish(Map<String, Object?> body, String? address, {required bool confirm}) async {
    final attempt = _pending;
    if (attempt == null || body['id'] != attempt.id || address == null) {
      throw const LanPairingException(HttpStatus.conflict);
    }
    final viewerKey = _PairingMessage.decode(body['publicKey'], length: 32);
    final proof = _PairingMessage.decode(body['proof'], length: 32);
    if (attempt.finishing) {
      // The separate cancellation request must prove possession of this attempt's key.
      if (confirm) throw const LanPairingException(HttpStatus.conflict);
      // A withdrawal can arrive while the finish proof is still being verified.
      await attempt.proofChecked.future;
      if (identical(attempt, _pending) && attempt.cancelProof != null && _PairingCrypto.matches(attempt.cancelProof!, proof)) {
        _release(attempt);
        return {};
      }
      throw const LanPairingException(HttpStatus.conflict);
    }
    attempt.finishing = true;
    try {
      final commitment = await _PairingCrypto.sha256.hash(viewerKey);
      if (!_PairingCrypto.matches(attempt.commitment, commitment.bytes)) {
        throw const LanPairingException(HttpStatus.forbidden);
      }
      final keys = await _PairingCrypto.deriveKeys(
        keyPair: attempt.keyPair,
        remoteKey: viewerKey,
        viewerKey: viewerKey,
        hostKey: attempt.publicKey.bytes,
        id: attempt.id,
        viewer: attempt.viewer,
        host: _identity,
        manualProof: attempt.manualProof,
        viewerPlatform: attempt.platform,
        hostPlatform: attempt.platform == null ? null : _localPlatform,
      );
      try {
        final expected = await _PairingCrypto.firstProof(keys, confirm: confirm);
        if (!_PairingCrypto.matches(expected.bytes, proof)) {
          throw const LanPairingException(HttpStatus.forbidden);
        }
        _requirePending(attempt);
        if (!confirm) return {};
        attempt.cancelProof = (await _PairingCrypto.firstProof(keys, confirm: false)).bytes;
        _requirePending(attempt);
        attempt.proofChecked.complete();
        attempt.expire.cancel();
        attempt.expire = Timer(_approvalTimeout, () => _release(attempt));
        final approved = await Future.any([
          _approve((name: attempt.viewer.name, platform: attempt.platform, address: address, ended: attempt.ended.future)),
          attempt.ended.future.then((_) => false),
        ]);
        _requirePending(attempt);
        if (!approved) throw const LanPairingException(HttpStatus.forbidden);
        final invitation = await _PairingCrypto.encryptInvitation(
          _invitation(attempt.viewer.id),
          keys.invitationKey,
          keys.transcript,
          wake: body['includeWake'] == true ? _wakeTarget : null,
        );
        _requirePending(attempt);
        attempt.cancelProof = null;
        await _saveTrusted((id: attempt.viewer.id, name: attempt.viewer.name, platform: attempt.platform, key: keys.trustKey));
        _requirePending(attempt);
        return invitation;
      } finally {
        keys.invitationKey.destroy();
        keys.confirmationKey.destroy();
      }
    } finally {
      attempt.finishing = false;
      _release(attempt);
    }
  }

  /// Checks the proof binding a manual invitation to this viewer.
  void _requireManualProof(String proof, List<int> commitment, _Identity viewer) {
    if (_manualInvitation?.call().verifies(
          signature: proof,
          role: 'pair',
          nonce: _PairingMessage.encode(commitment),
          description: _PairingCrypto.manualDescription(viewer),
        ) !=
        true) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
  }

  /// Verifies a known viewer and issues a fresh challenge.
  Future<Map<String, Object>> _trustedStart(Map<String, Object?> body) async {
    _requireIdle();
    final viewerId = _PairingMessage.validId(body['deviceId']);
    if (body['hostId'] != _identity.id) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    final viewerNonce = _PairingMessage.validId(body['viewerNonce']);
    final proof = _PairingMessage.decode(body['proof'], length: 32);
    final peer = _trustedPeer(viewerId);
    final expected = await _PairingCrypto.trustedProof(
      peer.key,
      _PairingCrypto.trustedTranscript('start', viewerId, _identity.id, viewerNonce),
    );
    if (!_PairingCrypto.matches(expected.bytes, proof)) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    _requireIdle();
    _requireUnchangedTrust(peer);

    final now = _clock.elapsed;
    _seenTrustedNonces.removeWhere((_, expires) => now >= expires);
    final replayKey = (viewerId, viewerNonce);
    if (_seenTrustedNonces.containsKey(replayKey)) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    if (_seenTrustedNonces.length >= 128) {
      _seenTrustedNonces.remove(_seenTrustedNonces.keys.first);
    }
    _seenTrustedNonces[replayKey] = now + _approvalTimeout;
    final hostNonce = _PairingMessage.nonce();
    final attempt = (viewerId: viewerId, viewerNonce: viewerNonce, hostNonce: hostNonce, expires: now + _trustedTimeout);
    _pendingTrusted = attempt;
    final hostProof = await _PairingCrypto.trustedProof(
      peer.key,
      _PairingCrypto.trustedTranscript('challenge', viewerId, _identity.id, viewerNonce, hostNonce),
    );
    _requireAvailable();
    return {'hostNonce': hostNonce, 'proof': _PairingMessage.encode(hostProof.bytes)};
  }

  /// Verifies the viewer response and returns the protected invitation.
  Future<Map<String, Object>> _trustedFinish(Map<String, Object?> body) async {
    final attempt = _activeTrusted;
    if (attempt == null ||
        body['deviceId'] != attempt.viewerId ||
        body['hostId'] != _identity.id ||
        body['viewerNonce'] != attempt.viewerNonce ||
        body['hostNonce'] != attempt.hostNonce) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    final peer = _trustedPeer(attempt.viewerId);
    final proof = _PairingMessage.decode(body['proof'], length: 32);
    final expected = await _PairingCrypto.trustedProof(
      peer.key,
      _PairingCrypto.trustedTranscript('finish', attempt.viewerId, _identity.id, attempt.viewerNonce, attempt.hostNonce),
    );
    _requireAvailable();
    if (!_PairingCrypto.matches(expected.bytes, proof) || _activeTrusted != attempt) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    _requireUnchangedTrust(peer);
    _pendingTrusted = null;

    final transcript = _PairingCrypto.trustedTranscript(
      'invitation',
      attempt.viewerId,
      _identity.id,
      attempt.viewerNonce,
      attempt.hostNonce,
    );
    final invitationKey = await _PairingCrypto.trustedInvitationKey(peer.key, transcript);
    try {
      _requireAvailable();
      final invitation = await _PairingCrypto.encryptInvitation(
        _invitation(attempt.viewerId),
        invitationKey,
        transcript,
        wake: body['includeWake'] == true ? _wakeTarget : null,
      );
      _requireAvailable();
      _requireUnchangedTrust(peer);
      return invitation;
    } finally {
      invitationKey.destroy();
    }
  }

  /// Requires an existing trust record for the device.
  LanTrustedPeer _trustedPeer(String id) {
    final peer = _findTrusted(id);
    if (peer == null || peer.id != id || !PeerIdentity.isValidKey(peer.key)) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    return (id: peer.id, name: peer.name, platform: peer.platform, key: List.unmodifiable(peer.key));
  }

  /// Rejects a trust record that changed during the exchange.
  void _requireUnchangedTrust(LanTrustedPeer peer) {
    if (!_PairingCrypto.matches(peer.key, _trustedPeer(peer.id).key)) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
  }

  /// Rejects requests when the host cannot accept connections.
  void _requireAvailable() {
    if (_closed || !_isAvailable()) {
      throw const LanPairingException(HttpStatus.serviceUnavailable);
    }
  }

  /// Rejects overlapping pairing attempts.
  void _requireIdle() {
    _requireAvailable();
    if (_pending != null || _activeTrusted != null) {
      throw const LanPairingException(HttpStatus.conflict);
    }
  }

  /// Requires the active challenge to match the supplied identifier.
  void _requirePending(_PairingAttempt attempt) {
    _requireAvailable();
    if (!identical(_pending, attempt)) {
      throw const LanPairingException(HttpStatus.requestTimeout);
    }
    if (attempt.manualProof case final proof?) {
      _requireManualProof(proof, attempt.commitment, attempt.viewer);
    }
  }

  /// Ends the attempt and cancels its expiry timer.
  void _release(_PairingAttempt attempt) {
    if (identical(_pending, attempt)) _pending = null;
    attempt.expire.cancel();
    if (!attempt.proofChecked.isCompleted) attempt.proofChecked.complete();
    if (!attempt.ended.isCompleted) attempt.ended.complete();
    if (!attempt.finishing) attempt.keyPair.destroy();
  }
}

/// Rejection or expiration of a local pairing request.
final class LanPairingException implements Exception {
  const LanPairingException(this.status, {this.savedPairingRejected = false}) : cancelledByViewer = false;

  /// The viewer dismissed the code prompt before requesting host approval.
  const LanPairingException.cancelledByViewer() : status = HttpStatus.forbidden, cancelledByViewer = true, savedPairingRejected = false;

  /// A saved key failed authentication. Never retry as a new peer automatically.
  final bool savedPairingRejected;

  /// Distinguishes local cancellation from a denial by the host.
  final bool cancelledByViewer;

  /// HTTP status associated with the rejected request.
  final int status;

  @override
  String toString() => switch (status) {
    HttpStatus.notFound => 'This host accepts invitations',
    HttpStatus.conflict => 'The host has an active request or session',
    HttpStatus.forbidden => 'Connection request declined',
    HttpStatus.requestTimeout => 'Connection approval timed out',
    HttpStatus.serviceUnavailable => 'Host is not accepting connections',
    _ => 'Could not send connection request ($status)',
  };
}

/// Host state for a single first connection.
final class _PairingAttempt {
  _PairingAttempt(this.id, this.viewer, this.platform, this.commitment, this.manualProof, this.keyPair, this.publicKey);

  /// Unique identifier for this challenge.
  final String id;

  /// Identity requesting access.
  final _Identity viewer;

  /// Optional platform bound to the pairing transcript.
  final String? platform;

  /// Authenticated cancellation accepted only while approval is pending.
  List<int>? cancelProof;

  /// Unblocks a concurrent cancellation once verification succeeds or fails.
  final proofChecked = Completer<void>();

  /// Digest binding the viewer to its initial key.
  final List<int> commitment;

  /// Optional proof for a manually entered invitation.
  final String? manualProof;

  /// Ephemeral host key pair.
  final SimpleKeyPair keyPair;

  /// Public key shared with the viewer.
  final SimplePublicKey publicKey;

  /// Completion signal for cancellation or expiry.
  final ended = Completer<void>();

  /// Deadline for the current stage.
  late Timer expire;

  /// Whether a confirmation is already being checked.
  var finishing = false;
}

/// Device identity disclosed during pairing.
typedef _Identity = ({String id, String name});

/// Time-limited challenge binding a trusted viewer to both nonces.
typedef _TrustedAttempt = ({String viewerId, String viewerNonce, String hostNonce, Duration expires});

/// Keys and confirmation code bound to the initial exchange.
typedef _FirstKeys = ({String code, SecretKey invitationKey, SecretKey confirmationKey, List<int> trustKey, List<int> transcript});

final _localPlatform = PeerIdentity.platform(Platform.operatingSystem) ?? 'other';

/// Supported pairing protocol version.
const _version = 2;

/// Maximum pairing message size in bytes.
const _maxBody = 2048;

/// Deadline for a network operation.
const _ioTimeout = Duration(seconds: 5);

/// Time allowed to open a commitment.
const _commitTimeout = Duration(seconds: 60);

/// Time allowed for user approval.
const _approvalTimeout = Duration(seconds: 60);

/// Lifetime of a trusted challenge.
const _trustedTimeout = Duration(seconds: 15);

/// Encodes and validates pairing messages and their binary fields.
abstract final class _PairingMessage {
  /// Entropy for fresh pairing nonces.
  static final _random = Random.secure();

  /// Encoding for binary pairing data.
  static final _base64 = RegExp(r'^[A-Za-z0-9_-]+$');

  /// Reads a size-limited pairing object.
  static Future<Map<String, Object?>> readObject(Stream<List<int>> stream) async {
    const message = LanMessage(
      maxBytes: _maxBody,
      timeout: _ioTimeout,
      timeoutMessage: 'LAN pairing',
      tooLarge: LanPairingException(HttpStatus.requestEntityTooLarge),
    );
    final decoded = await message.readJson(stream);
    if (decoded is Map<String, Object?>) return decoded;
    throw const FormatException('Invalid LAN pairing parameters');
  }

  /// Validates the device display name.
  static String validName(Object? value) {
    if (value is! String || !PeerIdentity.isValidName(value)) {
      throw const FormatException('Invalid device name');
    }
    return value;
  }

  /// Validates and normalizes a 128-bit identifier.
  static String validId(Object? value) => encode(decode(value, length: 16));

  /// Generates a fresh 128-bit challenge.
  static String nonce() => encode(List.generate(16, (_) => _random.nextInt(256)));

  /// Encodes binary data as unpadded URL-safe text.
  static String encode(List<int> bytes) => base64UrlEncode(bytes).replaceAll('=', '');

  /// Decodes binary data and enforces the expected length.
  static List<int> decode(Object? value, {int? length}) {
    if (value is String && _base64.hasMatch(value)) {
      final decoded = base64Url.decode(base64Url.normalize(value));
      if (decoded.isNotEmpty && (length == null || decoded.length == length) && encode(decoded) == value) {
        return decoded;
      }
    }
    throw const FormatException('Invalid LAN pairing data');
  }
}
