import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:punk_stream_hopper/desktop/install_trust_store.dart';
import 'package:stream_lan/stream_lan.dart';

LanTrustedPeer _peer(int seed) => (
  id: base64Url.encode(List<int>.filled(16, seed)).substring(0, 22),
  name: 'Устройство $seed',
  key: List<int>.filled(32, seed),
);

Future<Uint8List> _testTransform(String scope, Uint8List payload) async {
  final mask = utf8.encode(scope);
  return Uint8List.fromList([
    for (var index = 0; index < payload.length; index++)
      payload[index] ^ mask[index % mask.length],
  ]);
}

const InstallTrustCipher _testCipher = (
  seal: _testTransform,
  open: _testTransform,
);

Future<Uint8List> _keyUnavailable(String scope, Uint8List data) async =>
    throw StateError('Test key unavailable');

void main() {
  late Directory installation;
  late File runner;

  setUp(() async {
    installation = await Directory.systemTemp.createTemp('punk-trust-');
    runner = File.fromUri(installation.uri.resolve('punk_stream_hopper.exe'));
    await runner.writeAsString('Первый выпуск');
  });

  tearDown(() async {
    await installation.delete(recursive: true);
  });

  Future<InstallTrustStore> open() => InstallTrustStore.open(
    cipher: _testCipher,
    executable: runner,
    isMacOS: false,
  );

  File entry(String subpath) =>
      File.fromUri(installation.uri.resolve('.punk-stream-hopper/$subpath'));

  test(
    'Повторный запуск сохраняет идентификатор и доверенные устройства',
    () async {
      final first = await open();
      final peer = _peer(7);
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
      final decoded = latin1.decode(
        base64Url.decode(envelope['sealed'] as String),
      );
      expect(
        decoded,
        isNot(contains(base64Url.encode(List<int>.filled(32, 7)))),
      );
      if (!Platform.isWindows) {
        expect((await data.stat()).mode & 0x3f, 0);
        expect((await data.parent.stat()).mode & 0x3f, 0);
        expect((await data.parent.parent.stat()).mode & 0x3f, 0);
      }
    },
  );

  test('Новая версия рядом с .app получает новый идентификатор без старого доверия', () async {
    final macRunner = File.fromUri(
      installation.uri.resolve(
        'Punk%20Stream.app/Contents/MacOS/punk_stream_hopper',
      ),
    );
    await macRunner.create(recursive: true);
    await macRunner.writeAsString('Первый выпуск');
    final first = await InstallTrustStore.open(
      cipher: _testCipher,
      executable: macRunner,
      isMacOS: true,
    );
    final peer = _peer(8);
    await first.remember(peer);
    expect(await entry('Punk%20Stream.app/trust.json').exists(), isTrue);

    await macRunner.writeAsString('Переустановленный пакет приложения');
    final second = await InstallTrustStore.open(
      cipher: _testCipher,
      executable: macRunner,
      isMacOS: true,
    );
    expect(second.deviceId, isNot(first.deviceId));
    expect(second.isPersistent, isTrue);
    expect(second.find(peer.id), isNull);
    await first.remember(peer);
    expect(first.isPersistent, isFalse);
    final reopened = await InstallTrustStore.open(
      cipher: _testCipher,
      executable: macRunner,
      isMacOS: true,
    );
    expect(reopened.deviceId, second.deviceId);
    expect(reopened.find(peer.id), isNull);
  });

  test(
    'Перезапись с прежним размером и временем правки сбрасывает доверие',
    () async {
      final modified = DateTime.utc(2025);
      await runner.setLastModified(modified);
      final first = await open();
      final peer = _peer(13);
      await first.remember(peer);
      final trustFile = entry('punk_stream_hopper.exe/trust.json');
      final oldScope =
          (jsonDecode(await trustFile.readAsString()) as Map)['scope'];

      final bytes = await runner.readAsBytes();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await runner.writeAsBytes(bytes, flush: true);
      await runner.setLastModified(modified);
      expect((await runner.lastModified()).isAtSameMomentAs(modified), isTrue);

      final second = await open();
      expect(second.isPersistent, isTrue);
      expect(second.deviceId, isNot(first.deviceId));
      expect(second.find(peer.id), isNull);
      final newScope =
          (jsonDecode(await trustFile.readAsString()) as Map)['scope'];
      expect(newScope, isNot(oldScope));
    },
  );

  test('Повреждённое хранилище заменяется корректным состоянием', () async {
    final first = await open();
    final peer = _peer(9);
    await first.remember(peer);
    await entry('punk_stream_hopper.exe/trust.json')
        .writeAsString('{"version":');

    final second = await open();
    expect(second.isPersistent, isTrue);
    expect(second.deviceId, isNot(first.deviceId));
    expect(second.find(peer.id), isNull);
    final reopened = await open();
    expect(reopened.deviceId, second.deviceId);
  });

  test(
    'Недоступный ключ не заменяет действующее зашифрованное состояние',
    () async {
      final first = await open();
      final peer = _peer(14);
      await first.remember(peer);
      final file = entry('punk_stream_hopper.exe/trust.json');
      final ciphertext = await file.readAsString();

      final blocked = await InstallTrustStore.open(
        cipher: (seal: _keyUnavailable, open: _keyUnavailable),
        executable: runner,
        isMacOS: false,
      );
      expect(blocked.isPersistent, isFalse);
      expect(blocked.find(peer.id), isNull);
      final pending = _peer(15);
      await blocked.remember(pending);
      expect(blocked.find(pending.id)?.key, pending.key);
      expect(await file.readAsString(), ciphertext);

      final restored = await open();
      expect(restored.deviceId, first.deviceId);
      expect(restored.find(peer.id)?.key, peer.key);
      expect(restored.find(pending.id), isNull);
    },
  );

  test(
    'Открытый файл прошлой версии удаляется даже при недоступном ключе',
    () async {
      final first = await open();
      final file = entry('punk_stream_hopper.exe/trust.json');
      await file.writeAsString(
        jsonEncode({'version': 1, 'deviceId': first.deviceId, 'peers': []}),
      );

      final blocked = await InstallTrustStore.open(
        cipher: (seal: _keyUnavailable, open: _keyUnavailable),
        executable: runner,
        isMacOS: false,
      );
      expect(blocked.isPersistent, isFalse);
      expect(await file.exists(), isFalse);
    },
  );

  test('Параллельные обновления сохраняют записи обоих экземпляров', () async {
    final [first, second] = await Future.wait([open(), open()]);
    expect(first.deviceId, second.deviceId);
    final left = _peer(10);
    final right = _peer(11);
    await Future.wait([first.remember(left), second.remember(right)]);

    final reopened = await open();
    expect(reopened.find(left.id)?.key, left.key);
    expect(reopened.find(right.id)?.key, right.key);
  });

  test(
    'При невозможности записи доверие доступно до завершения процесса',
    () async {
      await File.fromUri(installation.uri.resolve('.punk-stream-hopper'))
          .writeAsString('Путь занят файлом');
      final first = await open();
      final peer = _peer(12);
      await first.remember(peer);
      expect(first.isPersistent, isFalse);
      expect(first.find(peer.id)?.key, peer.key);

      final second = await open();
      expect(second.deviceId, isNot(first.deviceId));
      expect(second.find(peer.id), isNull);
    },
  );
}
