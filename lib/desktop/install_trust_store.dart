import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:stream_lan/stream_lan.dart';
import 'package:synchronized/synchronized.dart';

import 'paired_device.dart';

part 'windows_file_change_time.dart';

/// File identity used to detect application replacement.
typedef _InstallStamp = ({int changed, int modified, int size});

/// Public installation metadata and protected payload.
typedef _TrustEnvelope = ({_InstallStamp stamp, String? scope, String? sealed});

/// Installation compatibility of a stored envelope.
extension on _TrustEnvelope {
  /// Older envelopes may lack a scope and still need decryption checks.
  bool matches(_InstallStamp expected, String expectedScope) => stamp == expected && (scope == null || scope == expectedScope);
}

/// A wake address belongs to the paired installation, not its current IP.
typedef _StoredPeer = ({LanTrustedPeer identity, WakeOnLan? wake});

/// Authenticated installation identity and indexed peers.
typedef _TrustState = ({String id, _InstallStamp stamp, Map<String, _StoredPeer> peers});

/// Protects installation data for the current operating system account.
typedef InstallTrustCipher = ({
  Future<Uint8List> Function(String scope, Uint8List plaintext) seal,
  Future<Uint8List> Function(String scope, Uint8List sealed) open,
});

/// Device trust scoped to one installation of the application.
final class InstallTrustStore {
  InstallTrustStore._(
    this._executable,
    this._directory,
    this._stamp,
    this._scope,
    this._cipher,
    this.deviceId,
    this._peers,
    this._isPersistent,
  );

  /// Capacity of the remembered device list.
  static const _maxPeers = 128;

  /// Current on-disk schema.
  static const _version = 2;

  /// Upper bound for decoded trust records.
  static const _maxPlaintextBytes = 64 * 1024;

  /// Maximum protected payload accepted from storage.
  static const _maxCiphertextBytes = 96 * 1024;

  /// Read limit including JSON and base64 overhead.
  static const _maxEnvelopeBytes = 129 * 1024;

  /// Installation-relative trust file name.
  static const _storeName = 'trust.json';

  /// Serializes in-process access across store instances.
  static final _disk = Lock();

  /// Executable whose replacement invalidates trust.
  final File _executable;

  /// Private storage location for this installation.
  final Directory _directory;

  /// File identity at startup, absent in memory-only mode.
  final _InstallStamp? _stamp;

  /// Installation binding for the protected payload.
  final String? _scope;

  /// Account-specific protection, absent for process-only trust.
  final InstallTrustCipher? _cipher;

  /// Trusted peers ordered by last update.
  final Map<String, _StoredPeer> _peers;

  /// Local changes awaiting a successful merge.
  final _pending = <String, _StoredPeer>{};

  /// Metadata edits must never write an old pairing key back to disk.
  final _pendingWake = <String, WakeOnLan>{};

  /// Whether the last storage operation succeeded.
  bool _isPersistent;

  /// Stable identity of this installation, independent of host name and address.
  final String deviceId;

  /// Whether trust changes can survive an application restart.
  bool get isPersistent => _isPersistent;

