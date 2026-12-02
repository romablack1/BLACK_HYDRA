# BLACK HYDRA — план полного тестирования

Документ ведётся вместе с расширением тестов. Он различает **автоматически проверенное**, **частично проверенное**, **проверяемое только на целевой ОС/устройстве** и **ещё не проверенное**. Наличие функции, тестового файла или пункта в матрице не считается доказательством прохождения проверки.

## 1. Цель и критерии завершения

Цель — приблизить покрытие исполняемого Dart-кода к 100%, а для чистой бизнес-логики и валидаторов добиться 100% line coverage и полного покрытия значимых ветвей. Параллельно должны быть проверены нативные адаптеры и end-to-end сценарии на поддерживаемых ОС.

Один процент line coverage не означает, что приложение полностью протестировано. В отчётах отдельно учитываются:
- line coverage и branch coverage Dart/Flutter;
- unit, widget и integration-тесты;
- статический анализ и форматирование;
- нативная сборка и проверки под целевой ОС;
- реальные пользовательские сценарии и внешние интеграции;
- security-negative tests: отказ в доступе, повреждённые данные, тайм-ауты, отмена и восстановление.

Не исключать строки из LCOV только ради повышения процента. Исключения допустимы только для сгенерированного/заведомо недостижимого кода с объяснением и отдельной проверкой соответствующего артефакта.

## 2. Зафиксированная исходная точка

Состояние после PR #1 и PR #2 в `main`:
- 19 Dart-файлов приложения;
- 17 Dart test-файлов (не считая `test/support/fake_app_storage.dart`);
- 92/92 автоматических Dart/Flutter теста проходят на CachyOS, Flutter 3.50.1, Dart 3.14.0, последовательность `--concurrency=1`;
- два повторных прогона дали 1794/4706 покрытых строк = 38,12%;
- анализатор: 0 errors, 0 warnings, 96 info-level lint notices;
- в репозитории на момент инвентаризации 76 native/platform source files;
- GitHub Actions workflow для автоматических проверок в репозитории не обнаружен;
- iOS Runner directory отсутствует в текущем дереве `main`; имеется шаблон в `platform_templates/ios` и скрипт подготовки, который требует macOS + Xcode;
- `macos/RunnerTests/RunnerTests.swift` пока является пустым примером;
- Android Gradle project пока не объявляет JUnit/Robolectric/AndroidX test runner.

**Замечание о прежнем аудите:** `audit_reports/full_audit_20261201_234029` создан до добавления 68 новых проверок. Его список тестов и import-map устарел. Он полезен как исходный список деклараций/платформ, но не как актуальный отчёт.

## 3. Текущее Dart-покрытие по последнему воспроизводимому LCOV

Источник: два локальных последовательных прогона пользователя 2 декабря 2026 года; в обоих получено 92/92 теста и одинаковые состояния покрытия строк.

| Файл | Покрыто / всего | Line coverage | Приоритет |
|---|---:|---:|---|
| `lib/screens/session_screen.dart` | 0 / 159 | 0,00% | P1 |
| `lib/services/windows_native_input.dart` | 0 / 35 | 0,00% | P1 |
| `lib/screens/game_screen.dart` | 1 / 88 | 1,14% | P1 |
| `lib/screens/mirror_screen.dart` | 1 / 59 | 1,69% | P1 |
| `lib/services/connection_service.dart` | 7 / 89 | 7,87% | P0 |
| `lib/services/host_platform_bridge.dart` | 14 / 82 | 17,07% | P0 |
| `lib/screens/remote_tools_screen.dart` | 159 / 832 | 19,11% | P0 |
| `lib/services/host_server.dart` | 635 / 1826 | 34,78% | P0 |
| `lib/screens/host_screen.dart` | 105 / 267 | 39,33% | P1 |
| `lib/services/host_telemetry.dart` | 71 / 141 | 50,35% | P1 |
| `lib/services/remote_control_client.dart` | 234 / 413 | 56,66% | P0 |
| `lib/screens/home_screen.dart` | 150 / 260 | 57,69% | P1 |
| `lib/main.dart` | 22 / 27 | 81,48% | P2 |
| `lib/services/app_storage.dart` | 115 / 132 | 87,12% | P1 |
| `lib/widgets/keyboard_panel.dart` | 68 / 75 | 90,67% | P2 |
| `lib/screens/pin_gate.dart` | 62 / 66 | 93,94% | P2 |
| `lib/screens/profile_editor.dart` | 88 / 93 | 94,62% | P2 |
| `lib/models/connection_profile.dart` | 45 / 45 | 100,00% | P2 |
| `lib/widgets/hydra_brand.dart` | 17 / 17 | 100,00% | P2 |
| **Итого** | **1794 / 4706** | **38,12%** | |

