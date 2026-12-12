import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:stream_core/stream_core.dart';

import 'lan_pairing.dart';

typedef LanPairingConfiguration = ({
  String deviceId,
  String deviceName,
  LanTrustedPeer? Function(String id) findTrusted,
  Future<void> Function(LanTrustedPeer peer) saveTrusted,
  Future<bool> Function(LanPairingRequest request) approve,
});

/// Локальный обмен параметрами сеанса с подтверждённым участником
final class SignalHost {
  SignalHost._(this._server, this._invitation, this._onOffer, this._nativeHevc);

  final HttpServer _server;
  final bool _nativeHevc;
  final Future<String> Function(
    String offer,
    StreamProfile? profile,
    StreamDisplayMode? displayMode,
    StreamDesktopSize? desktopSize,
  )
  _onOffer;

  /// Приглашение для UI. При сопряжении оно только открывает запрос доступа.
  PairingInvitation get invitation => _manualInvitation ?? _invitation;

  PairingInvitation _invitation;
  PairingInvitation? _manualInvitation;
  LanPairingHost? _pairing;
  bool _closed = false;
  _InvitationState _invitationState = .available;
  int _pendingRequests = 0;

  /// Запускает ручку согласования на свободном порту
  static Future<SignalHost> open({
    required InternetAddress bindAddress,
    required String advertisedAddress,
    required Future<String> Function(String offer, StreamProfile? profile)
    onOffer,
    Future<String> Function(
      String offer,
      StreamProfile? profile,
      StreamDisplayMode? displayMode,
    )?
    onDisplayOffer,
    Future<String> Function(
      String offer,
      StreamProfile? profile,
      StreamDisplayMode? displayMode,
      StreamDesktopSize? desktopSize,
    )?
    onDesktopOffer,
    LanPairingConfiguration? pairing,
    bool nativeHevc = false,
  }) async {
    final server = await HttpServer.bind(bindAddress, 0);
    try {
      final invitation = PairingInvitation.create(
        address: advertisedAddress,
        port: server.port,
      );
      final host = SignalHost._(
        server,
        invitation,
        onDesktopOffer ??
            (offer, profile, displayMode, _) {
              if (onDisplayOffer != null) {
                return onDisplayOffer(offer, profile, displayMode);
              }
              if (displayMode != null) {
                throw const SignalException(HttpStatus.notImplemented);
              }
              return onOffer(offer, profile);
            },
        nativeHevc,
      );
      if (pairing != null) {
        host._manualInvitation = host._newInvitation();
        host._pairing = LanPairingHost(
          invitation: () => host._invitation,
          manualInvitation: () => host.invitation,
          isAvailable: () =>
              !host._closed && host._invitationState == .available,
          deviceId: pairing.deviceId,
          deviceName: pairing.deviceName,
          findTrusted: pairing.findTrusted,
          saveTrusted: pairing.saveTrusted,
          approve: pairing.approve,
        );
      }
      server.listen(host._handleRequest);
      return host;
    } catch (_) {
      await server.close(force: true);
      rethrow;
    }
  }

  /// Закрывает сервер и активные HTTP-соединения
  Future<void> close() async {
    _closed = true;
    await _pairing?.close();
    await _server.close(force: true);
  }

  /// После завершения сеанса готовит новое одноразовое приглашение на том же порту.
  bool rearm() {
    if (_closed || _invitationState != .used) return false;
    _invitation = _newInvitation();
    if (_manualInvitation != null) _manualInvitation = _newInvitation();
    _invitationState = .available;
    return true;
  }

  PairingInvitation _newInvitation() => PairingInvitation.create(
    address: _invitation.endpoint.host,
    port: _invitation.endpoint.port,
  );

