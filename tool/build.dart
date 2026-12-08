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
    await _run(
      flutter.path,
      ['build', target, '--release'],
      project.path,
      batch: Platform.isWindows,
    );
    await _package(target, project);
  } on Object catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  }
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
      final app = Directory.fromUri(
        project.uri.resolve(
          'build/macos/Build/Products/Release/punk_stream_hopper.app/',
        ),
      );
      await _run('/usr/bin/ditto', [
        '-c',
        '-k',
        '--sequesterRsrc',
        '--keepParent',
        app.path,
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
