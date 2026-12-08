import 'package:material_ui/material_ui.dart';

import 'desktop_controller.dart';
import 'desktop_page.dart' show DesktopPage;

class PunkStreamApp extends StatelessWidget {
  const PunkStreamApp({required this.controller, super.key});

  final DesktopController controller;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Punk Stream Hopper',
    locale: const Locale('ru'),
    supportedLocales: const [Locale('ru')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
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
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(minimumSize: const Size(88, 46)),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(minimumSize: const Size(88, 44)),
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: const Color(0xFF14111E),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(13)),
      ),
    ),
    home: DesktopPage(controller: controller),
  );
}