  Future<void> _handleRequest(HttpRequest request) async {
    if (_pairing case final pairing?
        when request.uri.path == LanPairingHost.path) {
      await pairing.handle(request);
      return;
    }
    final response = request.response;
    response.persistentConnection = false;
    if (_pendingRequests >= _maxPendingRequests) {
      await _abort(response);
      return;
    }
    _pendingRequests++;
    try {
      await _acceptOffer(request);
    } on SignalException catch (error) {
      response.statusCode = error.status;
    } on TimeoutException {
      await _abort(response);
      return;
    } on FormatException {
      response.statusCode = HttpStatus.badRequest;
    } on IOException {
      return;
    } catch (error, stackTrace) {
      response.statusCode = HttpStatus.serviceUnavailable;
      stderr.writeln(
        'Не удалось согласовать локальный сеанс (${error.runtimeType})\n$stackTrace',
      );
    } finally {
      _pendingRequests--;
      try {
        await response.close();
      } on Object catch (error) {
        // Клиент мог закрыть HTTP-соединение во время согласования
        if (error is! IOException && error is! StateError) rethrow;
      }
    }
  }

  Future<void> _acceptOffer(HttpRequest request) async {
    if (request.method == 'GET' && request.uri.path == _capabilitiesPath) {
      final nonce = request.uri.queryParameters['nonce'];
      if (nonce == null || !_noncePattern.hasMatch(nonce)) {
        throw const SignalException(HttpStatus.badRequest);
      }
      final description = _nativeHevc ? 'hevc-native' : 'webrtc';
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'description': description,
          'proof': _invitation.sign(
            role: 'capabilities',
            nonce: nonce,
            description: description,
          ),
        }),
      );
      return;
    }
    if (request.method != 'POST' ||
        request.uri.path != _invitation.endpoint.path ||
        request.uri.hasQuery) {
      throw const SignalException(HttpStatus.notFound);
    }
    if (request.contentLength > _maxPayload) {
      throw const SignalException(HttpStatus.requestEntityTooLarge);
    }
    final message = await _readObject(request);
    if (message
        case final Map<String, Object?> fields &&
            {
              'nonce': final String nonce,
              'description': final String offer,
              'proof': final String proof,
            }
        when _noncePattern.hasMatch(nonce) && offer.isNotEmpty) {
      final displayMode = _readDisplayMode(fields);
      if (!_invitation.verifies(
        signature: proof,
        role: _offerRole(displayMode),
        nonce: nonce,
        description: _offerDescription(offer, displayMode, fields['profile']),
      )) {
        throw const SignalException(HttpStatus.forbidden);
      }
      if (_invitationState != .available) {
        throw const SignalException(HttpStatus.conflict);
      }
      final profile = _verifiedProfile(fields, nonce, offer);
      final desktopSize = _verifiedDesktopSize(
        fields,
        nonce,
        offer,
        displayMode,
        profile,
      );
      _invitationState = .negotiating;
      final String answer;
      try {
        answer = await _onOffer(offer, profile, displayMode, desktopSize);
      } catch (_) {
        _invitationState = .available;
        rethrow;
      }
      _invitationState = .used;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'description': answer,
          'proof': _invitation.sign(
            role: 'answer',
            nonce: nonce,
            description: answer,
          ),
        }),
      );
      return;
    }
    throw const SignalException(HttpStatus.badRequest);
  }

  StreamProfile? _verifiedProfile(
    Map<String, Object?> fields,
    String nonce,
    String offer,
  ) {
    if (!fields.containsKey('profile') && !fields.containsKey('profileProof')) {
      return null;
    }
    if (fields['profile'] case [
      final int width,
      final int height,
      final int fps,
    ]) {
      final profile = (width: width, height: height, fps: fps);
      _validateProfile(profile);
      if (fields['profileProof'] case final String proof
          when _invitation.verifies(
            signature: proof,
            role: 'profile',
            nonce: nonce,
            description: jsonEncode([offer, fields['profile']]),
          )) {
        return profile;
      }
      throw const SignalException(HttpStatus.forbidden);
    }
    throw const FormatException('Некорректные параметры потока');
  }

  StreamDesktopSize? _verifiedDesktopSize(
    Map<String, Object?> fields,
    String nonce,
    String offer,
    StreamDisplayMode? displayMode,
    StreamProfile? profile,
  ) {
    if (!fields.containsKey('desktop') && !fields.containsKey('desktopProof')) {
      return null;
    }
    if (fields['desktop'] case [final int width, final int height]) {
      final size = (width: width, height: height);
      _validateDesktopSize(size);
      if (fields['desktopProof'] case final String proof
          when _invitation.verifies(
            signature: proof,
            role: 'desktop',
            nonce: nonce,
            description: _desktopDescription(offer, displayMode, profile, size),
          )) {
        return size;
      }
      throw const SignalException(HttpStatus.forbidden);
    }
    throw const FormatException('Некорректный размер рабочего стола');
  }
}

