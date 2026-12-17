import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../desktop/device_trust_store.dart';

/// Keeps the AES key in the signed-in user's Secret Service collection.
final class LinuxTrustProtection {
  LinuxTrustProtection({Future<String?> Function(String? value)? keyring}) : _keyring = keyring ?? _secretTool;

  final Future<String?> Function(String? value) _keyring;
  final _aes = AesGcm.with256bits();
  SecretKey? _key;

  DeviceTrustCipher get cipher => (seal: _seal, open: _open);

  Future<SecretKey> _loadKey({required bool create}) async {
    if (_key case final cached?) return cached;
    final encoded = await _keyring(null);
    if (encoded != null) {
      final bytes = base64Url.decode(encoded);
      if (bytes.length != 32) throw const FormatException('Invalid keyring entry');
      return _key = SecretKey(bytes);
    }
    if (!create) throw const FileSystemException('Missing keyring entry');
    final key = await _aes.newSecretKey();
    await _keyring(base64Url.encode(await key.extractBytes()));
    return _key = key;
  }

  Future<Uint8List> _seal(String scope, Uint8List data) async {
    final box = await _aes.encrypt(data, secretKey: await _loadKey(create: true), aad: utf8.encode(scope));
    return box.concatenation();
  }

  Future<Uint8List> _open(String scope, Uint8List data) async {
    final box = SecretBox.fromConcatenation(data, nonceLength: _aes.nonceLength, macLength: _aes.macAlgorithm.macLength);
    final bytes = await _aes.decrypt(box, secretKey: await _loadKey(create: false), aad: utf8.encode(scope));
    return Uint8List.fromList(bytes);
  }

  /// Pass secrets only through pipes. Missing tools and locked keyrings leave
  /// the application in temporary trust mode.
  static Future<String?> _secretTool(String? value) async {
    final process = await Process.start('/usr/bin/secret-tool', [
      if (value == null) 'lookup' else ...['store', '--label=Punk Stream Hopper pairing key'],
      'application',
      'dev.punk.punkStreamHopper',
      'purpose',
      'device-trust-v3',
    ]);
    final deadline = Timer(const Duration(seconds: 4), () => process.kill(ProcessSignal.sigkill));
    try {
      final output = process.stdout.transform(utf8.decoder).join();
      final errors = process.stderr.fold<bool>(true, (empty, chunk) => empty && chunk.isEmpty);
      if (value != null) process.stdin.write(value);
      final (status, data, quiet, _) = await (process.exitCode, output, errors, process.stdin.close()).wait;
      final result = data.trim();
      if (value == null && status == 1 && quiet && result.isEmpty) return null;
      if (status != 0) throw const FileSystemException('Secret Service unavailable');
      return result;
    } finally {
      deadline.cancel();
    }
  }
}
