import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/desktop/install_trust_store.dart';
import 'package:stream_lan/stream_lan.dart';

void main() {
  group('$InstallTrustStore', () {
    late Directory installation;
    late File runner;

    setUp(() async {
      installation = await Directory.systemTemp.createTemp('punk-trust-');
      runner = File.fromUri(installation.uri.resolve('punk_stream_hopper.exe'));
      await runner.writeAsString('First release');
    });

    tearDown(() async {
      await installation.delete(recursive: true);
    });

    Future<InstallTrustStore> open() => InstallTrustStore.open(cipher: _TrustFixture.testCipher, executable: runner, isMacOS: false);

    File entry(String subpath) => File.fromUri(installation.uri.resolve('.punk-stream-hopper/$subpath'));

    test('Keeps pairing in memory when the platform has no trust cipher', () async {
      final first = await InstallTrustStore.open(cipher: null, executable: runner);
      final peer = _TrustFixture.peer(7);
      await first.remember(peer);
      expect(first.find(peer.id)?.name, peer.name);
      expect(first.isPersistent, isFalse);
      expect(installation.listSync(), hasLength(1));
      final second = await InstallTrustStore.open(cipher: null, executable: runner);
      expect(second.deviceId, isNot(first.deviceId));
      expect(second.find(peer.id), isNull);
    });

    test('Restores identity and trusted devices on restart', () async {
      final first = await open();
      final peer = _TrustFixture.peer(7);
      await first.remember(peer);
      peer.key[0] = 5;

      final second = await open();
      expect(second.isPersistent, isTrue);
      expect(second.deviceId, first.deviceId);
      expect(second.find(peer.id)?.name, peer.name);
      expect(second.find(peer.id)?.key, List<int>.filled(32, 7));
      expect(first.find(peer.id)?.key, List<int>.filled(32, 7));

      final data = entry('punk_stream_hopper.exe/trust.json');
      expect(await data.exists(), isTrue);
      final persisted = await data.readAsString();
      final envelope = jsonDecode(persisted) as Map<String, Object?>;
      final scope = envelope['scope'] as String;
      expect(scope, matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(persisted, isNot(contains(first.deviceId)));
      expect(persisted, isNot(contains(peer.id)));
      expect(persisted, isNot(contains(peer.name)));
      final decoded = latin1.decode(base64Url.decode(envelope['sealed'] as String));
      expect(decoded, isNot(contains(base64Url.encode(List<int>.filled(32, 7)))));
      if (!Platform.isWindows) {
        expect((await data.stat()).mode & 0x3f, 0);
        expect((await data.parent.stat()).mode & 0x3f, 0);
        expect((await data.parent.parent.stat()).mode & 0x3f, 0);
      }
    });

    test('Offline cards and optional adapter survive restart without duplicating live devices', () async {
      final first = await open();
      final mac = _TrustFixture.peer(7);
      final other = _TrustFixture.peer(8);
      await first.remember(mac);
      await first.remember(other);
      expect(first.offlineDevices({other.id}).single.wakeAddress, isNull);
      await first.rememberWake(mac.id, WakeOnLan.parse('02:11:22:33:44:55')!);
      await first.learnWake(mac.id, WakeOnLan.parse('02:11:22:33:44:66')!);

      final reloaded = await open();
      expect(reloaded.offlineDevices({other.id}), [(id: mac.id, name: mac.name, wakeAddress: '02:11:22:33:44:55')]);
      expect(reloaded.offlineDevices({mac.id, other.id}), isEmpty);
      expect(reloaded.offlineDevices({}), hasLength(2));
      expect(reloaded.find(mac.id)?.key, mac.key);
      expect(await entry('punk_stream_hopper.exe/trust.json').readAsString(), isNot(contains('02:11:22:33:44:55')));
    });

    test('Saving a wake address cannot replace a newer pairing key', () async {
      final store = await open();
      final peer = _TrustFixture.peer(7);
      await store.remember(peer);
      final another = await open();
      final key = _TrustFixture.peer(8).key;
      await another.remember((id: peer.id, name: peer.name, key: key));
      await store.rememberWake(peer.id, WakeOnLan.parse('02:11:22:33:44:55')!);
      expect((await open()).find(peer.id)?.key, key);
    });

    test('A new version beside the app bundle gets a fresh identity', () async {
      final macRunner = File.fromUri(installation.uri.resolve('Punk%20Stream%20Hopper.app/Contents/MacOS/punk_stream_hopper'));
      await macRunner.create(recursive: true);
      await macRunner.writeAsString('First release');
      final first = await InstallTrustStore.open(cipher: _TrustFixture.testCipher, executable: macRunner, isMacOS: true);
      final peer = _TrustFixture.peer(8);
      await first.remember(peer);
      expect(await entry('Punk%20Stream%20Hopper.app/trust.json').exists(), isTrue);

      await macRunner.writeAsString('Reinstalled application bundle');
      final second = await InstallTrustStore.open(cipher: _TrustFixture.testCipher, executable: macRunner, isMacOS: true);
      expect(second.deviceId, isNot(first.deviceId));
      expect(second.isPersistent, isTrue);
      expect(second.find(peer.id), isNull);
      await first.remember(peer);
      expect(first.isPersistent, isFalse);
      final reopened = await InstallTrustStore.open(cipher: _TrustFixture.testCipher, executable: macRunner, isMacOS: true);
      expect(reopened.deviceId, second.deviceId);
      expect(reopened.find(peer.id), isNull);
    });

    test('Overwriting with matching size and modification time resets trust', () async {
      final modified = DateTime.utc(2025);
      await runner.setLastModified(modified);
      final first = await open();
      final peer = _TrustFixture.peer(13);
      await first.remember(peer);
      final trustFile = entry('punk_stream_hopper.exe/trust.json');
      final oldScope = (jsonDecode(await trustFile.readAsString()) as Map)['scope'];

      final bytes = await runner.readAsBytes();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await runner.writeAsBytes(bytes, flush: true);
      await runner.setLastModified(modified);
      expect((await runner.lastModified()).isAtSameMomentAs(modified), isTrue);

      final second = await open();
      expect(second.isPersistent, isTrue);
      expect(second.deviceId, isNot(first.deviceId));
      expect(second.find(peer.id), isNull);
      final newScope = (jsonDecode(await trustFile.readAsString()) as Map)['scope'];
      expect(newScope, isNot(oldScope));
    });

    test('Replaces corrupted storage with a valid state', () async {
      final first = await open();
      final peer = _TrustFixture.peer(9);
      await first.remember(peer);
      await entry('punk_stream_hopper.exe/trust.json').writeAsString('{"version":');

      final second = await open();
      expect(second.isPersistent, isTrue);
      expect(second.deviceId, isNot(first.deviceId));
      expect(second.find(peer.id), isNull);
      final reopened = await open();
      expect(reopened.deviceId, second.deviceId);
    });

    test('An unavailable key leaves encrypted state intact', () async {
      final first = await open();
      final peer = _TrustFixture.peer(14);
      await first.remember(peer);
      final file = entry('punk_stream_hopper.exe/trust.json');
      final ciphertext = await file.readAsString();

      final blocked = await InstallTrustStore.open(
        cipher: (seal: _TrustFixture.keyUnavailable, open: _TrustFixture.keyUnavailable),
        executable: runner,
        isMacOS: false,
      );
      expect(blocked.isPersistent, isFalse);
      expect(blocked.find(peer.id), isNull);
      final pending = _TrustFixture.peer(15);
      await blocked.remember(pending);
      expect(blocked.find(pending.id)?.key, pending.key);
      expect(await file.readAsString(), ciphertext);

      final restored = await open();
      expect(restored.deviceId, first.deviceId);
      expect(restored.find(peer.id)?.key, peer.key);
      expect(restored.find(pending.id), isNull);
    });

    test('Removes legacy plaintext even when the key is unavailable', () async {
      final first = await open();
      final file = entry('punk_stream_hopper.exe/trust.json');
      await file.writeAsString(jsonEncode({'version': 1, 'deviceId': first.deviceId, 'peers': []}));

      final blocked = await InstallTrustStore.open(
        cipher: (seal: _TrustFixture.keyUnavailable, open: _TrustFixture.keyUnavailable),
        executable: runner,
        isMacOS: false,
      );
      expect(blocked.isPersistent, isFalse);
      expect(await file.exists(), isFalse);
    });

    test('Preserves both instances of concurrent updates', () async {
      final [first, second] = await Future.wait([open(), open()]);
      expect(first.deviceId, second.deviceId);
      final left = _TrustFixture.peer(10);
      final right = _TrustFixture.peer(11);
      await Future.wait([first.remember(left), second.remember(right)]);

      final reopened = await open();
      expect(reopened.find(left.id)?.key, left.key);
      expect(reopened.find(right.id)?.key, right.key);
    });

    test('Keeps trust in memory when persistence is unavailable', () async {
      await File.fromUri(installation.uri.resolve('.punk-stream-hopper')).writeAsString('Path occupied by file');
      final first = await open();
      final peer = _TrustFixture.peer(12);
      await first.remember(peer);
      expect(first.isPersistent, isFalse);
      expect(first.find(peer.id)?.key, peer.key);

      final second = await open();
      expect(second.deviceId, isNot(first.deviceId));
      expect(second.find(peer.id), isNull);
    });
  });
}

abstract final class _TrustFixture {
  static const InstallTrustCipher testCipher = (seal: testTransform, open: testTransform);

  static LanTrustedPeer peer(int seed) =>
      (id: base64Url.encode(List<int>.filled(16, seed)).substring(0, 22), name: 'Device $seed', key: List<int>.filled(32, seed));

  static Future<Uint8List> testTransform(String scope, Uint8List payload) async {
    final mask = utf8.encode(scope);
    return Uint8List.fromList([for (var index = 0; index < payload.length; index++) payload[index] ^ mask[index % mask.length]]);
  }

  static Future<Uint8List> keyUnavailable(String scope, Uint8List data) async => throw StateError('Test key unavailable');
}