enum _InvitationState {
  /// Готовность принять новое предложение
  available,

  /// Согласование действующего предложения
  negotiating,

  /// Приглашение выдано одному участнику
  used,
}

/// Получает подписанный хостом ответ на предложение WebRTC
Future<String> signalOffer(
  PairingInvitation invitation,
  String offer, {
  StreamProfile? profile,
  StreamDisplayMode? displayMode,
  StreamDesktopSize? desktopSize,
}) async {
  if (profile != null) _validateProfile(profile);
  if (desktopSize != null) _validateDesktopSize(desktopSize);
  final client = HttpClient();
  client.connectionTimeout = const Duration(seconds: 5);
  client.findProxy = (_) => 'DIRECT';
  try {
    return await _exchange(
      client,
      invitation,
      offer,
      profile,
      displayMode,
      desktopSize,
    ).timeout(const Duration(seconds: 20));
  } finally {
    client.close(force: true);
  }
}

/// Ошибка согласования сеанса на локальном соединении
final class SignalException implements Exception {
  const SignalException(this.status);

  /// HTTP-код отказа на этапе согласования
  final int status;

  @override
  String toString() => switch (status) {
    HttpStatus.forbidden => 'Приглашение не подходит для этого устройства',
    HttpStatus.conflict =>
      'Приглашение уже использовано. Запустите трансляцию заново',
    HttpStatus.notImplemented =>
      'Хост не поддерживает выбранный режим дисплея.',
    _ => 'Не удалось согласовать подключение ($status)',
  };
}

const _maxPayload = 256 * 1024;
const _capabilitiesPath = '/capabilities';
const _maxPendingRequests = 4;
const _receiveTimeout = Duration(seconds: 5);
final _noncePattern = RegExp(r'^[A-Za-z0-9_-]{22}$');

/// Старые хосты и неподписанные ответы оставляют штатный WebRTC.
Future<bool> supportsNativeHevc(PairingInvitation invitation) async {
  final random = Random.secure();
  final nonce = base64Url
      .encode(List.generate(16, (_) => random.nextInt(256)))
      .substring(0, 22);
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  try {
    return await (() async {
      final request = await client.getUrl(
        invitation.endpoint.replace(
          path: _capabilitiesPath,
          queryParameters: {'nonce': nonce},
        ),
      );
      request.followRedirects = false;
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) return false;
      final body = await _readObject(response);
      if (body case {
        'description': 'hevc-native',
        'proof': final String proof,
      }) {
        return invitation.verifies(
          signature: proof,
          role: 'capabilities',
          nonce: nonce,
          description: 'hevc-native',
        );
      }
      return false;
    })().timeout(const Duration(seconds: 2));
  } on TimeoutException {
    return false;
  } on IOException {
    return false;
  } on FormatException {
    return false;
  } on SignalException {
    return false;
  } finally {
    client.close(force: true);
  }
}

void _validateProfile(StreamProfile profile) {
  if (!isValidStreamProfile(profile)) {
    throw const FormatException('Некорректные параметры потока');
  }
}

List<int>? _profileDimensions(StreamProfile? profile) =>
    profile == null ? null : [profile.width, profile.height, profile.fps];

void _validateDesktopSize(StreamDesktopSize size) {
  if (!isValidStreamDesktopSize(size)) {
    throw const FormatException('Некорректный размер рабочего стола');
  }
}

