import 'dart:io';

import 'package:synchronized/synchronized.dart';

/// Stores the interface language in the current user's application data.
final class LanguagePreference {
  LanguagePreference(this._file);

  factory LanguagePreference.forUser() {
    final environment = Platform.environment;
    final home = environment['HOME'];
    final directory = switch (Platform.operatingSystem) {
      'windows' => environment['LOCALAPPDATA'],
      'macos' when home != null => '$home/Library/Application Support',
      'linux' => environment['XDG_CONFIG_HOME'] ?? (home == null ? null : '$home/.config'),
      _ => null,
    };
    return LanguagePreference(directory == null || directory.isEmpty ? null : File('$directory/PSH/language'));
  }

  /// Optional per-user setting, independent of pairing credentials.
  final File? _file;

  /// Preserves the order of rapid selection changes.
  final _writes = Lock();

  /// Returns a supported language code or null to follow the system.
  Future<String?> read() async {
    final file = _file;
    if (file == null) return null;
    try {
      final code = await file.readAsString();
      return code == 'ru' || code == 'en' ? code : null;
    } on FileSystemException {
      return null;
    }
  }

  /// Saves the choice when storage is writable. Null restores system selection.
  Future<void> save(String? code) => _writes.synchronized(() async {
    final file = _file;
    if (file == null) return;
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString(code ?? 'system');
    } on FileSystemException {
      // The selected language remains available for this session.
    }
  });
}
