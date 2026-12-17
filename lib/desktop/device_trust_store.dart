import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:stream_lan/stream_lan.dart';
import 'package:synchronized/synchronized.dart';

import 'paired_device.dart';
import 'user_data_directory.dart';

/// Protected payload and the binding used by the OS cipher.
typedef _TrustEnvelope = ({String scope, String sealed});

/// A wake address belongs to the paired device, not its current IP.
typedef _StoredPeer = ({LanTrustedPeer identity, WakeOnLan? wake});

/// Authenticated device identity and indexed peers.
typedef _TrustState = ({String id, Map<String, _StoredPeer> peers});

/// Protects pairing data for the current operating system account.
typedef DeviceTrustCipher = ({
  Future<Uint8List> Function(String scope, Uint8List plaintext) seal,
  Future<Uint8List> Function(String scope, Uint8List sealed) open,
});

/// A random device identity and pairing keys shared by releases for one OS user.
final class DeviceTrustStore {
  DeviceTrustStore._(this._directory, this._cipher, this.deviceId, this._peers, this._isPersistent);

  /// Capacity of the remembered device list.
  static const _maxPeers = 128;

  /// Current on-disk schema.
  static const _version = 3;

  /// Application namespace, independent of the executable or installation path.
  static final _scope = sha256.convert(utf8.encode('dev.punk.punkStreamHopper.device-trust.v3')).toString();

  /// Upper bound for decoded trust records.
  static const _maxPlaintextBytes = 64 * 1024;

  /// Maximum protected payload accepted from storage.
  static const _maxCiphertextBytes = 96 * 1024;

  /// Read limit including JSON and base64 overhead.
  static const _maxEnvelopeBytes = 129 * 1024;

  /// Encrypted device state file.
  static const _storeName = 'trust.json';

  /// Serializes in-process access across device store instances.
  static final _disk = Lock();

  /// Private storage for this OS account, absent in memory-only mode.
  final Directory? _directory;

  /// Account-specific protection, absent for process-only trust.
  final DeviceTrustCipher? _cipher;

  /// Trusted peers ordered by last update.
  final Map<String, _StoredPeer> _peers;

  /// Local changes awaiting a successful merge.
  final _pending = <String, _StoredPeer>{};

  /// Metadata edits must never write an old pairing key back to disk.
  final _pendingWake = <String, WakeOnLan>{};

  /// Invalidate already issued tickets as soon as removal succeeds.
  final _revocations = StreamController<String>.broadcast(sync: true);
  Stream<String> get revocations => _revocations.stream;

  /// Whether the last storage operation succeeded.
  bool _isPersistent;

  /// Canonical 128-bit identifier shared with earlier protocol versions.
  final String deviceId;

  /// Whether trust changes can survive an application restart.
  bool get isPersistent => _isPersistent;

  /// Opens the account store. Only the first launch consults the old app folder.
  static Future<DeviceTrustStore> open({required DeviceTrustCipher? cipher, File? executable, Directory? stateDirectory, bool? isMacOS}) =>
      _disk.synchronized(() async {
        final root = stateDirectory ?? userDataDirectory();
        if (cipher != null && root != null) {
          final directory = Directory.fromUri(root.absolute.uri.resolve('devices/'));
          try {
            await _ensurePrivateDirectory(root);
            await _ensurePrivateDirectory(directory);
            final state = await _withFileLock(directory, () async {
              final current = await _readEnvelope(directory);
              if (current != null) return _decryptState(current, cipher);
              final legacy = await _legacyEnvelope((executable ?? File(Platform.resolvedExecutable)).absolute, isMacOS ?? Platform.isMacOS);
              final _TrustState initial = legacy == null
                  ? (id: _newId(), peers: <String, _StoredPeer>{})
                  : await _decryptState(legacy, cipher);
              await _writeState(directory, initial, cipher);
              return initial;
            });
            return DeviceTrustStore._(directory, cipher, state.id, state.peers, true);
          } on IOException {
            // Never replace an unreadable encrypted file or persist keys in clear text.
          }
        }
        return DeviceTrustStore._(null, null, _newId(), {}, false);
      });

