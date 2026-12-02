# BLACK HYDRA 1.2.3+14 — расширенный комплект тестов

Комплект подготовлен по содержимому публичного репозитория
[`romablack1/BLACK_HYDRA`](https://github.com/romablack1/BLACK_HYDRA), ветка `main`.
В `pubspec.yaml` указано `1.2.3+14`; в исходном репозитории обнаружены 6 test-файлов
и 24 существующих теста.

## Что добавлено

Новые тесты используют настоящий `expect` / `expectLater` и реальные действия над
объектами, временной файловой системой, локальным HTTP-сервером, WebSocket и Flutter UI.
Это не генератор пропусков и не scaffolds.

- Контракты `ConnectionProfile`: URL, схема, порты, путь Guacamole, токены, JSON defaults, `copyWith`.
- Жизненный цикл `AppStorage`: обновление и удаление профилей, настройки, блокировка, шифрование токенов, ChangeNotifier.
- Публичные контракты `HydraRemoteClient` и прогресс передачи.
- Жизненный цикл host-сервера: запуск, остановка, повторный запуск, порт, токен, HTTP auth, telemetry и terminal opt-in.
- WebSocket protocol: ping/pong correlation, неизвестные команды, key whitelist, mouse button allow-list, global action allow-list, отказ от desktop gesture injection.
- Краевые случаи файлового API: небезопасные имена, 404, Range 416, authentication для DELETE, invalid upload ID, mismatch upload identity/total.
- Реальные client/server transfer regressions: zero-byte transfer, прогресс, запрет перезаписи локального файла.
- Widget tests: `ProfileEditorDialog`, `PinGateScreen`, `KeyboardPanel`, переход приложения между PIN gate и Home.

В архиве **11 новых Dart test-файлов с 68 проверками** (`test` / `testWidgets`).

## Установка в текущий проект

Комплект содержит новые Dart-тесты, `test/support/fake_app_storage.dart`, `scripts/test-full.sh`, `tool/coverage_summary.py` и документацию.
Исходники приложения, `pubspec.yaml`, lock-файл, Kotlin и существующие 24 теста не заменяются.

1. Сделай резервную копию проекта или отдельную Git-ветку.
2. Распакуй архив непосредственно в корень `BLACK_HYDRA_ROUND2_BUILD`, сохранив структуру каталогов.
3. Открой терминал в корне проекта.
4. Запусти:

```bash
bash scripts/test-full.sh
```

По умолчанию используется 16 параллельных Flutter test workers, подходящих как
стартовая настройка для Ryzen 9 9950X. Для сравнения режимов:

```bash
BH_TEST_CONCURRENCY=8 bash scripts/test-full.sh
BH_TEST_CONCURRENCY=16 bash scripts/test-full.sh
BH_TEST_CONCURRENCY=24 bash scripts/test-full.sh
```

Сравни фактическое время в логах. Больше workers не всегда быстрее: Flutter запускает
тестовые файлы параллельно, а тесты с диском и локальными сокетами конкурируют за ресурсы.

## Отчёты

Каждый запуск создаёт каталог:

```text
audit_reports/test_runs/<timestamp>/
```

Внутри сохраняются логи `pub get`, `flutter analyze`, `flutter test`, отчёт покрытия и
`RESULT.txt`. LCOV также остаётся в стандартном `coverage/lcov.info`.

`tool/coverage_summary.py` считает покрытые/непокрытые строки Dart по LCOV и выводит файлы
с наименьшим покрытием.

## Важные ограничения

- Комплект проверен на CachyOS Linux с Flutter 3.50.1 и Dart 3.14.0. Полный последовательный запуск `flutter test --concurrency=1` завершился успешно: **92 теста пройдены**.
- Отдельный `flutter analyze` выявил 96 замечаний уровня `info`, ноль предупреждений и ноль ошибок. Код завершения 1 связан с информационными замечаниями, а не с ошибками компиляции.
- Скрипт `scripts/test-full.sh` автоматизирует форматирование, получение зависимостей, анализ, тестирование с LCOV и сводку покрытия. Последний полный запуск завершился успешно: 92/92 теста, покрытие Dart — 38,12%.
- Flutter tests не подтверждают runtime-поведение Kotlin, Accessibility, MediaProjection, реальный ввод Linux/Windows, Xcode platforms, Guacamole, Sunshine/Moonlight или ADB/scrcpy. Для них приложена `NATIVE_TEST_MATRIX_RU.md`.
- Нельзя считать 100% line coverage доказательством корректности. Нужны проверки контрактов, mutation testing и реальные устройства/ОС для нативных функций.
- В текущем `android/app/build.gradle.kts` нет настроенного JUnit/Robolectric/AndroidX test runner. Нативные Kotlin tests потребуют отдельного решения по Gradle test stack.
- Никаких сборок APK/EXE/Linux в этом комплекте не запускается.

## Состав архива

```text
test/extended/
  app_storage_lifecycle_test.dart
  connection_profile_contract_test.dart
  host_server_lifecycle_test.dart
  host_server_transfer_edge_cases_test.dart
  host_server_websocket_contract_test.dart
  remote_client_contract_test.dart
  remote_client_transfer_regression_test.dart

test/widget/
  black_hydra_app_smoke_test.dart
  keyboard_panel_widget_test.dart
  pin_gate_widget_test.dart
  profile_editor_widget_test.dart

test/support/
  fake_app_storage.dart

scripts/
  test-full.sh

tool/
  coverage_summary.py

README_TEST_SUITE_RU.md
NATIVE_TEST_MATRIX_RU.md
```
