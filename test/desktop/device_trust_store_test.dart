import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/desktop/device_trust_store.dart';
import 'package:stream_lan/stream_lan.dart';

void main() {
  group('$DeviceTrustStore', () {
    late Directory installation;
    late File runner;
    late Directory account;

    setUp(() async {
      installation = await Directory.systemTemp.createTemp('punk-trust-');
      account = Directory.fromUri(installation.uri.resolve('account/'));
      runner = File.fromUri(installation.uri.resolve('punk_stream_hopper.exe'));
      await runner.writeAsString('First release');
    });

    tearDown(() async {
      await installation.delete(recursive: true);
    });

    Future<DeviceTrustStore> open() =>
        DeviceTrustStore.open(cipher: _TrustFixture.testCipher, stateDirectory: account, executable: runner, isMacOS: false);

    File dataFile() => File.fromUri(account.uri.resolve('devices/trust.json'));
    File legacyFile(String app) => File.fromUri(installation.uri.resolve('.punk-stream-hopper/$app/trust.json'));

    test('Keeps pairing in memory when the platform has no trust cipher', () async {
      final first = await DeviceTrustStore.open(cipher: null, stateDirectory: account, executable: runner);
      final peer = _TrustFixture.peer(7);
      await first.remember(peer);
      expect(first.find(peer.id)?.name, peer.name);
      expect(first.isPersistent, isFalse);
      expect(installation.listSync(), hasLength(1));
      final second = await DeviceTrustStore.open(cipher: null, stateDirectory: account, executable: runner);
      expect(second.deviceId, isNot(first.deviceId));
      expect(second.find(peer.id), isNull);
    });

    test('Restores the user identity and trusted devices on restart', () async {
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

      final data = dataFile();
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
      expect(reloaded.offlineDevices({other.id}), [(id: mac.id, name: mac.name, platform: 'macos', wakeAddress: '02:11:22:33:44:55')]);
      expect(reloaded.offlineDevices({mac.id, other.id}), isEmpty);
      expect(reloaded.offlineDevices({}), hasLength(2));
      expect(reloaded.find(mac.id)?.key, mac.key);
      expect(await dataFile().readAsString(), isNot(contains('02:11:22:33:44:55')));
    });

    test('Saving a wake address cannot replace a newer pairing key', () async {
      final store = await open();
      final peer = _TrustFixture.peer(7);
      await store.remember(peer);
      final another = await open();
      final key = _TrustFixture.peer(8).key;
      await another.remember((id: peer.id, name: peer.name, platform: 'macos', key: key));
      await store.rememberWake(peer.id, WakeOnLan.parse('02:11:22:33:44:55')!);
      expect((await open()).find(peer.id)?.key, key);
    });

    for (final mac in [false, true]) {
      test('Migrates encrypted v2 identity, peers and wake metadata across an update (macOS=$mac)', () async {
        const bundle = 'Punk%20Stream%20Hopper.app';
        final binary = mac ? File.fromUri(installation.uri.resolve('$bundle/Contents/MacOS/punk_stream_hopper')) : runner;
        await binary.create(recursive: true);
        final id = _TrustFixture.peer(1).id;
        final peer = _TrustFixture.peer(8);
        final payload = utf8.encode(
          jsonEncode({
            'deviceId': id,
            'peers': [
              {'id': peer.id, 'name': peer.name, 'key': base64Url.encode(peer.key), 'wake': '02:11:22:33:44:55'},
            ],
          }),
        );
        final scope = 'a' * 64;
        final legacy = legacyFile(mac ? bundle : 'punk_stream_hopper.exe');
        await legacy.create(recursive: true);
        await legacy.writeAsString(
          jsonEncode({
            'version': 2,
            'executable': {'changed': 123, 'modified': 456, 'size': 789},
            'scope': scope,
            'sealed': base64Url.encode(await _TrustFixture.testTransform(scope, payload)),
          }),
        );
        await binary.writeAsString('New release');
        final migrated = await DeviceTrustStore.open(
          cipher: _TrustFixture.testCipher,
          executable: binary,
          stateDirectory: account,
          isMacOS: mac,
        );
        expect(migrated.deviceId, id);
        expect(migrated.find(peer.id)?.key, peer.key);
        expect(migrated.offlineDevices({}).single.wakeAddress, '02:11:22:33:44:55');
        final envelope = jsonDecode(await dataFile().readAsString()) as Map;
        expect(envelope['version'], 3);
        expect(envelope['scope'], isNot(scope));
        expect(envelope.containsKey('executable'), isFalse);
        await migrated.forget(peer.id);
        final reopened = await DeviceTrustStore.open(
          cipher: _TrustFixture.testCipher,
          executable: binary,
          stateDirectory: account,
          isMacOS: mac,
        );
        expect(reopened.deviceId, id);
        expect(reopened.find(peer.id), isNull, reason: 'Do not import deleted pairings a second time');
      });
    }

    test('Preserves identity and key across binary replacement and relocation', () async {
      final first = await open();
      final peer = _TrustFixture.peer(13);
      await first.remember(peer);
      await runner.writeAsString('Replacement');
      final next = await open();
      expect(next.deviceId, first.deviceId);
      expect(next.find(peer.id)?.key, peer.key);
      final moved = await DeviceTrustStore.open(
        cipher: _TrustFixture.testCipher,
        stateDirectory: account,
        executable: File.fromUri(installation.uri.resolve('another/version.exe')),
      );
      expect(moved.deviceId, first.deviceId);
      expect(moved.find(peer.id)?.key, peer.key);
      final other = await DeviceTrustStore.open(
        cipher: _TrustFixture.testCipher,
        executable: runner,
        stateDirectory: Directory.fromUri(installation.uri.resolve('other/')),
      );
      expect(other.deviceId, isNot(first.deviceId));
      expect(other.find(peer.id), isNull);
    });

    test('Forgetting drops only the selected peer, even after writes by an older instance', () async {
      final first = await open();
      final peer = _TrustFixture.peer(7);
      final saved = _TrustFixture.peer(8);
      await first.remember(peer);
      await first.rememberWake(peer.id, WakeOnLan.parse('02:11:22:33:44:55')!);
      final stale = await open();
      await stale.remember(saved);
      final revoked = first.revocations.first;
      await first.forget(peer.id);
      expect(await revoked, peer.id);
      expect(first.find(peer.id), isNull);
      await stale.rememberWake(peer.id, WakeOnLan.parse('02:11:22:33:44:66')!);
      final reloaded = await open();
      expect(reloaded.deviceId, first.deviceId);
      expect(reloaded.offlineDevices({}).single.id, saved.id);
      expect(reloaded.find(peer.id), isNull);
      await reloaded.remember(peer);
      expect(reloaded.offlineDevices({saved.id}).single.wakeAddress, isNull);
    });

    test('Does not report removal or overwrite an unreadable store', () async {
      final first = await open();
      final peer = _TrustFixture.peer(9);
      await first.remember(peer);
      await dataFile().writeAsString('{"version":');
      await expectLater(first.forget(peer.id), throwsA(isA<FileSystemException>()));
      expect(first.find(peer.id), isNotNull);
      final second = await open();
      expect(second.isPersistent, isFalse);
      expect(await dataFile().readAsString(), '{"version":');
    });

    test('An unavailable key leaves encrypted state intact', () async {
      final first = await open();
      final peer = _TrustFixture.peer(14);
      await first.remember(peer);
      final file = dataFile();
      final ciphertext = await file.readAsString();

      final blocked = await DeviceTrustStore.open(
        cipher: (seal: _TrustFixture.keyUnavailable, open: _TrustFixture.keyUnavailable),
        stateDirectory: account,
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
      final file = legacyFile('punk_stream_hopper.exe');
      await file.create(recursive: true);
      await file.writeAsString(jsonEncode({'version': 1, 'deviceId': _TrustFixture.peer(1).id, 'peers': []}));

      final blocked = await DeviceTrustStore.open(
        cipher: (seal: _TrustFixture.keyUnavailable, open: _TrustFixture.keyUnavailable),
        stateDirectory: account,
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
      await File.fromUri(installation.uri.resolve('account')).writeAsString('Path occupied by file');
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
  static const DeviceTrustCipher testCipher = (seal: testTransform, open: testTransform);

  static LanTrustedPeer peer(int seed) => (
    id: base64Url.encode(List<int>.filled(16, seed)).substring(0, 22),
    name: 'Device $seed',
    platform: 'macos',
    key: List<int>.filled(32, seed),
  );

  static Future<Uint8List> testTransform(String scope, Uint8List payload) async {
    final mask = utf8.encode(scope);
    return Uint8List.fromList([for (var index = 0; index < payload.length; index++) payload[index] ^ mask[index % mask.length]]);
  }

  static Future<Uint8List> keyUnavailable(String scope, Uint8List data) async => throw StateError('Test key unavailable');
}