  /// Version 2 saved its original cipher scope beside the executable. Authenticate
  /// that payload even when the binary has already been replaced.
  static Future<_TrustEnvelope?> _legacyEnvelope(File executable, bool macOS) async {
    final bundle = macOS ? _appBundle(executable) : null;
    final app = bundle ?? executable;
    final name = app.uri.pathSegments.lastWhere((part) => part.isNotEmpty);
    final root = Directory.fromUri(app.parent.uri.resolve('.punk-stream-hopper/'));
    final directory = Directory.fromUri(root.uri.resolve('${Uri.encodeComponent(name)}/'));
    for (final folder in [root, directory]) {
      if (await FileSystemEntity.type(folder.path, followLinks: false) != FileSystemEntityType.directory) return null;
    }
    return _readEnvelope(directory, legacy: true);
  }

  /// Looks up a peer by its authenticated identifier.
  LanTrustedPeer? find(String id) => _peers[id]?.identity;

  /// Delete the pairing key and wake address together. On a write failure the
  /// card stays visible so the user knows access has not been revoked.
  Future<void> forget(String id) => _disk.synchronized(() async {
    if (!_peers.containsKey(id)) return;
    if (_cipher != null) {
      await _persist(forget: id);
      if (!_isPersistent) throw const FileSystemException('Cannot remove the saved pairing');
    }
    _peers.remove(id);
    _revocations.add(id);
  });

  /// Saved computers not currently announcing a reachable endpoint.
  List<PairedDevice> offlineDevices(Set<String> online) => [
    for (final entry in _peers.values)
      if (!online.contains(entry.identity.id))
        (id: entry.identity.id, name: entry.identity.name, platform: entry.identity.platform, wakeAddress: entry.wake?.address),
  ];

  /// Saves only the network adapter for an existing pairing.
  Future<void> rememberWake(String id, WakeOnLan target) => _saveWake(id, target, replace: true);

  /// Preserve any manual choice when the Mac changes interfaces.
  Future<void> learnWake(String id, WakeOnLan target) => _saveWake(id, target, replace: false);

  /// Keeps wake metadata bound to its paired identity.
  Future<void> _saveWake(String id, WakeOnLan target, {required bool replace}) => _disk.synchronized(() async {
    final peer = _peers[id];
    if (peer == null || (!replace && peer.wake != null) || peer.wake?.address == target.address) return;
    _peers[id] = (identity: peer.identity, wake: target);
    if (_cipher == null) return;
    _pendingWake[id] = target;
    await _persist();
  });

  /// Retains a validated snapshot even when persistence fails.
  Future<void> remember(LanTrustedPeer peer) => _disk.synchronized(() async {
    if (peer.id == deviceId ||
        !PeerIdentity.isValidId(peer.id) ||
        !PeerIdentity.isValidName(peer.name) ||
        !PeerIdentity.isValidKey(peer.key)) {
      throw ArgumentError('Invalid trusted device entry');
    }
    final copy = (id: peer.id, name: peer.name, platform: peer.platform, key: List<int>.unmodifiable(peer.key));
    final entry = (identity: copy, wake: _peers[peer.id]?.wake);
    _put(_peers, entry);
    if (_cipher == null) return;
    _put(_pending, entry);
    await _persist();
  });

  /// Persists queued pairings and network adapter changes under the same lock.
  Future<void> _persist({String? forget}) async {
    final cipher = _cipher;
    final directory = _directory;
    if (cipher == null || directory == null) return;
    try {
      await _ensurePrivateDirectory(directory.parent);
      await _ensurePrivateDirectory(directory);
      await _withFileLock(directory, () => _mergePending(directory, cipher, forget));
    } on IOException {
      _isPersistent = false;
    }
  }

