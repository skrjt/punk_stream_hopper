import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:stream_core/stream_core.dart';

import 'lan_message.dart';
import 'lan_pairing.dart';
import 'wake_on_lan.dart';

/// Host identity and callbacks for approving and remembering viewers.
typedef LanPairingConfiguration = ({
  String deviceId,
  String deviceName,
  LanTrustedPeer? Function(String id) findTrusted,
  Future<void> Function(LanTrustedPeer peer) saveTrusted,
  Future<bool> Function(LanPairingRequest request) approve,
});

/// Host policy for negotiating the native HEVC transport.
enum NativeHevcMode {
  /// Only standard WebRTC video is available.
  disabled('webrtc'),

  /// Prefer HEVC for all supported frame rates.
  automatic('hevc-native'),

  /// Offer HEVC only for an explicit high frame rate request.
  highFrameRate('hevc-high-fps');

  const NativeHevcMode(this.description);

  /// Value covered by the signed capability response.
  final String description;
}

/// Local session negotiation with an authenticated peer.
final class SignalHost {
  SignalHost._(this._server, this._invitation, this._onOffer, this._nativeHevc);

  /// HTTP listener for local signaling.
  final HttpServer _server;

  /// Native transport policy for this host.
  final NativeHevcMode _nativeHevc;

  /// Accepts a verified offer and returns an answer.
  final Future<String> Function(String offer, StreamProfile? profile, StreamDisplayMode? displayMode, StreamDesktopSize? desktopSize)
  _onOffer;

  /// Active single-use invitation.
  PairingInvitation _invitation;

  /// Only the viewer authenticated for this ticket can redeem it.
  String? _ticketOwner;

  /// Invitation for viewers connecting manually.
  PairingInvitation? _manualInvitation;

  /// Optional handler for pairing requests.
  LanPairingHost? _pairing;

  /// Whether signaling has stopped.
  bool _closed = false;

  /// Availability of the current invitation.
  _InvitationState _invitationState = .available;

  /// Number of requests still being processed.
  int _pendingRequests = 0;

  /// Public invitation. When pairing is enabled it only initiates an access request.
  PairingInvitation get invitation => _manualInvitation ?? _invitation;

