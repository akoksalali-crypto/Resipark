import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart' show GlobalCupertinoLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'core/backend_launcher.dart';
import 'core/config.dart';
import 'core/theme.dart';
import 'screens/residence/residence_screen.dart';
import 'state/parking_provider.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppConfig.load();
  unawaited(BackendLauncher.ensureLocalBackendRunning());
  AppColors.apply(AppTheme.byId(AppConfig.themeId));
  runApp(const ResiparkApp());
}

class ResiparkApp extends StatelessWidget {
  const ResiparkApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (_) => ParkingProvider()..init(),
      child: Selector<ParkingProvider, String>(
        selector: (_, p) => p.activeTheme.id,
        child: const ResidenceScreen(),
        builder: (context, activeThemeId, child) {
          final themePreset = AppTheme.byId(activeThemeId);
          AppColors.apply(themePreset);
          return MaterialApp(
            title: 'Resipark - Site & Rezidans Giriş-Çıkış Yönetimi',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.build(themePreset),
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [
              Locale('tr', 'TR'),
              Locale('en', 'US'),
            ],
            locale: const Locale('tr', 'TR'),
            home: child,
          );
        },
      ),
    );
  }
}