  /// Opens encrypted installation storage or keeps trust in memory if protection is unavailable.
  static Future<InstallTrustStore> open({
    required InstallTrustCipher? cipher,
    File? executable,
    Directory? stateDirectory,
    bool? isMacOS,
  }) => _disk.synchronized(() async {
    final running = (executable ?? File(Platform.resolvedExecutable)).absolute;
    final bundle = (isMacOS ?? Platform.isMacOS) ? _appBundle(running) : null;
    final installFolder = bundle?.parent ?? running.parent;
    final installName = bundle == null ? running.uri.pathSegments.last : bundle.uri.pathSegments.lastWhere((part) => part.isNotEmpty);
    final root = (stateDirectory ?? Directory.fromUri(installFolder.uri.resolve('.punk-stream-hopper/'))).absolute;
    final directory = Directory.fromUri(root.uri.resolve('${Uri.encodeComponent(installName)}/'));
    final stamp = cipher == null ? null : await _stampFor(running);
    final scope = stamp == null ? null : _scopeFor(running, stamp);
    var id = _newId();
    var peers = <String, _StoredPeer>{};
    var persistent = false;
    if (cipher != null && stamp != null && scope != null) {
      try {
        await _ensurePrivateDirectory(root);
        await _ensurePrivateDirectory(directory);
        await _withFileLock(directory, () async {
          final envelope = await _readEnvelope(directory);
          if (envelope != null && envelope.matches(stamp, scope)) {
            final saved = await _decryptState(envelope, scope, cipher);
            id = saved.id;
            peers = saved.peers;
          } else {
            await _writeState(directory, (id: id, stamp: stamp, peers: peers), scope, cipher);
          }
          persistent = true;
        });
      } on IOException {
        // Keep trust in memory when the installation directory is unavailable.
      }
    }
    return InstallTrustStore._(running, directory, stamp, scope, cipher, id, peers, persistent);
  });

  /// Looks up an installation by its authenticated identifier.
  LanTrustedPeer? find(String id) => _peers[id]?.identity;

