import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/widgets/keyboard_panel.dart';

void main() {
  group('KeyboardPanel widget interactions', () {
    testWidgets('renders remote special keys and active modifier state', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: KeyboardPanel(
              latchedModifiers: const {'Ctrl'},
              onKey: (_) async {},
              onSendText: (_) async {},
              onClose: () {},
            ),
          ),
        ),
      );

      expect(find.text('ПК-КЛАВИАТУРА · NATIVE INPUT'), findsOneWidget);
      expect(find.text('Esc'), findsOneWidget);
      expect(find.text('Ctrl'), findsOneWidget);
      expect(
        find.text('Активно: Ctrl · следующее нажатие завершит сочетание.'),
        findsOneWidget,
      );
    });

    testWidgets('function-key toggle reveals F1 through F12', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: KeyboardPanel(
              latchedModifiers: const {},
              onKey: (_) async {},
              onSendText: (_) async {},
              onClose: () {},
            ),
          ),
        ),
      );

      expect(find.text('F1'), findsNothing);
      await tester.tap(find.text('F1–F12 ▼'));
      await tester.pump();

      for (var index = 1; index <= 12; index++) {
        expect(find.text('F$index'), findsOneWidget);
      }

      await tester.tap(find.text('F1–F12 ▲'));
      await tester.pump();
      expect(find.text('F1'), findsNothing);
    });

    testWidgets('tapping a virtual key calls onKey with the exact key model', (
      tester,
    ) async {
      final received = <VirtualKey>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: KeyboardPanel(
              latchedModifiers: const {},
              onKey: (key) async => received.add(key),
              onSendText: (_) async {},
              onClose: () {},
            ),
          ),
        ),
      );

      await tester.tap(find.text('Ctrl'));
      await tester.pumpAndSettle();

      expect(received, hasLength(1));
      expect(received.single.label, 'Ctrl');
      expect(received.single.keyValue, 'Ctrl');
      expect(received.single.code, 'ControlLeft');
      expect(received.single.keyCode, 17);
      expect(received.single.modifier, isTrue);
    });

    testWidgets(
      'send button forwards the text and clears the input after success',
      (tester) async {
        final received = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: KeyboardPanel(
                latchedModifiers: const {},
                onKey: (_) async {},
                onSendText: (value) async => received.add(value),
                onClose: () {},
              ),
            ),
          ),
        );

        await tester.enterText(find.byType(TextField), 'hello from keyboard');
        await tester.tap(find.byTooltip('Отправить текст на ПК'));
        await tester.pumpAndSettle();

        expect(received, ['hello from keyboard']);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty,
        );
      },
    );

    testWidgets('empty text is not sent and close callback is invoked', (
      tester,
    ) async {
      final received = <String>[];
      var closeCount = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: KeyboardPanel(
              latchedModifiers: const {},
              onKey: (_) async {},
              onSendText: (value) async => received.add(value),
              onClose: () => closeCount++,
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('Отправить текст на ПК'));
      await tester.pumpAndSettle();
      expect(received, isEmpty);

      await tester.tap(find.byTooltip('Свернуть клавиатуру'));
      await tester.pumpAndSettle();
      expect(closeCount, 1);
    });
  });
}