StreamDisplayMode? _readDisplayMode(Map<String, Object?> fields) =>
    switch (fields['displayMode']) {
      null when !fields.containsKey('displayMode') => null,
      'primary' => StreamDisplayMode.primary,
      'extended' => StreamDisplayMode.extended,
      'existing' => StreamDisplayMode.existing,
      'virtualPrimary' => StreamDisplayMode.virtualPrimary,
      _ => throw const FormatException('Некорректный режим дисплея'),
    };

// Разные роли исключают повторное использование подписи после удаления режима.
String _offerRole(StreamDisplayMode? mode) =>
    mode == null ? 'offer' : 'offer-display';

String _offerDescription(
  String offer,
  StreamDisplayMode? mode,
  Object? dimensions,
) => mode == null ? offer : jsonEncode([offer, mode.name, dimensions]);

String _desktopDescription(
  String offer,
  StreamDisplayMode? mode,
  StreamProfile? profile,
  StreamDesktopSize size,
) => jsonEncode([
  offer,
  mode?.name,
  _profileDimensions(profile),
  [size.width, size.height],
]);

Future<String> _exchange(
  HttpClient client,
  PairingInvitation invitation,
  String offer,
  StreamProfile? profile,
  StreamDisplayMode? displayMode,
  StreamDesktopSize? desktopSize,
) async {
  final random = Random.secure();
  final nonce = base64Url
      .encode(List.generate(16, (_) => random.nextInt(256)))
      .substring(0, 22);
  final request = await client.postUrl(invitation.endpoint);
  request.followRedirects = false;
  request.headers.contentType = ContentType.json;
  final dimensions = _profileDimensions(profile);
  request.write(
    jsonEncode({
      'nonce': nonce,
      'description': offer,
      'proof': invitation.sign(
        role: _offerRole(displayMode),
        nonce: nonce,
        description: _offerDescription(offer, displayMode, dimensions),
      ),
      if (dimensions != null) ...{
        'profile': dimensions,
        'profileProof': invitation.sign(
          role: 'profile',
          nonce: nonce,
          description: jsonEncode([offer, dimensions]),
        ),
      },
      if (displayMode != null) 'displayMode': displayMode.name,
      if (desktopSize != null) ...{
        'desktop': [desktopSize.width, desktopSize.height],
        'desktopProof': invitation.sign(
          role: 'desktop',
          nonce: nonce,
          description: _desktopDescription(
            offer,
            displayMode,
            profile,
            desktopSize,
          ),
        ),
      },
    }),
  );
  final response = await request.close();
  if (response.statusCode != HttpStatus.ok) {
    throw SignalException(response.statusCode);
  }
  final message = await _readObject(response);
  if (message
      case {'description': final String answer, 'proof': final String proof}
      when answer.isNotEmpty &&
          invitation.verifies(
            signature: proof,
            role: 'answer',
            nonce: nonce,
            description: answer,
          )) {
    return answer;
  }
  throw const SignalException(HttpStatus.forbidden);
}

Future<Object?> _readObject(Stream<List<int>> stream) async {
  final clock = Stopwatch()..start();
  final chunks = StreamIterator(stream);
  final body = <int>[];
  try {
    while (true) {
      final remaining = _receiveTimeout - clock.elapsed;
      if (remaining <= Duration.zero)
        throw TimeoutException('Истёк срок приёма данных');
      if (!await chunks.moveNext().timeout(remaining)) break;
      final chunk = chunks.current;
      if (body.length + chunk.length > _maxPayload) {
        throw const SignalException(HttpStatus.requestEntityTooLarge);
      }
      body.addAll(chunk);
    }
    return jsonDecode(utf8.decode(body));
  } finally {
    await chunks.cancel();
  }
}

Future<void> _abort(HttpResponse response) async {
  try {
    final socket = await response.detachSocket(writeHeaders: false);
    socket.destroy();
  } on Object catch (error) {
    // Поток мог уже закрыться после отмены чтения HTTP-тела
    if (error is! IOException && error is! StateError) rethrow;
  }
}
