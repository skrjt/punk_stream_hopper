import 'package:material_ui/material_ui.dart';

import '../desktop/desktop_controller.dart';
import '../l10n/generated/app_localizations.dart';
import '../l10n/strings.dart';
import 'desktop_page.dart' show DesktopPage;

/// Application theme and entry point for the desktop workspace.
class PunkStreamApp extends StatefulWidget {
  const PunkStreamApp({required this.controller, this.initialLanguage, this.onLanguageChanged, super.key});

  /// Session state shared by the workspace and viewer.
  final DesktopController controller;

  /// Saved language code or null to follow the system.
  final String? initialLanguage;

  /// Persists language changes across launches.
  final ValueChanged<String?>? onLanguageChanged;

  @override
  State<PunkStreamApp> createState() => _PunkStreamAppState();
}

/// Applies language changes without replacing the session controller.
class _PunkStreamAppState extends State<PunkStreamApp> {
  /// Explicit selection or null to use the system language.
  late String? _language = widget.initialLanguage;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Punk Stream Hopper',
    locale: _language == null ? null : Locale(_language!),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      brightness: Brightness.dark,
      colorScheme: const ColorScheme.dark(
        primary: Color(0xFFD8BCFF),
        onPrimary: Color(0xFF2A1346),
        surface: Color(0xFF181623),
        onSurface: Color(0xFFF9F2FF),
        surfaceContainerHighest: Color(0xFF242031),
        onSurfaceVariant: Color(0xFFBEB5CC),
        outline: Color(0xFF5C526C),
        outlineVariant: Color(0xFF3A3449),
        error: Color(0xFFFFB4AB),
      ),
      fontFamily: 'Segoe UI',
      scaffoldBackgroundColor: const Color(0xFF100E19),
      filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(minimumSize: const Size(88, 46))),
      outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(minimumSize: const Size(88, 44))),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: const Color(0xFF14111E),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(13)),
      ),
    ),
    home: DesktopPage(
      controller: widget.controller,
      languageMenu: Builder(
        builder: (context) => PopupMenuButton<String>(
          tooltip: context.strings.language,
          icon: const Icon(Icons.language),
          initialValue: _language ?? 'system',
          onSelected: (value) {
            setState(() => _language = value == 'system' ? null : value);
            widget.onLanguageChanged?.call(_language);
          },
          itemBuilder: (context) => [
            PopupMenuItem(value: 'system', child: Text(context.strings.systemLanguage)),
            for (final locale in AppLocalizations.supportedLocales)
              PopupMenuItem(value: locale.languageCode, child: Text(lookupAppLocalizations(locale).languageName)),
          ],
        ),
      ),
    ),
  );
}
