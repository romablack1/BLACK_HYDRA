import 'package:flutter/material.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/main.dart';
import 'package:black_hydra/screens/home_screen.dart';
import 'package:black_hydra/screens/pin_gate.dart';

import '../support/fake_app_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'application switches from PIN gate to home and back when locked',
    (tester) async {
      final storage = FakeAppStorageForWidgetTests();
      addTearDown(storage.dispose);

      await tester.pumpWidget(BlackHydraApp(storage: storage));
      await tester.pump();

      expect(find.byType(PinGateScreen), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);

      const password = 'hydra-master-123';
      await tester.enterText(find.byType(TextField).at(0), password);
      await tester.enterText(find.byType(TextField).at(1), password);
      await tester.tap(find.text('Создать хранилище'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(storage.isUnlocked, isTrue);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(PinGateScreen), findsNothing);

      storage.lock();
      await tester.pump();

      expect(find.byType(PinGateScreen), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);
    },
  );
}
