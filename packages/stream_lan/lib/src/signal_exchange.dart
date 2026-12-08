import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:stream_core/stream_core.dart';

/// Локальный обмен параметрами сеанса с подтверждённым участником
final class SignalHost {
  SignalHost._(this._server, this.invitation, this._onOffer);

  final HttpServer _server;
  final Future<String> Function(String) _onOffer;

  /// Активное приглашение
  final PairingInvitation invitation;

  _InvitationState _invitationState = .available;
  int _pendingRequests = 0;

  /// Запускает ручку согласования на свободном порту
  static Future<SignalHost> open({
    required InternetAddress bindAddress,
    required String advertisedAddress,
    required Future<String> Function(String) onOffer,
  }) async {
    final server = await HttpServer.bind(bindAddress, 0);
    try {
      final invitation = PairingInvitation.create(
        address: advertisedAddress,
        port: server.port,
      );
      final host = SignalHost._(server, invitation, onOffer);
      server.listen(host._handleRequest);
      return host;
    } catch (_) {
      await server.close(force: true);
      rethrow;
    }
  }

  /// Закрывает сервер и активные HTTP-соединения
  Future<void> close() async {
    await _server.close(force: true);
  }

  Future<void> _handleRequest(HttpRequest request) async {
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
    if (request.method != 'POST' ||
        request.uri.path != invitation.endpoint.path ||
        request.uri.hasQuery) {
      throw const SignalException(HttpStatus.notFound);
    }
    if (request.contentLength > _maxPayload) {
      throw const SignalException(HttpStatus.requestEntityTooLarge);
    }
    final message = await _readObject(request);
    if (message
        case {
          'nonce': final String nonce,
          'description': final String offer,
          'proof': final String proof,
        }
        when _noncePattern.hasMatch(nonce) && offer.isNotEmpty) {
      if (!invitation.verifies(
        signature: proof,
        role: 'offer',
        nonce: nonce,
        description: offer,
      )) {
        throw const SignalException(HttpStatus.forbidden);
      }
      if (_invitationState != .available) {
        throw const SignalException(HttpStatus.conflict);
      }
      _invitationState = .negotiating;
      final String answer;
      try {
        answer = await _onOffer(offer);
      } catch (_) {
        _invitationState = .available;
        rethrow;
      }
      _invitationState = .used;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({
          'description': answer,
          'proof': invitation.sign(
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
Future<String> signalOffer(PairingInvitation invitation, String offer) async {
  final client = HttpClient();
  client.connectionTimeout = const Duration(seconds: 5);
  client.findProxy = (_) => 'DIRECT';
  try {
    return await _exchange(
      client,
      invitation,
      offer,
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
    _ => 'Не удалось согласовать подключение ($status)',
  };
}

const _maxPayload = 256 * 1024;
const _maxPendingRequests = 4;
const _receiveTimeout = Duration(seconds: 5);
final _noncePattern = RegExp(r'^[A-Za-z0-9_-]{22}$');

Future<String> _exchange(
  HttpClient client,
  PairingInvitation invitation,
  String offer,
) async {
  final random = Random.secure();
  final nonce = base64Url
      .encode(List.generate(16, (_) => random.nextInt(256)))
      .substring(0, 22);
  final request = await client.postUrl(invitation.endpoint);
  request.followRedirects = false;
  request.headers.contentType = ContentType.json;
  request.write(
    jsonEncode({
      'nonce': nonce,
      'description': offer,
      'proof': invitation.sign(role: 'offer', nonce: nonce, description: offer),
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
