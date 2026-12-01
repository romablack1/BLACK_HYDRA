# macOS support — BLACK HYDRA 1.2.1 (этап 1 из 2)

## Поддерживаемая конфигурация

- macOS 10.15 или новее (ограничение системного WebKit для `webview_flutter` 4.14.1).
- Flutter 3.50+ и Dart 3.14+.
- Xcode с выбранным developer directory (`xcode-select -p`).
- Homebrew `cliclick` необязателен; fallback мыши/клавиш использует `/usr/bin/osascript` + JavaScript for Automation/CoreGraphics.

## Подготовка и сборка

Выполнять на настоящем Mac:

```bash
xcode-select -p
flutter doctor -v
bash scripts/prepare-platforms-macos.sh
bash scripts/build-macos.sh
```

Сценарий подготовки:

1. Запускает общий `scripts/prepare-platforms.sh`, создающий native runner folders для Android/Windows/Linux/macOS.
2. Возвращает исходные `pubspec.yaml` и `lib/main.dart` после `flutter create`.
3. Копирует Android шаблоны, а также macOS DebugProfile/Release entitlements.
4. Устанавливает `NSAppleEventsUsageDescription` в `macos/Runner/Info.plist`.
5. Копирует iconset, созданный из исходного `assets/brand/black_hydra_icon.png`.

Сборочный сценарий запускает `dart format`, `flutter pub get`, `flutter analyze`, `flutter test` и `flutter build macos --release`.

Результат:

```text
build/macos/Build/Products/Release/Runner.app
```

## Реализация на macOS

### WebView-клиент

`SessionScreen` использует `webview_flutter` на Android и macOS. На macOS плагин использует системный WKWebView через endorsed implementation `webview_flutter_wkwebview`. Desktop Windows/Linux продолжают открывать Guacamole в системном браузере.

### Захват экрана хоста

В `HydraHostServer._captureDesktopFrame()` используется:

```text
/usr/sbin/screencapture -x -t jpg <temporary-file>
/usr/bin/sips -s format jpeg -Z 1280 <source> --out <thumbnail>
```

Снимки делаются примерно раз в две секунды и отправляются авторизованным WebSocket-клиентам. Пользователь должен самостоятельно разрешить BLACK HYDRA доступ к Screen Recording в System Settings → Privacy & Security → Screen Recording. До этого команда может завершиться ошибкой или вернуть пустой кадр.

### Буфер обмена

- Запись: `/usr/bin/pbcopy` через stdin.
- Чтение: `/usr/bin/pbpaste`.

### Мышь, клавиатура и текст

- Если доступен `cliclick`, он используется для относительного движения `m:+dx,+dy`, левого клика `c:.` и правого `rc:.`.
- Если `cliclick` отсутствует или команда не выполняется, используется `osascript -l JavaScript` + CoreGraphics (`CGEventCreateMouseEvent`, `CGEventPost`). Колесо и средний клик используют CoreGraphics.
- Клавиши передаются через `CGEventCreateKeyboardEvent` в JXA; ввод текста и системные сочетания идут через `osascript` / System Events.
- Для реального ввода пользователь должен выдать BLACK HYDRA разрешение Accessibility. Для управления System Events также потребуется разрешить Automation/Apple Events в System Settings → Privacy & Security → Automation.
- Опциональная установка cliclick: `brew install cliclick`.

### Макросы

| Действие | macOS |
|---|---|
| Показать рабочий стол | System Events key code 103 |
| Перезапуск sing-box | `brew services restart sing-box` в `/opt/homebrew` или `/usr/local` |
| Перезапуск KRDP | Не поддерживается: KRDP — сервер KDE, а не macOS |
| Выключить дисплей | `/usr/bin/pmset displaysleepnow` |
| Заблокировать экран | System Events: `keystroke "q" using {command down, control down}` |

Перезапуск sing-box работает только если сервис действительно установлен в Homebrew services с именем `sing-box`. Другие способы установки требуют ручной настройки сервиса; приложение не угадывает и не перезапускает произвольные процессы.

### Телеметрия

- CPU: сумма процессов из `/bin/ps -A -o %cpu`, нормализованная на количество логических CPU.
- RAM: `vm_stat` и `sysctl -n hw.memsize`; free estimate суммирует free/inactive/speculative/purgeable pages.
- Температура CPU: в этой версии на macOS не показывается. Универсального встроенного непривилегированного API/CLI, эквивалентного Linux hwmon, для этого в приложении нет.
- Канал: существующий TCP probe на `1.1.1.1:443`; он показывает reachability, а не активность VPN.

### Файловый обменник

Drop folder остаётся `~/Downloads/BlackHydra_Drop`; sandbox entitlement разрешает доступ к Downloads.

## App Sandbox и entitlements

Оба файла:

- `platform_templates/macos/Runner/DebugProfile.entitlements`
- `platform_templates/macos/Runner/Release.entitlements`

содержат:

- `com.apple.security.app-sandbox`
- `com.apple.security.network.client`
- `com.apple.security.network.server`
- `com.apple.security.automation.apple-events`
- `com.apple.security.files.downloads.read-write`

DebugProfile также сохраняет JIT и unsigned executable memory entitlements, требуемые Flutter Debug/Profile runner.

Network server entitlement особенно важен для Release: Flutter docs указывают, что входящие подключения по умолчанию разрешены только Debug/Profile runner; Release должен получить `com.apple.security.network.server` явно.

Entitlements не заменяют пользовательские TCC-разрешения. Screen Recording, Accessibility и Automation должны быть одобрены в системных настройках. Приложение не пытается обойти отказ TCC.

## Ограничения этапа 1

- Сборка macOS возможна только на Mac с Xcode; Linux/Windows не могут создать `.app` Release bundle.
- В текущем контейнере отсутствуют Flutter/Dart/Xcode, поэтому эта версия проверена статически, но не скомпилирована.
- Температура CPU macOS остаётся `null`.
- KRDP/kscreen-doctor доступны только на Linux KDE.
- Для Apple Events и mouse/keyboard injection может потребоваться одобрение Automation и Accessibility. Если пользователь запретил разрешение, app-функция не сработает, но TCC не обходится.
- Встроенный HTTP/WebSocket узел не включает собственный TLS: использовать его снаружи только через VPN или HTTPS reverse proxy.