  /// Listens for session offers on an available port.
  static Future<SignalHost> open({
    required InternetAddress bindAddress,
    required String advertisedAddress,
    required Future<String> Function(String offer, StreamProfile? profile) onOffer,
    Future<String> Function(String offer, StreamProfile? profile, StreamDisplayMode? displayMode)? onDisplayOffer,
    Future<String> Function(String offer, StreamProfile? profile, StreamDisplayMode? displayMode, StreamDesktopSize? desktopSize)?
    onDesktopOffer,
    LanPairingConfiguration? pairing,
    WakeOnLan? wakeTarget,
    NativeHevcMode nativeHevc = NativeHevcMode.disabled,
  }) async {
    final server = await HttpServer.bind(bindAddress, 0);
    try {
      final invitation = PairingInvitation.create(address: advertisedAddress, port: server.port);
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
          wakeTarget: wakeTarget,
          invitation: host._issueTicket,
          manualInvitation: () => host.invitation,
          isAvailable: () => !host._closed && host._invitationState == .available,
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

  /// Stops accepting offers and closes active HTTP connections.
  Future<void> close() async {
    _closed = true;
    await _pairing?.close();
    await _server.close(force: true);
  }

  /// Keep the public pairing code separate from each authenticated offer.
  PairingInvitation _issueTicket(String viewerId) {
    if (_closed || _invitationState != .available) throw const LanPairingException(HttpStatus.serviceUnavailable);
    _ticketOwner = viewerId;
    return _invitation = _newInvitation();
  }

  /// Invalidate an outstanding ticket. Only disconnect its own active viewer.
  bool revokeViewer(String viewerId) {
    if (_closed || _ticketOwner != viewerId) return false;
    _ticketOwner = null;
    _invitation = _newInvitation();
    return _invitationState != .available;
  }

  /// Issues a fresh single-use invitation on the same port after disconnection.
  bool rearm() {
    if (_closed || _invitationState != .used) return false;
    _invitation = _newInvitation();
    _ticketOwner = null;
    if (_manualInvitation != null) _manualInvitation = _newInvitation();
    _invitationState = .available;
    return true;
  }

  /// Issues an invitation for the current listening endpoint.
  PairingInvitation _newInvitation() => PairingInvitation.create(address: _invitation.endpoint.host, port: _invitation.endpoint.port);

  /// Routes incoming requests and limits concurrent work.
  Future<void> _handleRequest(HttpRequest request) async {
    if (_pairing case final pairing? when request.uri.path == LanPairingHost.path) {
      await pairing.handle(request);
      return;
    }
    final response = request.response;
    response.persistentConnection = false;
    if (_pendingRequests >= _maxPendingRequests) {
      await LanMessage.abort(response);
      return;
    }
    _pendingRequests++;
    try {
      await _acceptOffer(request);
    } on SignalException catch (error) {
      response.statusCode = error.status;
    } on TimeoutException {
      await LanMessage.abort(response);
      return;
    } on FormatException {
      response.statusCode = HttpStatus.badRequest;
    } on IOException {
      return;
    } catch (error, stackTrace) {
      response.statusCode = HttpStatus.serviceUnavailable;
      stderr.writeln('Local session negotiation failed (${error.runtimeType})\n$stackTrace');
    } finally {
      _pendingRequests--;
      try {
        await response.close();
      } on Object catch (error) {
        // The peer may disconnect during negotiation.
        if (error is! IOException && error is! StateError) rethrow;
      }
    }
  }

  /// Authenticates an offer and returns a signed answer.
  Future<void> _acceptOffer(HttpRequest request) async {
    if (request.method == 'GET' && request.uri.path == _capabilitiesPath) {
      final nonce = request.uri.queryParameters['nonce'];
      if (nonce == null || !_noncePattern.hasMatch(nonce)) {
        throw const SignalException(HttpStatus.badRequest);
      }
      final description = _nativeHevc.description;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({'description': description, 'proof': _invitation.sign(role: 'capabilities', nonce: nonce, description: description)}),
      );
      return;
    }
    if (request.method != 'POST' || request.uri.path != _invitation.endpoint.path || request.uri.hasQuery) {
      throw const SignalException(HttpStatus.notFound);
    }
    if (request.contentLength > _maxPayload) {
      throw const SignalException(HttpStatus.requestEntityTooLarge);
    }
    final message = await _SignalMessage.readObject(request);
    if (message
        case final Map<String, Object?> fields &&
            {'nonce': final String nonce, 'description': final String offer, 'proof': final String proof}
        when _noncePattern.hasMatch(nonce) && offer.isNotEmpty) {
      final displayMode = _SignalMessage.readDisplayMode(fields);
      if (!_invitation.verifies(
        signature: proof,
        role: _SignalMessage.offerRole(displayMode),
        nonce: nonce,
        description: _SignalMessage.offerDescription(offer, displayMode, fields['profile']),
      )) {
        throw const SignalException(HttpStatus.forbidden);
      }
      if (_invitationState != .available) {
        throw const SignalException(HttpStatus.conflict);
      }
      final profile = _verifiedProfile(fields, nonce, offer);
      final desktopSize = _verifiedDesktopSize(fields, nonce, offer, displayMode, profile);
      final ticket = _invitation;
      _invitationState = .negotiating;
      final String answer;
      try {
        answer = await _onOffer(offer, profile, displayMode, desktopSize);
        if (!identical(ticket, _invitation)) throw const SignalException(HttpStatus.forbidden);
      } catch (_) {
        _invitationState = .available;
        rethrow;
      }
      _invitationState = .used;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode({'description': answer, 'proof': _invitation.sign(role: 'answer', nonce: nonce, description: answer)}),
      );
      return;
    }
    throw const SignalException(HttpStatus.badRequest);
  }