Отличие от текстового отчёта первого полного прогона 38,21% объясняется тем, что повторные LCOV-прогоны устойчиво дали 38,12%. Для дальнейших сравнений использовать воспроизводимое значение 38,12%; старый LCOV того запуска отсутствует, поэтому построчно восстановить расхождение в четыре строки нельзя.

## 4. Dart/Flutter — матрица работ

Статусы ниже относятся к результатам, подтверждённым текущим комплектом из 92 тестов и указанным LCOV. Пункт считается закрытым только после теста с проверяемым результатом, а не после добавления файла.

### P0 — критические сетевые и системные компоненты

#### `lib/services/host_server.dart` — 635/1826 (34,78%)

Уже есть: lifecycle, запуск на loopback/port 0, токены и HTTP auth, часть WebSocket, allow-list команд, terminal opt-in, файловый upload/download, Range, resume, path traversal и несколько transfer edge cases.

Добавить:
- все HTTP маршруты: каждый метод + правильный/неправильный токен + неизвестный путь + неверный Content-Type/JSON;
- upload: пустое тело, нулевой размер, чанки 0/отрицательные/слишком большие, повторные/пропущенные offsets, metadata truncation/corruption, race двух клиентов, disk-full/write failure, symlink, Unicode/длинные/зарезервированные имена, атомарное завершение;
- download: отсутствующий файл, симлинк, неверный Range, suffix/open-ended/multipart Range согласно фактической спецификации, disconnect mid-stream, cache/content headers;
- WebSocket: лимит клиентов, duplicate request IDs, malformed JSON, binary frames, oversized messages, backpressure, reconnect, close/error, pending response cleanup, unknown event;
- безопасность: токен после stop/restart, сравнение токена, все способы передачи токена, злоупотребление query token, terminal password min/max, 5 failed attempts/cooldown, command/output/time limits, kill subprocess on disconnect/stop;
- жизненный цикл: двойной start/stop, dispose во время активных клиентов/процессов/передачи, ошибки bind/cleanup;
- screen capture: Android events, disabled/default state, repeated enable/disable, frame ordering, oversized/corrupt frame, worker-isolate error, desktop tool timeout/failure, no overlapping capture, stop during capture;
- clipboard, keyboard/mouse actions, telemetry and log throttling.

Для внешних процессов/таймеров сначала добавить injection seams (process runner, clock, file-system/temp directory, capture provider), сохраняя production defaults. Не проверять частные методы только по вызову — проверять HTTP/WS ответы и наблюдаемое состояние.

#### `lib/services/remote_control_client.dart` — 234/413 (56,66%)

Добавить:
- handshake success/failure, auth variants, invalid scheme/host/token;
- WebSocket close/error/timeout, malformed text/binary JSON, unknown event, correlated response, duplicate IDs, request timeout and pending-request cleanup;
- concurrent sends, reconnect/disconnect/dispose during pending operations;
- transfer progress monotonicity, unknown/zero length, cancellation, retry, server status mismatch, corrupted response, partial local file, file collision/no overwrite, disk errors;
- HTTP status mapping, malformed Range/Content-Range, auth expiry;
- clipboard, keyboard, mouse, telemetry and log event decoding.

