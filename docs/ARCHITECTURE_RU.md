# Архитектура BLACK HYDRA 1.2.0

## Клиентские платформы

- Android: Flutter UI + Android WebView через `webview_flutter`; нативные Accessibility/MediaProjection/telemetry/wake-lock через Kotlin MethodChannel/EventChannel.
- Windows/Linux: Flutter desktop UI; Guacamole-сессия открывается через системный Edge/Chrome (app-window) или обработчик HTTP/HTTPS по умолчанию.
- Профили хранятся через `dart:io`; секреты шифруются AES-GCM. Нативных C++ Flutter-плагинов для Windows не добавлено.

## Встроенный хост

`HydraHostServer` использует `dart:io HttpServer` и WebSocket, токен 256 бит, HTTP 403 при неправильной авторизации. События клиента проходят через JSON-валидаторы и allow-list. Файловый API использует basename validation, потоковую запись чанков в `.part`, durable resume metadata, HTTP Range для скачивания и атомарную публикацию после полного приёма; прикладного лимита размера нет.

## Desktop input и clipboard

- Linux Wayland: `ydotool` для клавиш/мыши, `wtype` для текста; `wl-copy`/`wl-paste` для clipboard с xclip fallback.
- Windows: `user32.dll` через стандартный `dart:ffi`; PowerShell для clipboard и телеметрии.
- Android: AccessibilityService для gestures/global actions и text insertion; физическое управление всеми ПК-клавишами не заявлено.

## Телеметрия

Linux `/proc/stat`, `/proc/meminfo`, sysfs hwmon/thermal; Windows CIM PowerShell; Android ActivityManager/BatteryManager. Таймер публикации — 3 секунды. Проверка канала — TCP connect к `1.1.1.1:443`; это не VPN health check.

## Разрешение дисплея

На Linux KDE используется `kscreen-doctor`: подбирается ближайший режим с учётом эффективной геометрии, сохраняются первоначальные mode и rotation; при restore они возвращаются. Реальная доступность операции зависит от активной сессии KDE/выхода.

## Emergency terminal

Выключен по умолчанию. Владелец включает его отдельно и задаёт мастер-пароль, хеш которого хранится в памяти. После токена узла и PBKDF2-проверки пароль разрешает одну команду на клиента; `Process.start` стримит stdout/stderr; действует лимит времени и объёма вывода. Команда выполняется от имени текущего пользователя без elevation.

## Android screen / wake lock

MediaProjection требует системного согласия; Accessibility пользователь включает вручную. `FLAG_KEEP_SCREEN_ON` включается только во время активной сессии. Публичный доступ требует VPN или HTTPS reverse proxy — встроенный HTTP сервер не выполняет TLS.
