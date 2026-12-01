# Релиз 1.2.0 — эксплуатационные заметки

## Телеметрия

HostServer рассылает `type: telemetry` каждые 3 секунды. Поля включают `cpuPercent`, `ramUsedGb`, `ramFreeGb`, `cpuTemperatureC`, `batteryPercent`, `batteryTemperatureC`, `channelOnline`, `metricsAt`, а также hostname/OS/uptime/sessions.

- На Linux первое значение CPU может быть `null`: для процентной загрузки нужны два снимка `/proc/stat`.
- На Windows CPU получаем через `Win32_Processor.LoadPercentage`; это значение WMI, не точный per-core profiler.
- На Android CPU percent/temperature не заявлены; передаются RAM и данные батареи, если устройство их предоставляет.
- `channelOnline` означает TCP-доступность `1.1.1.1:443`, а не подтверждённый VPN-туннель.

## Auto-resolution

Клиент отправляет `screen_resolution_apply` с `width`, `height`, `orientation`. Хост принимает только размер в диапазоне 480..7680 × 480..4320, только `portrait`/`landscape`, затем использует доступные режимы `kscreen-doctor`, учитывает эффективные размеры после поворота и применяет `rotation.left`/`rotation.none`. Исходные mode и rotation сохраняются в памяти до восстановления/остановки.

## Emergency Shell

Хост включает shell отдельно через HostScreen. Команда приходит как `terminal_run` с `command`, `masterPassword`, `requestId`. При правильном пароле хост стартует Bash/PowerShell и присылает `terminal_output` chunks с `stream=stdout|stderr`, в конце — `terminal_complete` с exit code. Мастер-пароль нельзя повторно получить из hash; после restart хоста он задаётся заново.

Из-за того что shell может выполнять произвольные команды пользователя, не включай режим на общедоступном адресе. Токен WebSocket и мастер-пароль не заменяют TLS.

## Wake Lock

Dart вызывает MethodChannel `black_hydra/host` method `setKeepScreenOn` с `{enabled: true|false}`. Android MainActivity добавляет/снимает `FLAG_KEEP_SCREEN_ON`.