#### `lib/screens/remote_tools_screen.dart` — 159/832 (19,11%)

Создать widget/integration tests с fake/injected remote client, clock and file picker:
- connect success/failure, save/restore URL, token is not persisted;
- empty/loading/cached/remote file list, URL change invalidates cache;
- upload/download, cancel/retry/resume, collision, file-picker cancel/error;
- clipboard read/write and size limit;
- keyboard special keys, IME text, modifiers release on failure;
- Direct/Trackpad pointer mapping, aspect ratio/letterbox, throttle, drag, tap, right-click, two-finger scroll;
- screen preview: first frame, next frames, disconnect, fullscreen, dispose, corrupted/oversized frame;
- terminal hidden/disabled/enable/error/output/cancel;
- repeated tab/screen changes and widget disposal with active operations.

#### `lib/services/connection_service.dart` — 7/89 (7,87%)

Ввести тестируемый runner/environment/filesystem adapter без изменения production behavior. Проверить:
- TCP port open/refused/timeout/invalid endpoint;
- browser selection and fallback for Linux/Windows/macOS;
- missing executable, process-start exception, whitespace/path containing spaces;
- Docker Compose: compose missing, .env missing, Linux install.sh branch, start/stop args, process failure;
- scrcpy arguments, optional IP, platform-specific binary selection and start failure;
- Moonlight found/not found, platform branches and launch failure.

### P1 — UI, telemetry and platform bridge

#### `lib/services/host_platform_bridge.dart` — 14/82 (17,07%)

Mock MethodChannel/EventChannel and override Flutter target platform:
- supported/unsupported OS;
- success/null, PlatformException, MissingPluginException;
- jailbreak result shape, missing plugin/error;
- frame event Uint8List/List<int>/invalid payload/mime fallback;
- capture status active/inactive/message/error;
- all gestures/global actions/text, rejected on unsupported platform;
- picker null/invalid path/negative size, cleanup error;
- downloads path null/empty/error;
- event listener cancellation/no events after cancel.

#### `lib/services/host_telemetry.dart` — 71/141 (50,35%)

Extract pure parsers and inject OS, proc/sys root, process runner, and network checker:
- Linux CPU first sample, normal delta, zero/negative delta, counter reset, malformed /proc/stat;
- memory MemAvailable branch and MemFree+Buffers+Cached fallback, missing/malformed/overflow values;
- temperature sensor name whitelist, milli-degrees vs degrees, valid range, unreadable/disappearing hwmon and thermal zone;
- Windows PowerShell success/null/invalid JSON/process failure;
- macOS sysctl/vm_stat parsing success and malformed output;
- Android nullable/out-of-range telemetry;
- network check success/refused/timeout and never mislabel it as VPN health.

#### Screens

- `session_screen.dart` — WebView setup/navigation, invalid URL, loading/error, orientation/immersive UI restore, dispose/lifecycle, platform WebView errors.
- `game_screen.dart` — Moonlight URL normalization, platform MethodChannel success/error/missing plugin, Sunshine/manual fallback and clipboard.
- `mirror_screen.dart` — scrcpy launch validation, command args, missing ADB/device/executable and process failure via injected launcher.
- `host_screen.dart` — invalid port, start/stop errors, port persistence, URL/token clipboard, LAN toggle, capture toggle, terminal password rules, lifecycle refresh; Android/iOS branches mocked in Dart and device-tested separately.
- `home_screen.dart` — role/navigation, profile create/edit/delete, connect/disconnect, port check, local node status, empty/error/loading states, storage lifecycle.
- `main.dart` — app bootstrap/storage initialization, locked/unlocked root, theme and MaterialApp state.
- Widgets already above 90%: add only missing error/dispose/accessibility paths; avoid redundant snapshot tests.