  /// Merge only local edits, never a stale snapshot of all pairings.
  Future<void> _mergePending(Directory directory, DeviceTrustCipher cipher, String? forget) async {
    final envelope = await _readEnvelope(directory);
    if (envelope == null) throw const FileSystemException('Missing device state');
    final saved = await _decryptState(envelope, cipher);
    if (saved.id != deviceId) throw const FileSystemException('Device identity changed');
    final merged = saved.peers;
    for (final peer in _pending.values) {
      _put(merged, (identity: peer.identity, wake: merged[peer.identity.id]?.wake ?? peer.wake));
    }
    for (final change in _pendingWake.entries) {
      final peer = merged[change.key];
      if (peer != null) merged[change.key] = (identity: peer.identity, wake: change.value);
    }
    if (forget != null) merged.remove(forget);
    await _writeState(directory, (id: deviceId, peers: merged), cipher);
    _peers
      ..clear()
      ..addAll(merged);
    _pending.clear();
    _pendingWake.clear();
    _isPersistent = true;
  }

  /// Refreshes recency and evicts the oldest peer at capacity.
  static void _put(Map<String, _StoredPeer> peers, _StoredPeer peer) {
    peers.remove(peer.identity.id);
    peers[peer.identity.id] = peer;
    if (peers.length > _maxPeers) peers.remove(peers.keys.first);
  }

  /// Finds the enclosing macOS application package.
  static Directory? _appBundle(File executable) {
    var directory = executable.parent;
    while (directory.path != directory.parent.path) {
      final name = directory.uri.pathSegments.lastWhere((part) => part.isNotEmpty);
      if (name.toLowerCase().endsWith('.app')) return directory;
      directory = directory.parent;
    }
    return null;
  }

  /// Generates a random identifier compatible with the LAN protocol.
  static String _newId() {
    final random = Random.secure();
    return base64Url.encode(List.generate(16, (_) => random.nextInt(256))).substring(0, 22);
  }

  /// Creates a restricted directory and rejects unsafe entries.
  static Future<void> _ensurePrivateDirectory(Directory directory) async {
    final type = await FileSystemEntity.type(directory.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      if (Platform.isWindows) {
        await directory.create(recursive: true);
      } else {
        // Set permissions at creation to avoid a window of shared access.
        await Process.run('/bin/mkdir', ['-p', '-m', '700', directory.path]);
      }
    }
    if (await FileSystemEntity.type(directory.path, followLinks: false) != FileSystemEntityType.directory) {
      throw const FileSystemException('Trust directory unavailable');
    }
    await _restrictMode(directory, '700');
  }

  /// Applies owner-only access on systems with Unix permissions.
  static Future<void> _restrictMode(FileSystemEntity entity, String mode) async {
    if (Platform.isWindows || (await entity.stat()).mode & 0x3f == 0) return;
    final result = await Process.run('/bin/chmod', [mode, entity.path]);
    if (result.exitCode != 0) {
      throw const FileSystemException('Cannot restrict access to the trust store');
    }
  }

  /// Resolves a child within the account directory.
  static File _entry(Directory directory, String name) => File.fromUri(directory.uri.resolve(name));

