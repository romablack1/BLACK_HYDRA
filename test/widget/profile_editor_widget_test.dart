import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:black_hydra/models/connection_profile.dart';
import 'package:black_hydra/screens/profile_editor.dart';

class _DialogResult {
  ProfileEditResult? value;
}

Future<void> _openEditor(
  WidgetTester tester,
  _DialogResult result, {
  ConnectionProfile? profile,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              result.value = await showDialog<ProfileEditResult>(
                context: context,
                builder: (_) => ProfileEditorDialog(profile: profile),
              );
            },
            child: const Text('OPEN_PROFILE_EDITOR'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('OPEN_PROFILE_EDITOR'));
  await tester.pumpAndSettle();
}

void main() {
  group('ProfileEditorDialog widget behavior', () {
    testWidgets(
      'valid form returns the entered profile and explicit portal token',
      (tester) async {
        final result = _DialogResult();
        await _openEditor(tester, result);

        await tester.enterText(
          find.byType(TextFormField).at(0),
          'My workstation',
        );
        await tester.enterText(find.byType(TextFormField).at(1), '192.0.2.44');
        await tester.enterText(find.byType(TextFormField).at(2), '8443');
        await tester.ensureVisible(find.byType(TextFormField).at(4));
        await tester.enterText(
          find.byType(TextFormField).at(4),
          'portal-secret',
        );
        await tester.ensureVisible(
          find.text('Передавать токен порталу как ?token='),
        );
        final tokenCheckbox = find.descendant(
          of: find.byType(CheckboxListTile).first,
          matching: find.byWidgetPredicate(
            (widget) => widget.runtimeType.toString() == 'Checkbox',
          ),
        );
        expect(tokenCheckbox, findsOneWidget);
        await tester.ensureVisible(tokenCheckbox);
        await tester.pumpAndSettle();
        await tester.tap(tokenCheckbox);
        await tester.pump();
        await tester.pump();

        await tester.tap(find.text('Сохранить'));
        await tester.pumpAndSettle();

        expect(result.value, isNotNull);
        expect(result.value!.profile.name, 'My workstation');
        expect(result.value!.profile.serverUrl, '192.0.2.44');
        expect(result.value!.profile.port, 8443);
        expect(result.value!.profile.guacPath, '/guacamole/');
        expect(result.value!.profile.useHttps, isTrue);
        expect(result.value!.profile.forwardTokenAsQuery, isTrue);
        expect(result.value!.token, 'portal-secret');
        expect(result.value!.updateToken, isTrue);
      },
    );

    testWidgets(
      'invalid port keeps the dialog open and shows validation text',
      (tester) async {
        final result = _DialogResult();
        await _openEditor(tester, result);

        await tester.enterText(find.byType(TextFormField).at(0), 'Workstation');
        await tester.enterText(find.byType(TextFormField).at(1), '192.0.2.44');
        await tester.enterText(find.byType(TextFormField).at(2), '70000');
        await tester.tap(find.text('Сохранить'));
        await tester.pumpAndSettle();

        expect(find.text('Порт должен быть от 1 до 65535.'), findsOneWidget);
        expect(find.text('Новое подключение'), findsOneWidget);
        expect(result.value, isNull);
      },
    );

    testWidgets('rejects credentials embedded in the server URL', (
      tester,
    ) async {
      final result = _DialogResult();
      await _openEditor(tester, result);

      await tester.enterText(find.byType(TextFormField).at(0), 'Workstation');
      await tester.enterText(
        find.byType(TextFormField).at(1),
        'https://admin:password@remote.example.test',
      );
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();

      expect(find.text('Не помещай пароль в URL.'), findsOneWidget);
      expect(result.value, isNull);
    });

    testWidgets(
      'editing keeps the profile id and does not clear an omitted token',
      (tester) async {
        const original = ConnectionProfile(
          id: 'immutable-profile-id',
          name: 'Old name',
          serverUrl: 'remote.example.test',
          port: 443,
        );
        final result = _DialogResult();
        await _openEditor(tester, result, profile: original);

        await tester.enterText(find.byType(TextFormField).at(0), 'New name');
        await tester.tap(find.text('Сохранить'));
        await tester.pumpAndSettle();

        expect(result.value, isNotNull);
        expect(result.value!.profile.id, 'immutable-profile-id');
        expect(result.value!.profile.name, 'New name');
        expect(result.value!.updateToken, isFalse);
      },
    );

    testWidgets('cancel returns no profile result', (tester) async {
      final result = _DialogResult();
      await _openEditor(tester, result);

      await tester.tap(find.text('Отмена'));
      await tester.pumpAndSettle();

      expect(result.value, isNull);
      expect(find.text('Новое подключение'), findsNothing);
    });
  });
}