  /// Saved computers not currently announcing a reachable endpoint.
  List<PairedDevice> offlineDevices(Set<String> online) => [
    for (final entry in _peers.values)
      if (!online.contains(entry.identity.id)) (id: entry.identity.id, name: entry.identity.name, wakeAddress: entry.wake?.address),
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
    final copy = (id: peer.id, name: peer.name, key: List<int>.unmodifiable(peer.key));
    final entry = (identity: copy, wake: _peers[peer.id]?.wake);
    _put(_peers, entry);
    if (_cipher == null) return;
    _put(_pending, entry);
    await _persist();
  });

  /// Persists queued pairings and network adapter changes under the same lock.
  Future<void> _persist() async {
    final cipher = _cipher;
    if (cipher == null) return;
    final stamp = _stamp;
    final scope = _scope;
    if (stamp == null || scope == null || await _stampFor(_executable) != stamp) {
      _isPersistent = false;
      return;
    }

    try {
      await _ensurePrivateDirectory(_directory.parent);
      await _ensurePrivateDirectory(_directory);
      await _withFileLock(_directory, () async {
        await _mergePending(stamp, scope, cipher);
      });
    } on IOException {
      _isPersistent = false;
    }
  }

  /// Merges writes from other processes under the installation file lock.
  Future<void> _mergePending(_InstallStamp stamp, String scope, InstallTrustCipher cipher) async {
    final envelope = await _readEnvelope(_directory);
    if (envelope != null && !envelope.matches(stamp, scope)) {
      // An older process must never overwrite a replacement installation.
      _isPersistent = false;
      return;
    }
    final saved = envelope == null ? null : await _decryptState(envelope, scope, cipher);
    if (saved != null && saved.id != deviceId) {
      _isPersistent = false;
      return;
    }
    final merged = saved?.peers ?? <String, _StoredPeer>{};
    for (final peer in _pending.values) {
      _put(merged, (identity: peer.identity, wake: merged[peer.identity.id]?.wake ?? peer.wake));
    }
    for (final change in _pendingWake.entries) {
      final peer = merged[change.key];
      if (peer != null) merged[change.key] = (identity: peer.identity, wake: change.value);
    }
    await _writeState(_directory, (id: deviceId, stamp: stamp, peers: merged), scope, cipher);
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

  /// Reads file identity or returns null when unavailable.
  static Future<_InstallStamp?> _stampFor(File executable) async {
    try {
      final stat = await executable.stat();
      if (stat.type == FileSystemEntityType.file) {
        return (
          changed: (Platform.isWindows ? _WindowsFileChangeTime.read(executable) : null) ?? stat.changed.microsecondsSinceEpoch,
          modified: stat.modified.microsecondsSinceEpoch,
          size: stat.size,
        );
      }
    } on IOException {
      return null;
    }
    return null;
  }

  /// Binds trust to an executable path and file identity.
  static String _scopeFor(File executable, _InstallStamp stamp) {
    final uri = executable.uri.toString();
    return sha256
        .convert(utf8.encode(jsonEncode([Platform.isWindows ? uri.toLowerCase() : uri, stamp.changed, stamp.modified, stamp.size])))
        .toString();
  }

  /// Creates a random installation identifier.
  static String _newId() {
    final random = Random.secure();
    return base64Url.encode(List.generate(16, (_) => random.nextInt(256))).substring(0, 22);
  }

  /// Creates a restricted directory and rejects unsafe entries.
  static Future<void> _ensurePrivateDirectory(Directory directory) async {
    final type = await FileSystemEntity.type(directory.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      if (Platform.isWindows) {
        await directory.create();
      } else {
        // Set permissions at creation to avoid a window of shared access.
        await Process.run('/bin/mkdir', ['-m', '700', directory.path]);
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

  /// Resolves a child within the installation directory.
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

  /// Reads bounded metadata and removes obsolete plaintext records.
  static Future<_TrustEnvelope?> _readEnvelope(Directory directory) async {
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
      switch (content) {
        case {'version': _version, 'executable': {'changed': final int changed, 'modified': final int modified, 'size': final int size}}:
          final scope = content['scope'];
          final sealed = content['sealed'];
          return (
            stamp: (changed: changed, modified: modified, size: size),
            scope: scope is String ? scope : null,
            sealed: sealed is String ? sealed : null,
          );
        case {'version': 1, 'deviceId': String(), 'peers': List<Object?>()}:
          // Discard plaintext records from pre-release installations.
          await file.delete();
        case {'version': final int version} when version >= _version:
          throw const FileSystemException('Unknown trust file format');
      }
      return null;
    } on FormatException {
      return null;
    }
  }

  /// Authenticates protected state and rejects unusable payloads.
  static Future<_TrustState> _decryptState(_TrustEnvelope envelope, String scope, InstallTrustCipher cipher) async {
    try {
      final encoded = envelope.sealed;
      if (encoded == null || envelope.scope != scope) {
        throw const FormatException();
      }
      final ciphertext = base64Url.decode(encoded);
      if (ciphertext.isEmpty || ciphertext.length > _maxCiphertextBytes) {
        throw const FormatException();
      }
      final plaintext = await cipher.open(scope, ciphertext).timeout(const Duration(seconds: 5));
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
        return (id: id, stamp: envelope.stamp, peers: peers);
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
          return (id: id, name: name, key: List<int>.unmodifiable(key));
        }
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  /// Replaces the trust file only after fully writing the protected state.
  static Future<void> _writeState(Directory directory, _TrustState state, String scope, InstallTrustCipher cipher) async {
    final plaintext = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'deviceId': state.id,
          'peers': [
            for (final peer in state.peers.values)
              {
                'id': peer.identity.id,
                'name': peer.identity.name,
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
      ciphertext = await cipher.seal(scope, plaintext).timeout(const Duration(seconds: 5));
    } catch (_) {
      throw const FileSystemException('Could not encrypt trust file');
    }
    if (ciphertext.isEmpty || ciphertext.length > _maxCiphertextBytes) {
      throw const FileSystemException('Invalid trust file size');
    }

    final stage = await directory.createTemp('write-');
    try {
      final draft = _entry(stage, _storeName);
      await draft.writeAsString(
        jsonEncode({
          'version': _version,
          'executable': {'changed': state.stamp.changed, 'modified': state.stamp.modified, 'size': state.stamp.size},
          'scope': scope,
          'sealed': base64Url.encode(ciphertext),
        }),
        flush: true,
      );
      await _restrictMode(draft, '600');
      await draft.rename(_entry(directory, _storeName).path);
    } finally {
      await stage.delete(recursive: true);
    }
  }
}
