import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:stream_lan/stream_lan.dart';
import 'package:synchronized/synchronized.dart';

typedef _InstallStamp = ({int changed, int modified, int size});
typedef _TrustEnvelope = ({_InstallStamp stamp, String? scope, String? sealed});
typedef _TrustState = ({
  String id,
  _InstallStamp stamp,
  Map<String, LanTrustedPeer> peers,
});

/// Защита доверия средствами текущего пользователя операционной системы.
typedef InstallTrustCipher = ({
  Future<Uint8List> Function(String scope, Uint8List plaintext) seal,
  Future<Uint8List> Function(String scope, Uint8List sealed) open,
});

/// Доверенные устройства для одного установленного экземпляра приложения.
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

  static const _maxPeers = 128;
  static const _version = 2;
  static const _maxPlaintextBytes = 64 * 1024;
  static const _maxCiphertextBytes = 96 * 1024;
  static const _maxEnvelopeBytes = 129 * 1024;
  static const _storeName = 'trust.json';
  static final _disk = Lock();
  static final _idPattern = RegExp(r'^[A-Za-z0-9_-]{22}$');
  static final _controls = RegExp(
    r'[\x00-\x1f\x7f-\x9f\u2028\u2029\u202a-\u202e\u2066-\u2069]',
  );

  final File _executable;
  final Directory _directory;
  final _InstallStamp? _stamp;
  final String? _scope;
  final InstallTrustCipher _cipher;
  final Map<String, LanTrustedPeer> _peers;
  final _pending = <String, LanTrustedPeer>{};
  bool _isPersistent;

  /// Идентификатор установки, а не имя или сетевой адрес компьютера.
  final String deviceId;

  /// Хранилище недоступно для записи, если возвращает false.
  bool get isPersistent => _isPersistent;

  /// На macOS состояние находится рядом с пакетом .app.
  static Future<InstallTrustStore> open({
    required InstallTrustCipher cipher,
    File? executable,
    Directory? stateDirectory,
    bool? isMacOS,
  }) => _disk.synchronized(() async {
    final running = (executable ?? File(Platform.resolvedExecutable)).absolute;
    final bundle = (isMacOS ?? Platform.isMacOS) ? _appBundle(running) : null;
    final installFolder = bundle?.parent ?? running.parent;
    final installName = bundle == null
        ? running.uri.pathSegments.last
        : bundle.uri.pathSegments.lastWhere((part) => part.isNotEmpty);
    final root =
        (stateDirectory ??
                Directory.fromUri(
                  installFolder.uri.resolve('.punk-stream-hopper/'),
                ))
            .absolute;
    final directory = Directory.fromUri(
      root.uri.resolve('${Uri.encodeComponent(installName)}/'),
    );
    final stamp = await _stampFor(running);
    final scope = stamp == null ? null : _scopeFor(running, stamp);
    var id = _newId();
    var peers = <String, LanTrustedPeer>{};
    var persistent = false;
    if (stamp != null && scope != null) {
      try {
        await _ensurePrivateDirectory(root);
        await _ensurePrivateDirectory(directory);
        await _withFileLock(directory, () async {
          final envelope = await _readEnvelope(directory);
          if (envelope != null &&
              envelope.stamp == stamp &&
              (envelope.scope == null || envelope.scope == scope)) {
            final saved = await _decryptState(envelope, scope, cipher);
            id = saved.id;
            peers = saved.peers;
          } else {
            await _writeState(
              directory,
              (id: id, stamp: stamp, peers: peers),
              scope,
              cipher,
            );
          }
          persistent = true;
        });
      } on IOException {
        // Недоступное хранилище оставляет доверие в памяти процесса.
      }
    }
    return InstallTrustStore._(
      running,
      directory,
      stamp,
      scope,
      cipher,
      id,
      peers,
      persistent,
    );
  });

  LanTrustedPeer? find(String id) => _peers[id];

  Future<void> remember(LanTrustedPeer peer) => _disk.synchronized(() async {
    if (peer.id == deviceId ||
        !_validId(peer.id) ||
        !_validName(peer.name) ||
        !_validKey(peer.key)) {
      throw ArgumentError('Некорректная запись о доверенном устройстве');
    }
    final copy = (
      id: peer.id,
      name: peer.name,
      key: List<int>.unmodifiable(peer.key),
    );
    _put(_peers, copy);
    _put(_pending, copy);
    final stamp = _stamp;
    final scope = _scope;
    if (stamp == null ||
        scope == null ||
        await _stampFor(_executable) != stamp) {
      _isPersistent = false;
      return;
    }

    try {
      await _ensurePrivateDirectory(_directory.parent);
      await _ensurePrivateDirectory(_directory);
      await _withFileLock(_directory, () async {
        final envelope = await _readEnvelope(_directory);
        if (envelope != null &&
            (envelope.stamp != stamp ||
                (envelope.scope != null && envelope.scope != scope))) {
          // Запущенный ранее экземпляр не может перезаписать новые данные.
          _isPersistent = false;
          return;
        }
        final saved = envelope == null
            ? null
            : await _decryptState(envelope, scope, _cipher);
        if (saved != null && saved.id != deviceId) {
          _isPersistent = false;
          return;
        }
        final merged = saved?.peers ?? <String, LanTrustedPeer>{};
        for (final peer in _pending.values) {
          _put(merged, peer);
        }
        await _writeState(
          _directory,
          (id: deviceId, stamp: stamp, peers: merged),
          scope,
          _cipher,
        );
        _peers
          ..clear()
          ..addAll(merged);
        _pending.clear();
        _isPersistent = true;
      });
    } on IOException {
      _isPersistent = false;
    }
  });

  static void _put(Map<String, LanTrustedPeer> peers, LanTrustedPeer peer) {
    peers.remove(peer.id);
    peers[peer.id] = peer;
    if (peers.length > _maxPeers) peers.remove(peers.keys.first);
  }

  static Directory? _appBundle(File executable) {
    var directory = executable.parent;
    while (directory.path != directory.parent.path) {
      final name = directory.uri.pathSegments.lastWhere(
        (part) => part.isNotEmpty,
      );
      if (name.toLowerCase().endsWith('.app')) return directory;
      directory = directory.parent;
    }
    return null;
  }

  static Future<_InstallStamp?> _stampFor(File executable) async {
    try {
      final stat = await executable.stat();
      if (stat.type == FileSystemEntityType.file) {
        return (
          changed:
              (Platform.isWindows
                  ? _WindowsFileChangeTime.read(executable)
                  : null) ??
              stat.changed.microsecondsSinceEpoch,
          modified: stat.modified.microsecondsSinceEpoch,
          size: stat.size,
        );
      }
    } on IOException {
      return null;
    }
    return null;
  }

  static String _scopeFor(File executable, _InstallStamp stamp) {
    final uri = executable.uri.toString();
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              Platform.isWindows ? uri.toLowerCase() : uri,
              stamp.changed,
              stamp.modified,
              stamp.size,
            ]),
          ),
        )
        .toString();
  }

  static String _newId() {
    final random = Random.secure();
    return base64Url
        .encode(List.generate(16, (_) => random.nextInt(256)))
        .substring(0, 22);
  }

  static bool _validId(String value) {
    if (value.length != 22 || !_idPattern.hasMatch(value)) return false;
    return base64Url.encode(base64Url.decode('$value==')) == '$value==';
  }

  static bool _validName(String name) =>
      name.isNotEmpty &&
      name == name.trim() &&
      name.runes.length <= 64 &&
      !_controls.hasMatch(name);

  static bool _validKey(List<int> key) =>
      key.length == 32 &&
      key.every((byte) => byte >= 0 && byte <= 255) &&
      key.any((byte) => byte != 0);

  static Future<void> _ensurePrivateDirectory(Directory directory) async {
    final type = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      if (Platform.isWindows) {
        await directory.create();
      } else {
        // Задаём права при создании, чтобы избежать промежутка с общим доступом.
        await Process.run('/bin/mkdir', ['-m', '700', directory.path]);
      }
    }
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FileSystemException('Папка доверенных устройств недоступна');
    }
    await _restrictMode(directory, '700');
  }

  static Future<void> _restrictMode(
    FileSystemEntity entity,
    String mode,
  ) async {
    if (Platform.isWindows || (await entity.stat()).mode & 0x3f == 0) return;
    final result = await Process.run('/bin/chmod', [mode, entity.path]);
    if (result.exitCode != 0) {
      throw const FileSystemException(
        'Невозможно ограничить доступ к хранилищу',
      );
    }
  }

  static File _entry(Directory directory, String name) =>
      File.fromUri(directory.uri.resolve(name));

  static Future<T> _withFileLock<T>(
    Directory directory,
    Future<T> Function() action,
  ) async {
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

  static void _checkFile(FileSystemEntityType type) {
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      throw const FileSystemException('Некорректный файл доверенных устройств');
    }
  }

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
      throw const FileSystemException(
        'Файл доверия превышает допустимый размер',
      );
    }
    try {
      final content = jsonDecode(utf8.decode(bytes));
      switch (content) {
        case {
          'version': _version,
          'executable': {
            'changed': final int changed,
            'modified': final int modified,
            'size': final int size,
          },
        }:
          final scope = content['scope'];
          final sealed = content['sealed'];
          return (
            stamp: (changed: changed, modified: modified, size: size),
            scope: scope is String ? scope : null,
            sealed: sealed is String ? sealed : null,
          );
        case {'version': 1, 'deviceId': String(), 'peers': List<Object?>()}:
          // Удаляем незашифрованные данные предварительной версии.
          await file.delete();
        case {'version': final int version} when version >= _version:
          throw const FileSystemException('Неизвестный формат файла доверия');
      }
      return null;
    } on FormatException {
      return null;
    }
  }

  static Future<_TrustState> _decryptState(
    _TrustEnvelope envelope,
    String scope,
    InstallTrustCipher cipher,
  ) async {
    try {
      final encoded = envelope.sealed;
      if (encoded == null || envelope.scope != scope) {
        throw const FormatException();
      }
      final ciphertext = base64Url.decode(encoded);
      if (ciphertext.isEmpty || ciphertext.length > _maxCiphertextBytes) {
        throw const FormatException();
      }
      final plaintext = await cipher
          .open(scope, ciphertext)
          .timeout(const Duration(seconds: 5));
      if (plaintext.length > _maxPlaintextBytes) throw const FormatException();
      if (jsonDecode(utf8.decode(plaintext))
          case {
            'deviceId': final String id,
            'peers': final List<Object?> entries,
          }
          when _validId(id) && entries.length <= _maxPeers) {
        final peers = <String, LanTrustedPeer>{};
        for (final entry in entries) {
          if (_decodePeer(entry) case final peer? when peer.id != id) {
            _put(peers, peer);
          }
        }
        return (id: id, stamp: envelope.stamp, peers: peers);
      }
    } catch (_) {
      // Сообщения платформенного хранилища и содержимое файла не журналируем.
    }
    throw const FileSystemException('Не удалось расшифровать файл доверия');
  }

  static LanTrustedPeer? _decodePeer(Object? entry) {
    if (entry
        case {
          'id': final String id,
          'name': final String name,
          'key': final String encoded,
        }
        when _validId(id) && _validName(name) && encoded.length == 44) {
      try {
        final key = base64Url.decode(encoded);
        if (_validKey(key) && base64Url.encode(key) == encoded) {
          return (id: id, name: name, key: List<int>.unmodifiable(key));
        }
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  static Future<void> _writeState(
    Directory directory,
    _TrustState state,
    String scope,
    InstallTrustCipher cipher,
  ) async {
    final plaintext = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'deviceId': state.id,
          'peers': [
            for (final peer in state.peers.values)
              {
                'id': peer.id,
                'name': peer.name,
                'key': base64Url.encode(peer.key),
              },
          ],
        }),
      ),
    );
    if (plaintext.length > _maxPlaintextBytes) {
      throw const FileSystemException(
        'Файл доверия превышает допустимый размер',
      );
    }
    final Uint8List ciphertext;
    try {
      ciphertext = await cipher
          .seal(scope, plaintext)
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      throw const FileSystemException('Не удалось зашифровать файл доверия');
    }
    if (ciphertext.isEmpty || ciphertext.length > _maxCiphertextBytes) {
      throw const FileSystemException('Недопустимый размер файла доверия');
    }

    final stage = await directory.createTemp('write-');
    try {
      final draft = _entry(stage, _storeName);
      await draft.writeAsString(
        jsonEncode({
          'version': _version,
          'executable': {
            'changed': state.stamp.changed,
            'modified': state.stamp.modified,
            'size': state.stamp.size,
          },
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

final class _WindowsFileBasicInfo extends ffi.Struct {
  @ffi.Int64()
  external int creationTime;
  @ffi.Int64()
  external int lastAccessTime;
  @ffi.Int64()
  external int lastWriteTime;
  @ffi.Int64()
  external int changeTime;
  @ffi.Uint32()
  external int fileAttributes;
}

abstract final class _WindowsFileChangeTime {
  static const _fileReadAttributes = 0x80;
  static const _shareReadWriteDelete = 0x01 | 0x02 | 0x04;
  static const _openExisting = 3;
  static const _fileBasicInfo = 0;
  static const _invalidHandle = -1;

  static final _kernel = ffi.DynamicLibrary.open('kernel32.dll');
  static final _open = _kernel
      .lookupFunction<
        ffi.IntPtr Function(
          ffi.Pointer<Utf16>,
          ffi.Uint32,
          ffi.Uint32,
          ffi.Pointer<ffi.Void>,
          ffi.Uint32,
          ffi.Uint32,
          ffi.IntPtr,
        ),
        int Function(
          ffi.Pointer<Utf16>,
          int,
          int,
          ffi.Pointer<ffi.Void>,
          int,
          int,
          int,
        )
      >('CreateFileW');
  static final _fileInformation = _kernel
      .lookupFunction<
        ffi.Int32 Function(
          ffi.IntPtr,
          ffi.Int32,
          ffi.Pointer<_WindowsFileBasicInfo>,
          ffi.Uint32,
        ),
        int Function(int, int, ffi.Pointer<_WindowsFileBasicInfo>, int)
      >('GetFileInformationByHandleEx');
  static final _close = _kernel
      .lookupFunction<ffi.Int32 Function(ffi.IntPtr), int Function(int)>(
        'CloseHandle',
      );

  /// На Windows FileStat.changed вернёт время создания, которое может
  /// сохраниться при замене файла. Читаем ChangeTime напрямую.
  static int? read(File executable) {
    try {
      return using((arena) {
        final path = executable.path.toNativeUtf16(allocator: arena);
        final handle = _open(
          path,
          _fileReadAttributes,
          _shareReadWriteDelete,
          ffi.nullptr,
          _openExisting,
          0,
          0,
        );
        if (handle == _invalidHandle) return null;
        try {
          final info = arena<_WindowsFileBasicInfo>();
          final success = _fileInformation(
            handle,
            _fileBasicInfo,
            info,
            ffi.sizeOf<_WindowsFileBasicInfo>(),
          );
          final changed = info.ref.changeTime;
          return success != 0 && changed > 0 ? changed : null;
        } finally {
          _close(handle);
        }
      });
    } on ArgumentError {
      return null;
    }
  }
}