  /// Runs an update under an exclusive cross-process lock.
  static Future<T> _withFileLock<T>(Directory directory, Future<T> Function() action) async {
    final lock = _entry(directory, 'trust.lock');
    _checkFile(await FileSystemEntity.type(lock.path, followLinks: false));
    final handle = await lock.open(mode: FileMode.append);
    try {
      for (var attempt = 0; ; attempt++) {
        try {
          await handle.lock(FileLock.exclusive);
          break;
        } on FileSystemException {
          if (attempt == 9) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
      }
      return await action();
    } finally {
      await handle.close();
    }
  }

  /// Rejects symbolic links and non-file entries.
  static void _checkFile(FileSystemEntityType type) {
    if (type != FileSystemEntityType.file && type != FileSystemEntityType.notFound) {
      throw const FileSystemException('Invalid trusted device file');
    }
  }

  /// Rejects unrecognized or unreadable records instead of recreating trust.
  static Future<_TrustEnvelope?> _readEnvelope(Directory directory, {bool legacy = false}) async {
    final file = _entry(directory, _storeName);
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    _checkFile(type);
    final handle = await file.open();
    final Uint8List bytes;
    try {
      bytes = await handle.read(_maxEnvelopeBytes + 1);
    } finally {
      await handle.close();
    }

    if (bytes.length > _maxEnvelopeBytes) {
      throw const FileSystemException('Trust file exceeds the size limit');
    }
    try {
      final content = jsonDecode(utf8.decode(bytes));
      if (content case {'version': final int version, 'scope': final String scope, 'sealed': final String sealed}) {
        if (legacy
            ? version == 2 && RegExp(r'^[a-f0-9]{64}$').hasMatch(scope) && scope != _scope
            : version == _version && scope == _scope) {
          return (scope: scope, sealed: sealed);
        }
      }
      if (content case {'version': 1, 'deviceId': String(), 'peers': List<Object?>()} when legacy) {
        await file.delete();
        return null;
      }
    } on FormatException {
      throw const FileSystemException('Invalid trust file');
    }
    throw const FileSystemException('Unknown trust file format');
  }

  /// Authenticates protected state and rejects unusable payloads.
  static Future<_TrustState> _decryptState(_TrustEnvelope envelope, DeviceTrustCipher cipher) async {
    try {
      final ciphertext = base64Url.decode(envelope.sealed);
      if (ciphertext.isEmpty || ciphertext.length > _maxCiphertextBytes) {
        throw const FormatException();
      }
      final plaintext = await cipher.open(envelope.scope, ciphertext).timeout(const Duration(seconds: 5));
      if (plaintext.length > _maxPlaintextBytes) throw const FormatException();
      if (jsonDecode(utf8.decode(plaintext)) case {'deviceId': final String id, 'peers': final List<Object?> entries}
          when PeerIdentity.isValidId(id) && entries.length <= _maxPeers) {
        final peers = <String, _StoredPeer>{};
        for (final entry in entries) {
          if (_decodePeer(entry) case final peer? when peer.id != id) {
            final wake = switch (entry) {
              {'wake': final String address} => WakeOnLan.parse(address),
              _ => null,
            };
            _put(peers, (identity: peer, wake: wake));
          }
        }
        return (id: id, peers: peers);
      }
    } catch (_) {
      // Never log platform errors that might disclose protected contents.
    }
    throw const FileSystemException('Could not decrypt trust file');
  }

  /// Checks device identity and key encoding before admitting a record.
  static LanTrustedPeer? _decodePeer(Object? entry) {
    if (entry case {'id': final String id, 'name': final String name, 'key': final String encoded}
        when PeerIdentity.isValidId(id) && PeerIdentity.isValidName(name) && encoded.length == 44) {
      try {
        final key = base64Url.decode(encoded);
        if (PeerIdentity.isValidKey(key) && base64Url.encode(key) == encoded) {
          return (id: id, name: name, platform: PeerIdentity.platform(entry['platform']), key: List<int>.unmodifiable(key));
        }
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  /// Replaces the trust file only after fully writing the protected state.
  static Future<void> _writeState(Directory directory, _TrustState state, DeviceTrustCipher cipher) async {
    final plaintext = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'deviceId': state.id,
          'peers': [
            for (final peer in state.peers.values)
              {
                'id': peer.identity.id,
                'name': peer.identity.name,
                'platform': ?peer.identity.platform,
                'key': base64Url.encode(peer.identity.key),
                if (peer.wake case final wake?) 'wake': wake.address,
              },
          ],
        }),
      ),
    );
    if (plaintext.length > _maxPlaintextBytes) {
      throw const FileSystemException('Trust file exceeds the size limit');
    }
    final Uint8List ciphertext;
    try {
      ciphertext = await cipher.seal(_scope, plaintext).timeout(const Duration(seconds: 5));
    } catch (_) {
      throw const FileSystemException('Could not encrypt trust file');
    }
    if (ciphertext.isEmpty || ciphertext.length > _maxCiphertextBytes) {
      throw const FileSystemException('Invalid trust file size');
    }

    final stage = await directory.createTemp('write-');
    try {
      final draft = _entry(stage, _storeName);
      await draft.writeAsString(jsonEncode({'version': _version, 'scope': _scope, 'sealed': base64Url.encode(ciphertext)}), flush: true);
      await _restrictMode(draft, '600');
      await draft.rename(_entry(directory, _storeName).path);
    } finally {
      await stage.delete(recursive: true);
    }
  }
}
