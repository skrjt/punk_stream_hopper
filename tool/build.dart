import 'dart:ffi';
import 'dart:io';

Future<void> main(List<String> arguments) async {
  try {
    final target = selectBuildTarget(arguments, Platform.operatingSystem);
    final project = File.fromUri(Platform.script).parent.parent;
    final sdkBin = File(Platform.resolvedExecutable)
        .parent
        .parent
        .parent
        .parent;
    final flutterName = Platform.isWindows ? 'flutter.bat' : 'flutter';
    final flutter = File.fromUri(sdkBin.uri.resolve(flutterName));
    if (!flutter.existsSync()) {
      throw StateError(
        'Запустите скрипт через Dart из Flutter SDK, например fvm dart run tool/build.dart',
      );
    }
    final signingFile = File.fromUri(
      project.uri.resolve('.punk-macos-signing-identity'),
    );
    final identity = target == 'macos'
        ? await _macSigningIdentity(signingFile)
        : null;
    await _run(
      flutter.path,
      ['build', target, '--release'],
      project.path,
      batch: Platform.isWindows,
    );
    if (target == 'macos') {
      if (identity != null) {
        await _signMacApp(project, identity);
        await signingFile.writeAsString('$identity\n', flush: true);
      } else {
        stderr.writeln(
          'Сборка macOS с временной подписью. Для сохранения разрешений '
          'добавьте сертификат Apple Development или Developer ID Application.',
        );
      }
    }
    await _package(target, project);
  } on Object catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  }
}

const _macSigningVariable = 'PUNK_MACOS_SIGNING_IDENTITY';

Future<String?> _macSigningIdentity(File signingFile) async {
  final result = await Process.run('/usr/bin/security', [
    'find-identity',
    '-v',
    '-p',
    'codesigning',
  ]);
  if (result.exitCode != 0) {
    throw StateError(
      'Не удалось прочитать сертификаты подписи в Связке ключей',
    );
  }
  final pinned = await signingFile.exists()
      ? await signingFile.readAsString()
      : null;
  return selectMacSigningIdentity(
    result.stdout as String,
    preferred: Platform.environment[_macSigningVariable] ?? pinned,
  );
}

/// Возвращает отпечаток действующего сертификата Apple из вывода security.
String? selectMacSigningIdentity(String available, {String? preferred}) {
  final identities = RegExp(
    r'^\s*\d+\) ([0-9A-Fa-f]{40}) "((?:Apple Development|Developer ID Application): [^"\n]+)"',
    multiLine: true,
  ).allMatches(available);
  final selection = preferred?.trim();
  final matches = {
    for (final identity in identities)
      if (selection == null ||
          selection == identity.group(2) ||
          selection.toUpperCase() == identity.group(1)!.toUpperCase())
        identity.group(1)!.toUpperCase(),
  };
  if (matches.length == 1) return matches.single;
  if (matches.isEmpty && selection == null) return null;
  if (matches.isEmpty) {
    throw StateError(
      'Закреплённый сертификат подписи macOS недоступен. '
      'Проверьте Связку ключей или укажите $_macSigningVariable.',
    );
  }
  throw StateError(
    'Найдено несколько сертификатов подписи macOS. '
    'Укажите отпечаток нужного в $_macSigningVariable.',
  );
}

Directory _macApp(Directory project) => Directory.fromUri(
  project.uri.resolve(
    'build/macos/Build/Products/Release/punk_stream_hopper.app/',
  ),
);

Future<void> _signMacApp(Directory project, String identity) async {
  final app = _macApp(project).path;
  const codesign = '/usr/bin/codesign';
  await _run(codesign, [
    '--force',
    '--sign',
    identity,
    '--timestamp=none',
    '--entitlements',
    'macos/Runner/Release.entitlements',
    app,
  ], project.path);
  await _run(codesign, [
    '--verify',
    '--strict',
    '-R',
    '=anchor apple generic',
    app,
  ], project.path);
  await _run(codesign, ['--verify', '--deep', '--strict', app], project.path);
}

/// Выбирает цель сборки, которую умеет собирать текущий компьютер
String selectBuildTarget(List<String> arguments, String host) {
  if (arguments.length > 1) {
    throw const FormatException(
      'Использование: dart run tool/build.dart [windows|macos]',
    );
  }
  final target = arguments.firstOrNull ?? host;
  if (target != 'windows' && target != 'macos') {
    throw const FormatException('Допустимые цели сборки: windows, macos');
  }
  if (host != target) {
    throw StateError(
      'Для сборки $target запустите скрипт на компьютере с $target',
    );
  }
  return target;
}

Future<void> _package(String target, Directory project) async {
  final output = Directory.fromUri(project.uri.resolve('dist/'));
  await output.create(recursive: true);
  final staging = await output.createTemp('.packaging-');
  final bundle = File.fromUri(
    staging.uri.resolve('punk_stream_hopper-$target.zip'),
  );
  try {
    if (target == 'windows') {
      final arch = Abi.current() == Abi.windowsArm64 ? 'arm64' : 'x64';
      final release = Directory.fromUri(
        project.uri.resolve('build/windows/$arch/runner/Release/'),
      );
      final tar = '${Platform.environment['SystemRoot']}\\System32\\tar.exe';
      await _run(tar, [
        '-a',
        '-cf',
        bundle.path,
        '--exclude=.punk-stream-hopper',
        '--exclude=./.punk-stream-hopper',
        '-C',
        release.path,
        '.',
      ], project.path);
    } else {
      await _run('/usr/bin/ditto', [
        '-c',
        '-k',
        '--sequesterRsrc',
        '--keepParent',
        _macApp(project).path,
        bundle.path,
      ], project.path);
    }
    final release = File.fromUri(
      output.uri.resolve(bundle.uri.pathSegments.last),
    );
    await bundle.rename(release.path);
    stdout.writeln('Архив: ${release.path}');
  } finally {
    if (bundle.existsSync()) await bundle.delete();
    await staging.delete();
  }
}

Future<void> _run(
  String executable,
  List<String> arguments,
  String workingDirectory, {
  bool batch = false,
}) async {
  final process = await Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    runInShell: batch,
    mode: ProcessStartMode.inheritStdio,
  );
  final code = await process.exitCode;
  if (code != 0) {
    throw ProcessException(
      executable,
      arguments,
      'Команда завершилась с ошибкой',
      code,
    );
  }
}