### P2 — storage, small models and remaining branches

- `app_storage.dart`: corrupt vault JSON, missing fields, wrong password, salt/key length, tampering/AES-GCM authentication failure, atomic save failure, interrupted write, duplicate/deleted profiles, lock/unlock lifecycle, settings defaults and migration.
- `keyboard_panel.dart`: all modifier/key mapping, native text input, empty text, callback errors and dispose while keyboard visible.
- `pin_gate.dart`: setup mismatch, minimum length, wrong password, unlock success, storage errors, mounted/dispose race.
- `profile_editor.dart`: URL normalization, invalid ports, optional token, edit preserving ID, cancel and field validation.
- `connection_profile.dart` and `hydra_brand.dart`: already 100% line coverage; add tests only for missing semantic equivalence, not to inflate count.

## 5. Native/platform matrix

Native coverage is measured separately from Dart LCOV. Native code must not be declared tested merely because the Flutter wrapper has a mocked MethodChannel.

### Android (Kotlin)

Files: `MainActivity.kt`, `ScreenCaptureService.kt`, `HydraAccessibilityService.kt`, manifests and resource XML.

Add Android local unit tests for pure mapping/validation and Robolectric or instrumentation tests for Activity/Service lifecycle. Choose and pin a compatible test stack before adding dependencies. Current Gradle uses AGP 9.3.1, Kotlin 2.4.20 and Gradle 9.5.0; current app module has no JUnit/Robolectric/AndroidX test dependencies.

Test MethodChannel methods, pending-result completion exactly once, concurrent picker, picker cancel/failure, filename sanitization, staged-file streaming and cleanup; notification/foreground service, null permission result, MediaProjection success/revoke/destroy, image conversion/padding/stride/resource disposal/frame throttling; Accessibility action allow-list, normalized coordinates, swipe/tap duration, editable node search, recycle and null root. Instrumented tests still required for actual MediaProjection/Accessibility permissions and OS restrictions.

### Linux / KDE Wayland

Test C++ `black_hydra_kwin_capture` with a private test D-Bus service that implements ScreenShot2 and receives Unix FD; test missing service, wrong signature, invalid args, permission denial, timeout, malformed metadata, exact byte count and cleanup. Add a CachyOS/KDE Wayland acceptance test for installed desktop entries, restricted-interface authorization and one real screenshot. Repeat with Spectacle fallback and with tools absent. Test keyboard/mouse/clipboard separately under Wayland and X11.

### Windows

Run Flutter tests and native build on a Windows runner. Add Windows integration tests for `user32.dll` FFI mouse/key operations and `SetCursorPos`; ensure no accidental key-down without key-up. Separate pure command/flag encoding tests from real OS interaction. Test clipboard, PowerShell, browser and scrcpy fallbacks on Windows.

### macOS

Replace placeholder `macos/RunnerTests/RunnerTests.swift` with meaningful runner tests. Build the macOS app and test `open`, permissions, screen capture, clipboard, host networking/App Sandbox entitlements and Moonlight path handling on macOS.

### iOS

The repository currently has no `ios/` Runner directory. `platform_templates/ios` and `scripts/prepare-platforms-ios.sh` exist; generation requires macOS and Xcode. On a Mac, generate the Runner, validate the project/Info.plist/Podfile, build unsigned without signing, and add iOS runner tests. Test client mode, URL/document picker/temporary file, local-network prompts and keep-screen-on; jailbreak host mode remains a separate explicitly unsupported/conditional scenario and is not treated as normal iOS support.

## 6. End-to-end and external integration

Use isolated test services/accounts, never personal production credentials:
- local host ↔ local client: connect, auth, frame, mouse/key, clipboard, file upload/download, reconnect and stop;
- two+ simultaneous clients, idle/long-running session, host sleep/resume and network interruption;
- external Guacamole test instance with a test account;
- Sunshine/Moonlight pairing and streaming test machine;
- Android ADB/scrcpy test device;
- Docker Compose install/start/stop against a disposable test stack;
- VPN/DDNS/reverse-proxy tests in a private environment, including correct HTTPS/WSS termination. The built-in host is plain HTTP and must not be tested as internet-safe without a trusted VPN or TLS proxy.