  /// Validates the requested video profile and its proof.
  StreamProfile? _verifiedProfile(Map<String, Object?> fields, String nonce, String offer) {
    if (!fields.containsKey('profile') && !fields.containsKey('profileProof')) {
      return null;
    }
    if (fields['profile'] case [final int width, final int height, final int fps]) {
      final profile = (width: width, height: height, fps: fps);
      _SignalMessage.validateProfile(profile);
      if (fields['profileProof'] case final String proof
          when _invitation.verifies(signature: proof, role: 'profile', nonce: nonce, description: jsonEncode([offer, fields['profile']]))) {
        return profile;
      }
      throw const SignalException(HttpStatus.forbidden);
    }
    throw const FormatException('Invalid stream settings');
  }

  /// Validates the desktop dimensions and their binding to the offer.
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
      _SignalMessage.validateDesktopSize(size);
      if (fields['desktopProof'] case final String proof
          when _invitation.verifies(
            signature: proof,
            role: 'desktop',
            nonce: nonce,
            description: _SignalMessage.desktopDescription(offer, displayMode, profile, size),
          )) {
        return size;
      }
      throw const SignalException(HttpStatus.forbidden);
    }
    throw const FormatException('Invalid desktop size');
  }
}

/// Lifecycle of a single-use signaling invitation.
enum _InvitationState {
  /// Ready to accept a new offer.
  available,

  /// An offer is being negotiated.
  negotiating,

  /// One peer has consumed the invitation.
  used,
}

/// Rejection of a local session negotiation.
final class SignalException implements Exception {
  const SignalException(this.status);

  /// The host OS declined access to the console during a verified offer.
  static const displayUnavailable = 423;

  /// HTTP status of the rejected negotiation.
  final int status;

  @override
  String toString() => switch (status) {
    HttpStatus.forbidden => 'This invitation is for another device',
    HttpStatus.conflict => 'Invitation already used. Restart hosting',
    HttpStatus.notImplemented => 'The host does not support this display mode.',
    _ => 'Could not negotiate a connection ($status)',
  };
}

/// Maximum signaling message size in bytes.
const _maxPayload = 256 * 1024;

/// Endpoint for checking host media support.
const _capabilitiesPath = '/capabilities';

/// Concurrency limit for signaling requests.
const _maxPendingRequests = 4;

/// Deadline for receiving a signaling message.
const _receiveTimeout = Duration(seconds: 5);

/// Accepted format of a signaling challenge.
final _noncePattern = RegExp(r'^[A-Za-z0-9_-]{22}$');

/// Negotiates a stream with an authenticated host.
abstract final class SignalClient {
  /// Obtains the authenticated answer to a WebRTC offer.
  static Future<String> sendOffer(
    PairingInvitation invitation,
    String offer, {
    StreamProfile? profile,
    StreamDisplayMode? displayMode,
    StreamDesktopSize? desktopSize,
  }) async {
    if (profile != null) _SignalMessage.validateProfile(profile);
    if (desktopSize != null) _SignalMessage.validateDesktopSize(desktopSize);
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 5);
    client.findProxy = (_) => 'DIRECT';
    try {
      return await _exchange(client, invitation, offer, profile, displayMode, desktopSize).timeout(const Duration(seconds: 20));
    } finally {
      client.close(force: true);
    }
  }

  /// Requires an authenticated response before enabling native HEVC.
  static Future<bool> supportsNativeHevc(PairingInvitation invitation, {bool highFrameRate = false}) async {
    final nonce = _SignalMessage.nonce();
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      return await _checkCapabilities(client, invitation, nonce, highFrameRate).timeout(const Duration(seconds: 2));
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

  /// Sends an authenticated offer and verifies the returned answer.
  static Future<String> _exchange(
    HttpClient client,
    PairingInvitation invitation,
    String offer,
    StreamProfile? profile,
    StreamDisplayMode? displayMode,
    StreamDesktopSize? desktopSize,
  ) async {
    final nonce = _SignalMessage.nonce();
    final request = await client.postUrl(invitation.endpoint);
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    final dimensions = _SignalMessage.profileDimensions(profile);
    request.write(
      jsonEncode({
        'nonce': nonce,
        'description': offer,
        'proof': invitation.sign(
          role: _SignalMessage.offerRole(displayMode),
          nonce: nonce,
          description: _SignalMessage.offerDescription(offer, displayMode, dimensions),
        ),
        if (dimensions != null) ...{
          'profile': dimensions,
          'profileProof': invitation.sign(role: 'profile', nonce: nonce, description: jsonEncode([offer, dimensions])),
        },
        if (displayMode != null) 'displayMode': displayMode.name,
        if (desktopSize != null) ...{
          'desktop': [desktopSize.width, desktopSize.height],
          'desktopProof': invitation.sign(
            role: 'desktop',
            nonce: nonce,
            description: _SignalMessage.desktopDescription(offer, displayMode, profile, desktopSize),
          ),
        },
      }),
    );
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw SignalException(response.statusCode);
    }
    final message = await _SignalMessage.readObject(response);
    if (message case {'description': final String answer, 'proof': final String proof}
        when answer.isNotEmpty && invitation.verifies(signature: proof, role: 'answer', nonce: nonce, description: answer)) {
      return answer;
    }
    throw const SignalException(HttpStatus.forbidden);
  }

  /// Verifies the host response to a native HEVC capability query.
  static Future<bool> _checkCapabilities(HttpClient client, PairingInvitation invitation, String nonce, bool highFrameRate) async {
    final request = await client.getUrl(invitation.endpoint.replace(path: _capabilitiesPath, queryParameters: {'nonce': nonce}));
    request.followRedirects = false;
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) return false;
    final body = await _SignalMessage.readObject(response);
    if (body case {'description': final String description, 'proof': final String proof}) {
      final compatible =
          description == NativeHevcMode.automatic.description || (highFrameRate && description == NativeHevcMode.highFrameRate.description);
      return compatible && invitation.verifies(signature: proof, role: 'capabilities', nonce: nonce, description: description);
    }
    return false;
  }
}

