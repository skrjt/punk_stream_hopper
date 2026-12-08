import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:stream_core/stream_core.dart';

/// Запрос, который хост подтверждает после сравнения кода со зрителем.
typedef LanPairingRequest = ({String name, String code});

/// Доверие к конкретной установке приложения.
typedef LanTrustedPeer = ({String id, String name, List<int> key});

/// Локальное сопряжение и аутентифицированный повторный вход.
final class LanPairingHost {
  LanPairingHost({
    required PairingInvitation Function() invitation,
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
       _identity = (id: _validId(deviceId), name: _validName(deviceName)),
       _findTrusted = findTrusted,
       _saveTrusted = saveTrusted,
       _approve = approve;

  static const path = '/pair';

  final PairingInvitation Function() _invitation;
  final PairingInvitation Function()? _manualInvitation;
  final bool Function() _isAvailable;
  final _Identity _identity;
  final LanTrustedPeer? Function(String id) _findTrusted;
  final Future<void> Function(LanTrustedPeer) _saveTrusted;
  final Future<bool> Function(LanPairingRequest) _approve;
  final _clock = Stopwatch()..start();
  final _seenTrustedNonces = <(String, String), Duration>{};
  _PairingAttempt? _pending;
  _TrustedAttempt? _pendingTrusted;
  var _closed = false;
  var _requests = 0;

  /// Обрабатывает обе стадии сопряжения на том же порту, что и приглашения.
  Future<void> handle(HttpRequest request) async {
    final response = request.response;
    response.persistentConnection = false;
    if (_requests >= 4) {
      try {
        final socket = await response.detachSocket(writeHeaders: false);
        socket.destroy();
      } on Object catch (error) {
        if (error is! IOException && error is! StateError) rethrow;
      }
      return;
    }
    _requests++;
    try {
      if (request.method != 'POST' ||
          request.uri.path != path ||
          request.uri.hasQuery) {
        throw const LanPairingException(HttpStatus.notFound);
      }
      _requireAvailable();
      if (request.contentLength > _maxBody) {
        throw const LanPairingException(HttpStatus.requestEntityTooLarge);
      }
      final body = await _readObject(request);
      if (body['version'] != _version) {
        throw const FormatException('Неизвестная версия LAN-сопряжения');
      }
      final result = switch (body['step']) {
        'start' => await _start(body),
        'finish' => await _finish(body, confirm: true),
        'cancel' => await _finish(body, confirm: false),
        'trustedStart' => await _trustedStart(body),
        'trustedFinish' => await _trustedFinish(body),
        _ => throw const FormatException('Неизвестная стадия LAN-сопряжения'),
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

  /// Отменяет текущий запрос и освобождает временный ключ хоста.
  Future<void> close() async {
    _closed = true;
    if (_pending case final attempt?) _release(attempt);
    _pendingTrusted = null;
    _seenTrustedNonces.clear();
  }

  Future<Map<String, Object>> _start(Map<String, Object?> body) async {
    _requireIdle();
    final viewer = (
      id: _validId(body['deviceId']),
      name: _validName(body['name']),
    );
    if (viewer.id == _identity.id) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    final commitment = _decode(body['commitment'], length: 32);
    String? manualProof;
    if (body.containsKey('manualProof')) {
      final value = body['manualProof'];
      if (value is! String) {
        throw const FormatException('Некорректное доказательство приглашения');
      }
      manualProof = value;
      _requireManualProof(manualProof, commitment, viewer);
    }
    final keyPair = await _keyExchange.newKeyPair();
    try {
      final publicKey = await keyPair.extractPublicKey();
      _requireIdle();
      final id = _nonce();
      final attempt = _PairingAttempt(
        id,
        viewer,
        commitment,
        manualProof,
        keyPair,
        publicKey,
      );
      _pending = attempt;
      attempt.expire = Timer(_commitTimeout, () => _release(attempt));
      return {
        'id': id,
        'deviceId': _identity.id,
        'name': _identity.name,
        'publicKey': _encode(publicKey.bytes),
      };
    } catch (_) {
      keyPair.destroy();
      rethrow;
    }
  }

  Future<Map<String, Object>> _finish(
    Map<String, Object?> body, {
    required bool confirm,
  }) async {
    final attempt = _pending;
    if (attempt == null || body['id'] != attempt.id || attempt.finishing) {
      throw const LanPairingException(HttpStatus.conflict);
    }
    final viewerKey = _decode(body['publicKey'], length: 32);
    final proof = _decode(body['proof'], length: 32);
    attempt.finishing = true;
    try {
      final commitment = await _hash.hash(viewerKey);
      if (!_matches(attempt.commitment, commitment.bytes)) {
        throw const LanPairingException(HttpStatus.forbidden);
      }
      final keys = await _deriveKeys(
        keyPair: attempt.keyPair,
        remoteKey: viewerKey,
        viewerKey: viewerKey,
        hostKey: attempt.publicKey.bytes,
        id: attempt.id,
        viewer: attempt.viewer,
        host: _identity,
        manualProof: attempt.manualProof,
      );
      try {
        final expected = await _firstProof(keys, confirm: confirm);
        if (!_matches(expected.bytes, proof)) {
          throw const LanPairingException(HttpStatus.forbidden);
        }
        _requirePending(attempt);
        if (!confirm) return {};
        attempt.expire.cancel();
        attempt.expire = Timer(_approvalTimeout, () => _release(attempt));
        final approved = await Future.any([
          _approve((name: attempt.viewer.name, code: keys.code)),
          attempt.ended.future.then((_) => false),
        ]);
        _requirePending(attempt);
        if (!approved) throw const LanPairingException(HttpStatus.forbidden);
        final invitation = await _encryptInvitation(
          _invitation(),
          keys.invitationKey,
          keys.transcript,
        );
        _requirePending(attempt);
        await _saveTrusted((
          id: attempt.viewer.id,
          name: attempt.viewer.name,
          key: keys.trustKey,
        ));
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

  void _requireManualProof(
    String proof,
    List<int> commitment,
    _Identity viewer,
  ) {
    if (_manualInvitation?.call().verifies(
          signature: proof,
          role: 'pair',
          nonce: _encode(commitment),
          description: _manualDescription(viewer),
        ) !=
        true) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
  }

  Future<Map<String, Object>> _trustedStart(Map<String, Object?> body) async {
    _requireIdle();
    final viewerId = _validId(body['deviceId']);
    if (body['hostId'] != _identity.id) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    final viewerNonce = _validId(body['viewerNonce']);
    final proof = _decode(body['proof'], length: 32);
    final peer = _trustedPeer(viewerId);
    final expected = await _trustedProof(
      peer.key,
      _trustedTranscript('start', viewerId, _identity.id, viewerNonce),
    );
    if (!_matches(expected.bytes, proof)) {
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
    final hostNonce = _nonce();
    final attempt = (
      viewerId: viewerId,
      viewerNonce: viewerNonce,
      hostNonce: hostNonce,
      expires: now + _trustedTimeout,
    );
    _pendingTrusted = attempt;
    final hostProof = await _trustedProof(
      peer.key,
      _trustedTranscript(
        'challenge',
        viewerId,
        _identity.id,
        viewerNonce,
        hostNonce,
      ),
    );
    _requireAvailable();
    return {'hostNonce': hostNonce, 'proof': _encode(hostProof.bytes)};
  }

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
    final proof = _decode(body['proof'], length: 32);
    final expected = await _trustedProof(
      peer.key,
      _trustedTranscript(
        'finish',
        attempt.viewerId,
        _identity.id,
        attempt.viewerNonce,
        attempt.hostNonce,
      ),
    );
    _requireAvailable();
    if (!_matches(expected.bytes, proof) || _activeTrusted != attempt) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    _requireUnchangedTrust(peer);
    _pendingTrusted = null;

    final transcript = _trustedTranscript(
      'invitation',
      attempt.viewerId,
      _identity.id,
      attempt.viewerNonce,
      attempt.hostNonce,
    );
    final invitationKey = await _trustedInvitationKey(peer.key, transcript);
    try {
      _requireAvailable();
      final invitation = await _encryptInvitation(
        _invitation(),
        invitationKey,
        transcript,
      );
      _requireAvailable();
      _requireUnchangedTrust(peer);
      return invitation;
    } finally {
      invitationKey.destroy();
    }
  }

  _TrustedAttempt? get _activeTrusted {
    if (_pendingTrusted case final pending?
        when _clock.elapsed >= pending.expires) {
      _pendingTrusted = null;
    }
    return _pendingTrusted;
  }

  LanTrustedPeer _trustedPeer(String id) {
    final peer = _findTrusted(id);
    if (peer == null || peer.id != id || !_validTrustKey(peer.key)) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    return (id: peer.id, name: peer.name, key: List.unmodifiable(peer.key));
  }

  void _requireUnchangedTrust(LanTrustedPeer peer) {
    if (!_matches(peer.key, _trustedPeer(peer.id).key)) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
  }

  void _requireAvailable() {
    if (_closed || !_isAvailable()) {
      throw const LanPairingException(HttpStatus.serviceUnavailable);
    }
  }

  void _requireIdle() {
    _requireAvailable();
    if (_pending != null || _activeTrusted != null) {
      throw const LanPairingException(HttpStatus.conflict);
    }
  }

  void _requirePending(_PairingAttempt attempt) {
    _requireAvailable();
    if (!identical(_pending, attempt)) {
      throw const LanPairingException(HttpStatus.requestTimeout);
    }
    if (attempt.manualProof case final proof?) {
      _requireManualProof(proof, attempt.commitment, attempt.viewer);
    }
  }

  void _release(_PairingAttempt attempt) {
    if (identical(_pending, attempt)) _pending = null;
    attempt.expire.cancel();
    if (!attempt.ended.isCompleted) attempt.ended.complete();
    if (!attempt.finishing) attempt.keyPair.destroy();
  }
}

/// Получает одноразовое приглашение после сверки кода или по сохранённому доверию.
Future<PairingInvitation> requestLanPairing({
  required String address,
  required int port,
  required String name,
  required String deviceId,
  required Future<bool> Function(String code) confirm,
  LanTrustedPeer? trustedPeer,
  PairingInvitation? manualInvitation,
  required Future<void> Function(LanTrustedPeer) saveTrusted,
}) async {
  final endpoint = _pairingEndpoint(address, port);
  if (manualInvitation != null &&
      (manualInvitation.endpoint.host != endpoint.host ||
          manualInvitation.endpoint.port != endpoint.port)) {
    throw const FormatException('Приглашение указывает другой адрес или порт');
  }
  final viewer = (id: _validId(deviceId), name: _validName(name));
  final client = HttpClient()..connectionTimeout = _ioTimeout;
  client.findProxy = (_) => 'DIRECT';
  try {
    if (trustedPeer != null) {
      return await _requestTrusted(client, endpoint, viewer.id, trustedPeer);
    }
    return await _requestFirst(
      client,
      endpoint,
      viewer,
      confirm,
      saveTrusted,
      manualInvitation,
    );
  } finally {
    client.close(force: true);
  }
}

Future<PairingInvitation> _requestFirst(
  HttpClient client,
  Uri endpoint,
  _Identity viewer,
  Future<bool> Function(String code) confirm,
  Future<void> Function(LanTrustedPeer) saveTrusted,
  PairingInvitation? manualInvitation,
) async {
  final keyPair = await _keyExchange.newKeyPair();
  try {
    final viewerKey = (await keyPair.extractPublicKey()).bytes;
    final commitment = _encode((await _hash.hash(viewerKey)).bytes);
    final manualProof = manualInvitation?.sign(
      role: 'pair',
      nonce: commitment,
      description: _manualDescription(viewer),
    );
    final start = await _post(client, endpoint, {
      'step': 'start',
      'deviceId': viewer.id,
      'name': viewer.name,
      'commitment': commitment,
      if (manualProof != null) 'manualProof': manualProof,
    }).timeout(_ioTimeout);
    final id = _validId(start['id']);
    final host = (
      id: _validId(start['deviceId']),
      name: _validName(start['name']),
    );
    if (host.id == viewer.id) {
      throw const LanPairingException(HttpStatus.forbidden);
    }
    final hostKey = _decode(start['publicKey'], length: 32);
    final keys = await _deriveKeys(
      keyPair: keyPair,
      remoteKey: hostKey,
      viewerKey: viewerKey,
      hostKey: hostKey,
      id: id,
      viewer: viewer,
      host: host,
      manualProof: manualProof,
    );
    try {
      final confirmed = await confirm(keys.code)
          .timeout(_commitTimeout - _ioTimeout, onTimeout: () => false);
      final proof = await _firstProof(keys, confirm: confirmed);
      final request = {
        'step': confirmed ? 'finish' : 'cancel',
        'id': id,
        'publicKey': _encode(viewerKey),
        'proof': _encode(proof.bytes),
      };
      if (!confirmed) {
        await _cancelFirst(client, endpoint, request);
        throw const LanPairingException(HttpStatus.forbidden);
      }
      final finish = await _post(
        client,
        endpoint,
        request,
      ).timeout(_approvalTimeout + _ioTimeout);
      final invitation = await _decryptInvitation(
        finish,
        keys.invitationKey,
        keys.transcript,
        endpoint,
      );
      await saveTrusted((id: host.id, name: host.name, key: keys.trustKey));
      return invitation;
    } finally {
      keys.invitationKey.destroy();
      keys.confirmationKey.destroy();
    }
  } finally {
    keyPair.destroy();
  }
}

Future<void> _cancelFirst(
  HttpClient client,
  Uri endpoint,
  Map<String, Object> request,
) async {
  try {
    await _post(client, endpoint, request).timeout(_ioTimeout);
  } on Object catch (error) {
    if (error is! LanPairingException &&
        error is! TimeoutException &&
        error is! IOException &&
        error is! FormatException) {
      rethrow;
    }
    // Запрос завершится на хосте по таймеру, если отмена не дошла.
  }
}

Future<PairingInvitation> _requestTrusted(
  HttpClient client,
  Uri endpoint,
  String viewerId,
  LanTrustedPeer peer,
) async {
  final hostId = _validId(peer.id);
  if (viewerId == hostId || !_validTrustKey(peer.key)) {
    throw const LanPairingException(HttpStatus.forbidden);
  }
  final key = List<int>.of(peer.key);
  final viewerNonce = _nonce();
  final startProof = await _trustedProof(
    key,
    _trustedTranscript('start', viewerId, hostId, viewerNonce),
  );
  final start = await _post(client, endpoint, {
    'step': 'trustedStart',
    'deviceId': viewerId,
    'hostId': hostId,
    'viewerNonce': viewerNonce,
    'proof': _encode(startProof.bytes),
  }).timeout(_ioTimeout);
  final hostNonce = _validId(start['hostNonce']);
  final expected = await _trustedProof(
    key,
    _trustedTranscript('challenge', viewerId, hostId, viewerNonce, hostNonce),
  );
  if (!_matches(expected.bytes, _decode(start['proof'], length: 32))) {
    throw const LanPairingException(HttpStatus.forbidden);
  }

  final proof = await _trustedProof(
    key,
    _trustedTranscript('finish', viewerId, hostId, viewerNonce, hostNonce),
  );
  final result = await _post(client, endpoint, {
    'step': 'trustedFinish',
    'deviceId': viewerId,
    'hostId': hostId,
    'viewerNonce': viewerNonce,
    'hostNonce': hostNonce,
    'proof': _encode(proof.bytes),
  }).timeout(_ioTimeout);
  final transcript = _trustedTranscript(
    'invitation',
    viewerId,
    hostId,
    viewerNonce,
    hostNonce,
  );
  final invitationKey = await _trustedInvitationKey(key, transcript);
  try {
    return await _decryptInvitation(
      result,
      invitationKey,
      transcript,
      endpoint,
    );
  } finally {
    invitationKey.destroy();
  }
}

/// Отказ или окончание локального запроса.
final class LanPairingException implements Exception {
  const LanPairingException(this.status);

  final int status;

  @override
  String toString() => switch (status) {
    HttpStatus.notFound => 'Этот хост принимает подключение по приглашению',
    HttpStatus.conflict => 'У хоста уже есть активный запрос или сеанс',
    HttpStatus.forbidden => 'Запрос подключения отклонён',
    HttpStatus.requestTimeout => 'Время подтверждения подключения истекло',
    HttpStatus.serviceUnavailable => 'Хост сейчас не принимает подключения',
    _ => 'Не удалось отправить запрос подключения ($status)',
  };
}

final class _PairingAttempt {
  _PairingAttempt(
    this.id,
    this.viewer,
    this.commitment,
    this.manualProof,
    this.keyPair,
    this.publicKey,
  );

  final String id;
  final _Identity viewer;
  final List<int> commitment;
  final String? manualProof;
  final SimpleKeyPair keyPair;
  final SimplePublicKey publicKey;
  final ended = Completer<void>();
  late Timer expire;
  var finishing = false;
}

typedef _Identity = ({String id, String name});
typedef _TrustedAttempt = ({
  String viewerId,
  String viewerNonce,
  String hostNonce,
  Duration expires,
});
typedef _FirstKeys = ({
  String code,
  SecretKey invitationKey,
  SecretKey confirmationKey,
  List<int> trustKey,
  List<int> transcript,
});

const _version = 2;
const _maxBody = 2048;
const _ioTimeout = Duration(seconds: 5);
const _commitTimeout = Duration(seconds: 60);
const _approvalTimeout = Duration(seconds: 60);
const _trustedTimeout = Duration(seconds: 15);
final _random = Random.secure();
final _keyExchange = X25519();
final _hash = Sha256();
final _hmac = Hmac.sha256();
final _keyDerivation = Hkdf(hmac: _hmac, outputLength: 100);
final _trustedKeyDerivation = Hkdf(hmac: _hmac, outputLength: 32);
final _cipher = Chacha20.poly1305Aead();
final _base64 = RegExp(r'^[A-Za-z0-9_-]+$');
final _controlCharacters = RegExp(
  r'[\x00-\x1f\x7f-\x9f\u2028\u2029\u202a-\u202e\u2066-\u2069]',
);
const _context = 'punk-stream-hopper/lan-pair/v2';
const _trustContext = 'punk-stream-hopper/lan-trust/v2';

Future<_FirstKeys> _deriveKeys({
  required SimpleKeyPair keyPair,
  required List<int> remoteKey,
  required List<int> viewerKey,
  required List<int> hostKey,
  required String id,
  required _Identity viewer,
  required _Identity host,
  String? manualProof,
}) async {
  final transcript = utf8.encode(
    jsonEncode([
      _context,
      id,
      [viewer.id, viewer.name, _encode(viewerKey)],
      [host.id, host.name, _encode(hostKey)],
      if (manualProof != null) ['manual', manualProof],
    ]),
  );
  final salt = await _hash.hash(transcript);
  final SecretKey shared;
  try {
    shared = await _keyExchange.sharedSecretKey(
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
    final derived = await _keyDerivation.deriveKey(
      secretKey: shared,
      nonce: salt.bytes,
      info: utf8.encode(_context),
    );
    try {
      final material = derived.bytes;
      final digits = material
          .getRange(96, 100)
          .fold(0, (value, byte) => (value << 8) | byte);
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

String _manualDescription(_Identity viewer) =>
    jsonEncode([viewer.id, viewer.name]);

Future<Mac> _firstProof(_FirstKeys keys, {required bool confirm}) =>
    _hmac.calculateMac([
      confirm ? 1 : 0,
      ...keys.transcript,
    ], secretKey: keys.confirmationKey);

List<int> _trustedTranscript(
  String purpose,
  String viewerId,
  String hostId,
  String viewerNonce, [
  String? hostNonce,
]) => utf8.encode(
  jsonEncode([
    _trustContext,
    purpose,
    viewerId,
    hostId,
    viewerNonce,
    hostNonce,
  ]),
);

Future<Mac> _trustedProof(List<int> key, List<int> transcript) async {
  final secret = SecretKey(List<int>.of(key));
  try {
    return await _hmac.calculateMac(transcript, secretKey: secret);
  } finally {
    secret.destroy();
  }
}

Future<SecretKey> _trustedInvitationKey(
  List<int> key,
  List<int> transcript,
) async {
  final shared = SecretKey(List<int>.of(key));
  try {
    final salt = await _hash.hash(transcript);
    return await _trustedKeyDerivation.deriveKey(
      secretKey: shared,
      nonce: salt.bytes,
      info: utf8.encode(_trustContext),
    );
  } finally {
    shared.destroy();
  }
}

Future<Map<String, Object>> _encryptInvitation(
  PairingInvitation invitation,
  SecretKey key,
  List<int> transcript,
) async {
  final box = await _cipher.encrypt(
    utf8.encode(invitation.code),
    secretKey: key,
    aad: transcript,
  );
  return {
    'ciphertext': _encode(box.cipherText),
    'nonce': _encode(box.nonce),
    'mac': _encode(box.mac.bytes),
  };
}

Future<PairingInvitation> _decryptInvitation(
  Map<String, Object?> message,
  SecretKey key,
  List<int> transcript,
  Uri endpoint,
) async {
  final List<int> plaintext;
  try {
    plaintext = await _cipher.decrypt(
      SecretBox(
        _decode(message['ciphertext']),
        nonce: _decode(message['nonce'], length: 12),
        mac: Mac(_decode(message['mac'], length: 16)),
      ),
      secretKey: key,
      aad: transcript,
    );
  } on SecretBoxAuthenticationError {
    throw const LanPairingException(HttpStatus.forbidden);
  }
  final invitation = PairingInvitation.parse(utf8.decode(plaintext));
  if (invitation.endpoint.port != endpoint.port) {
    throw const LanPairingException(HttpStatus.forbidden);
  }
  // Повторно используем интерфейс, через который зритель обнаружил хост.
  return PairingInvitation.parse(
    Uri.parse(invitation.code).replace(host: endpoint.host).toString(),
  );
}

Future<Map<String, Object?>> _post(
  HttpClient client,
  Uri endpoint,
  Map<String, Object> body,
) async {
  final request = await client.postUrl(endpoint);
  request.followRedirects = false;
  request.headers.contentType = ContentType.json;
  request.write(jsonEncode({'version': _version, ...body}));
  final response = await request.close();
  if (response.statusCode != HttpStatus.ok) {
    throw LanPairingException(response.statusCode);
  }
  return _readObject(response);
}

Future<Map<String, Object?>> _readObject(Stream<List<int>> stream) async {
  final clock = Stopwatch()..start();
  final chunks = StreamIterator(stream);
  final body = <int>[];
  try {
    while (true) {
      final remaining = _ioTimeout - clock.elapsed;
      if (remaining <= Duration.zero) throw TimeoutException('LAN-сопряжение');
      if (!await chunks.moveNext().timeout(remaining)) break;
      if (body.length + chunks.current.length > _maxBody) {
        throw const LanPairingException(HttpStatus.requestEntityTooLarge);
      }
      body.addAll(chunks.current);
    }
  } finally {
    await chunks.cancel();
  }
  final decoded = jsonDecode(utf8.decode(body));
  if (decoded is Map<String, Object?>) return decoded;
  throw const FormatException('Некорректные параметры LAN-сопряжения');
}

Uri _pairingEndpoint(String address, int port) {
  final ip = InternetAddress.tryParse(address);
  final local = switch (ip?.rawAddress.toList()) {
    [10 || 127, _, _, _] ||
    [169, 254, _, _] ||
    [172, >= 16 && <= 31, _, _] ||
    [192, 168, _, _] => true,
    _ => false,
  };
  if (!local || ip?.address != address || port < 1 || port > 65535) {
    throw const FormatException('Нужен локальный IPv4-адрес хоста');
  }
  return Uri(
    scheme: 'http',
    host: address,
    port: port,
    path: LanPairingHost.path,
  );
}

String _validName(Object? value) {
  if (value is! String ||
      value.isEmpty ||
      value.runes.length > 64 ||
      value != value.trim() ||
      _controlCharacters.hasMatch(value)) {
    throw const FormatException('Некорректное имя устройства');
  }
  return value;
}

String _validId(Object? value) => _encode(_decode(value, length: 16));

String _nonce() => _encode(List.generate(16, (_) => _random.nextInt(256)));

bool _validTrustKey(List<int> key) =>
    key.length == 32 &&
    key.every((byte) => byte >= 0 && byte <= 255) &&
    key.any((byte) => byte != 0);

String _encode(List<int> bytes) => base64UrlEncode(bytes).replaceAll('=', '');

List<int> _decode(Object? value, {int? length}) {
  if (value is String && _base64.hasMatch(value)) {
    final decoded = base64Url.decode(base64Url.normalize(value));
    if (decoded.isNotEmpty &&
        (length == null || decoded.length == length) &&
        _encode(decoded) == value) {
      return decoded;
    }
  }
  throw const FormatException('Некорректные данные LAN-сопряжения');
}

bool _matches(List<int> expected, List<int> actual) {
  if (expected.length != actual.length) return false;
  var difference = 0;
  for (var index = 0; index < expected.length; index++) {
    difference |= expected[index] ^ actual[index];
  }
  return difference == 0;
}