## 7. CI and repeatability

Create GitHub Actions jobs:
- Ubuntu: format check, analyze, complete Flutter tests + LCOV, Linux release build and GIO helper build;
- Windows: Flutter analyze/tests and Windows release build;
- macOS: Flutter analyze/tests, macOS release build, iOS unsigned build after Runner generation is available;
- Android: Gradle unit tests, APK build, emulator/instrumentation suite where supported.

Pin Flutter/Dart, Java, Gradle and platform toolchain versions; cache dependencies but do not update lockfiles in a test-only job. Publish coverage and test logs as artifacts. CI statuses must report passed/failed/skipped separately; unavailable physical-device tests remain an explicit manual gate.

## 8. Правила добавления тестов

1. Один тест проверяет один наблюдаемый контракт или одну чётко связанную группу граничных условий.
2. Проверять положительный и отрицательный путь: успех, отказ, timeout, cancellation, cleanup, повторный запуск.
3. Для конкурентности использовать Completer/barriers/fakes, а не произвольные длительные sleep.
4. Внешние процессы, время, файловые каталоги, platform channels и сеть должны иметь injection seams; production defaults не менять.
5. Не запускать настоящий terminal command, удалённую команду, системную мышь/клавиатуру или изменение разрешения экрана в unit/widget-тесте.
6. Native/system behavior проверять в целевом runner/emulator/device; mocks подтверждают только контракт границы.
7. Не создавать «тесты ради покрытия»: каждый тест содержит assertion о результате, побочном эффекте или отказе.
8. После каждой пачки: format, analyze, полный test suite, LCOV, diff check; покрытие не должно уменьшаться без объяснения.
9. В тестовых логах не сохранять токены, пароли, URL с секретами и содержимое clipboard.

## 9. Порядок реализации

1. P0: HostServer, RemoteClient, RemoteToolsScreen, ConnectionService — максимальный вклад в надёжность и покрытие.
2. P1: HostPlatformBridge, telemetry, SessionScreen, HostScreen, HomeScreen, GameScreen, MirrorScreen.
3. P2: AppStorage edge cases, клавиатура и остаточные UI ветви.
4. Native: Android, Linux, Windows, macOS; затем iOS Runner на Mac.
5. E2E + GitHub Actions; только после этого итоговый отчёт.

Цель для Dart — поэтапно выйти на 80%, затем 90%, затем 95%+ и добиваться 100% для достижимой бизнес-логики/валидаторов. Остаток до абсолютных 100% должен быть прозрачно объяснён по платформенным и системным ограничениям. Никакой общий статус «всё протестировано» не ставить, пока не выполнены соответствующие нативные и end-to-end gates.

## 10. Первая новая пачка — ожидает локального прогона

В ветке `test/coverage-hardening-20261202` подготовлены, но пока **не объявляются пройденными**:
- 30 контрактных тестов `HostPlatformBridge`: platform gates, method-channel success/failure, keep-screen-on, Accessibility, MediaProjection, gesture/text forwarding, picker validation and cleanup, downloads path;
- 10 widget-тестов `SessionScreen` desktop fallback, `GameScreen` validation/quality selection и `MirrorScreen` command configuration;
- 2 негативных теста `ConnectionService.checkPort`: отказ TCP-соединения и некорректный адрес профиля.

Итого добавлено 42 тестовых сценария в этой пачке. Перед подсчётом покрытия необходимо выполнить `dart format`, целевые тесты, полный `scripts/test-full.sh`, анализатор, LCOV и проверку всех SHA-256. Если любой тест нестабилен или не проходит, исправить причину до merge; число тестов не является критерием приёмки само по себе.