/// Encodes and validates the signed fields of a signaling message.
abstract final class _SignalMessage {
  /// Creates a fresh challenge for a signaling request.
  static String nonce() {
    final random = Random.secure();
    return base64Url.encode(List.generate(16, (_) => random.nextInt(256))).substring(0, 22);
  }

  /// Rejects unsupported video dimensions or frame rates.
  static void validateProfile(StreamProfile profile) {
    if (!StreamGeometry.isValidProfile(profile)) {
      throw const FormatException('Invalid stream settings');
    }
  }

  /// Encodes video dimensions and frame rate for signaling.
  static List<int>? profileDimensions(StreamProfile? profile) => profile == null ? null : [profile.width, profile.height, profile.fps];

  /// Rejects unsupported desktop dimensions.
  static void validateDesktopSize(StreamDesktopSize size) {
    if (!StreamGeometry.isValidDesktop(size)) {
      throw const FormatException('Invalid desktop size');
    }
  }

  /// Reads the requested desktop layout from the offer.
  static StreamDisplayMode? readDisplayMode(Map<String, Object?> fields) => switch (fields['displayMode']) {
    null when !fields.containsKey('displayMode') => null,
    'primary' => StreamDisplayMode.primary,
    'extended' => StreamDisplayMode.extended,
    'existing' => StreamDisplayMode.existing,
    'virtualPrimary' => StreamDisplayMode.virtualPrimary,
    _ => throw const FormatException('Invalid display mode'),
  };

  /// Distinct signing roles prevent replay after stripping the display mode.
  static String offerRole(StreamDisplayMode? mode) => mode == null ? 'offer' : 'offer-display';

  /// Encodes offer parameters for authentication.
  static String offerDescription(String offer, StreamDisplayMode? mode, Object? dimensions) =>
      mode == null ? offer : jsonEncode([offer, mode.name, dimensions]);

  /// Binds the requested desktop size to the offer and profile.
  static String desktopDescription(String offer, StreamDisplayMode? mode, StreamProfile? profile, StreamDesktopSize size) => jsonEncode([
    offer,
    mode?.name,
    profileDimensions(profile),
    [size.width, size.height],
  ]);

  /// Reads a bounded signaling object.
  static Future<Object?> readObject(Stream<List<int>> stream) async {
    const message = LanMessage(
      maxBytes: _maxPayload,
      timeout: _receiveTimeout,
      timeoutMessage: 'Receive timeout',
      tooLarge: SignalException(HttpStatus.requestEntityTooLarge),
    );
    return message.readJson(stream);
  }
}
