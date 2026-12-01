# BLACK HYDRA 1.2.0 — режим сервера/хоста

Для Android: `minSdk 24`, `targetSdk 35`. `MainActivity` связывает Flutter с Accessibility, MediaProjection, батареей/RAM и `FLAG_KEEP_SCREEN_ON` через MethodChannel `black_hydra/host`; кадры и статус захвата приходят через EventChannel.

## Узел и авторизация

- HTTP: `HttpServer` из `dart:io`, порт по умолчанию 8088; порт `0` разрешён для тестов/автоматического выбора свободного порта.
- WebSocket: `/ws`.
- Для всех HTTP и WebSocket запросов обязателен bearer token либо `X-Black-Hydra-Token`; для встроенной браузерной панели также поддержан `?token=`. Ошибка авторизации — HTTP 403.
- Токен 256 бит создаётся заново при каждом запуске; при остановке отзывается.
- LAN binding можно отключить, оставив узел только на loopback.
- До 8 одновременных WebSocket клиентов.

## Clipboard и файлы

- `clipboard_set` и `clipboard_get`: Linux Wayland использует `wl-copy`/`wl-paste`, затем fallback `xclip`; Windows использует PowerShell clipboard cmdlets; Android применяет Clipboard API платформенного Flutter.
- `POST /api/upload`, `GET /api/files`, `GET /api/download?name=...` защищены токеном.
- Drop directory на ПК: `~/Downloads/BlackHydra_Drop` (Windows — `%USERPROFILE%\\Downloads\\BlackHydra_Drop`). На Android используется каталог приложения, полученный через `getExternalFilesDir`.
- File Transfer в 1.2.3 не имеет прикладного лимита размера: клиент шлёт чанки по 12 МиБ, сервер пишет HTTP body в `.part` по 64 КиБ и сохраняет точный offset при сетевом обрыве; `GET /api/upload/status` возвращает durable progress, а `GET /api/download` поддерживает `Range: bytes=N-`. Имя — только basename, запрещены path separators, скрытые служебные имена и зарезервированные временные расширения; публикация — атомарный rename.

## Быстрые действия и desktop input

Сервер принимает только фиксированные макросы: `show_desktop`, `restart_proxy`, `restart_krdp`, `monitor_off`, `lock_screen`. Произвольный shell из macro API не принимается. Linux использует поддерживаемые системные утилиты KDE/systemd; Windows — Win32 user32 / штатные команды.

Клавиши проверяются по allow-list. Linux использует `ydotool`/`wtype` и требует настроенного `ydotoold`/`/dev/uinput`; Windows вызывает `user32.dll` через стандартный `dart:ffi`. Android поддерживает жесты/глобальные Back/Home/Recents через вручную включённый AccessibilityService; физическую эмуляцию всех ПК-клавиш Android Accessibility не обещает.

Тачпад отправляет относительные движения, левый/правый клик и прокрутку. События клиента ставятся в последовательную очередь, чтобы key-down/key-up не меняли порядок.

## Телеметрия

Каждые 3 секунды сервер публикует `type: telemetry`:

- Linux: CPU из дельты `/proc/stat`; RAM из `/proc/meminfo`; температура из `/sys/class/hwmon` и `/sys/class/thermal` (если доступен датчик).
- Windows: `Win32_Processor.LoadPercentage` и память `Win32_OperatingSystem` через PowerShell CIM, без повышения прав.
- Android: `ActivityManager.MemoryInfo`, `BatteryManager` процент и температура аккумулятора, если доступны.
- `channelOnline` — TCP-проверка `1.1.1.1:443`. Она показывает достижимость контрольного узла, но не подтверждает, что VPN или зарубежный прокси активен.
- Первый замер CPU на Linux может быть `null`, пока не накоплены два значения `/proc/stat`.

## Авторазрешение и ориентация

Клиент отправляет `screen_resolution_apply` с логическими размерами, ориентацией и DPR-конвертированными пикселями. Linux KDE выбирает ближайший доступный режим `kscreen-doctor`, поворачивает выход при необходимости (`left`/`none`) и сохраняет исходные mode и rotation. `screen_resolution_restore` и штатная остановка узла пытаются вернуть исходные настройки. Поддержка зависит от того, предоставляет ли текущая сессия KDE соответствующий активный выход и доступные режимы.

## Аварийный терминал

Терминал выключен по умолчанию. HostScreen имеет отдельный переключатель и поле мастер-пароля. После подтверждения токена узла и PBKDF2-проверки пароля команда запускается через `Process.start` (Bash на Linux, PowerShell на Windows). stdout/stderr передаются частями в `terminal_output`, в конце приходит `terminal_complete`. Один процесс на клиента, 2048 символов команды, 256 КиБ вывода и 120 секунд. Выполняется от имени текущего пользователя, без elevation. Включай только на своих устройствах и через доверенную LAN/VPN/HTTPS.

## Android wake lock

Пока существует активная сессия, Flutter вызывает MethodChannel `setKeepScreenOn(true)`; при отключении/закрытии вызывает `false`. MainActivity использует `FLAG_KEEP_SCREEN_ON` и очищает его при уничтожении Activity.
