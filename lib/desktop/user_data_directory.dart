import 'dart:io';

/// Per-user storage shared by PSH versions on this computer.
Directory? userDataDirectory() {
  final environment = Platform.environment;
  final home = environment['HOME'];
  final config = environment['XDG_CONFIG_HOME'];
  final base = switch (Platform.operatingSystem) {
    'windows' => environment['LOCALAPPDATA'],
    'macos' when home != null => '$home/Library/Application Support',
    'linux' when config != null && Directory(config).isAbsolute => config,
    'linux' when home != null => '$home/.config',
    _ => null,
  };
  if (base == null || base.isEmpty || !Directory(base).isAbsolute) return null;
  return Directory('$base/PSH');
}
