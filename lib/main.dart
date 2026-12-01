import 'package:flutter/material.dart';

import 'screens/home_screen.dart';
import 'screens/pin_gate.dart';
import 'services/app_storage.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final storage = AppStorage();
  await storage.initialize();
  runApp(BlackHydraApp(storage: storage));
}

class BlackHydraApp extends StatelessWidget {
  const BlackHydraApp({super.key, required this.storage});
  final AppStorage storage;

  @override
  Widget build(BuildContext context) {
    const violet = Color(0xFF9D4EDD);
    final colorScheme = ColorScheme.fromSeed(
      seedColor: violet,
      brightness: Brightness.dark,
      primary: const Color(0xFFB36BFF),
      secondary: const Color(0xFF7B2CBF),
      surface: const Color(0xFF15121C),
      error: const Color(0xFFFF6B81),
    );

    return AnimatedBuilder(
      animation: storage,
      builder: (context, _) => MaterialApp(
        title: 'BLACK HYDRA',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          colorScheme: colorScheme,
          scaffoldBackgroundColor: const Color(0xFF0A0A0F),
          appBarTheme: const AppBarTheme(
            backgroundColor: Color(0xFF0D0B13),
            surfaceTintColor: Colors.transparent,
            centerTitle: false,
          ),
          cardTheme: CardThemeData(
            color: const Color(0xFF15121C),
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: const BorderSide(color: Color(0xFF352544)),
            ),
          ),
          inputDecorationTheme: InputDecorationTheme(
            filled: true,
            fillColor: const Color(0xFF17131F),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(13)),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(13),
              borderSide: const BorderSide(color: Color(0xFF433153)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(13),
              borderSide: const BorderSide(color: Color(0xFFB36BFF), width: 1.5),
            ),
          ),
          filledButtonTheme: FilledButtonThemeData(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF7B2CBF),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            ),
          ),
          navigationBarTheme: const NavigationBarThemeData(
            backgroundColor: Color(0xFF100D16),
            indicatorColor: Color(0xFF43245F),
          ),
        ),
        home: storage.isUnlocked
            ? HomeScreen(storage: storage)
            : PinGateScreen(storage: storage, onUnlocked: () {}),
      ),
    );
  }
}
