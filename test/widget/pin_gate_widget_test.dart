import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/screens/pin_gate.dart';
import 'package:black_hydra/services/app_storage.dart';

import '../support/fake_app_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PinGateScreen widget and unlock behavior', () {
    late AppStorage storage;

    setUp(() {
      storage = FakeAppStorageForWidgetTests();
    });

    tearDown(() {
      storage.dispose();
    });

    testWidgets(
      'mismatched setup passwords display an error and do not create a vault',
      (tester) async {
        var unlocked = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: PinGateScreen(storage: storage, onUnlocked: () => unlocked++),
          ),
        );

        expect(find.text('Создай защиту приложения'), findsOneWidget);
        expect(find.byType(TextField), findsNWidgets(2));

        await tester.enterText(find.byType(TextField).at(0), 'master-pass-123');
        await tester.enterText(
          find.byType(TextField).at(1),
          'different-pass-123',
        );
        await tester.tap(find.text('Создать хранилище'));
        await tester.pumpAndSettle();

        expect(find.text('PIN и подтверждение не совпадают.'), findsOneWidget);
        expect(storage.hasPin, isFalse);
        expect(storage.isUnlocked, isFalse);
        expect(unlocked, 0);
      },
    );

    testWidgets('matching setup passwords create and unlock the vault', (
      tester,
    ) async {
      var unlocked = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: PinGateScreen(storage: storage, onUnlocked: () => unlocked++),
        ),
      );

      const password = 'master-pass-123';
      await tester.enterText(find.byType(TextField).at(0), password);
      await tester.enterText(find.byType(TextField).at(1), password);
      await tester.tap(find.text('Создать хранилище'));
      await tester.pumpAndSettle();

      expect(storage.hasPin, isTrue);
      expect(storage.isUnlocked, isTrue);
      expect(unlocked, 1);
    });

    testWidgets('wrong password does not unlock an existing vault', (
      tester,
    ) async {
      await storage.createPin('correct-master-password');
      storage.lock();
      var unlocked = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: PinGateScreen(storage: storage, onUnlocked: () => unlocked++),
        ),
      );

      expect(find.text('Хранилище заблокировано'), findsOneWidget);
      await tester.enterText(
        find.byType(TextField).at(0),
        'incorrect-password',
      );
      await tester.tap(find.text('Разблокировать'));
      await tester.pumpAndSettle();

      expect(find.text('Неверный PIN или мастер-пароль.'), findsOneWidget);
      expect(storage.isUnlocked, isFalse);
      expect(unlocked, 0);
    });
  });
}
