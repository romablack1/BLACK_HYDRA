# BLACK HYDRA 1.2.0 — часть 2 из 2

Базой послужил исходный проект 1.1.5; функции Clipboard Sync, Quick Actions, Trackpad, Desktop Input и File Transfer сохранены.

## 5. Hardware / Network Telemetry

- Сервер планово собирает метрики каждые 3 секунды и транслирует их клиентам по WebSocket.
- Linux: CPU `/proc/stat`, RAM `/proc/meminfo`, температуры из hwmon/thermal sysfs.
- Windows: CPU `Get-CimInstance Win32_Processor`, RAM `Get-CimInstance Win32_OperatingSystem` через PowerShell без elevation.
- Android: RAM через `ActivityManager.MemoryInfo`, battery capacity/temperature через `BatteryManager` и `ACTION_BATTERY_CHANGED` по MethodChannel.
- Общая TCP-проверка `1.1.1.1:443`; UI явно называет её проверкой сети, а не проверкой VPN.
- Сбор метрик сериализован, чтобы таймер и подключение клиента не запускали параллельные циклы CPU sampling.

## 6. Auto-resolution

- Клиент отправляет физический размер экрана и ориентацию.
- Linux KDE получает доступные режимы через `kscreen-doctor -o`, выбирает режим по эффективной геометрии, сохраняет исходные mode и rotation, применяет `rotation.left` или `rotation.none` и затем режим.
- Кнопка восстановления возвращает первоначальные режим и поворот; при остановке узла выполняется best-effort restore.
- Функция сообщает об отказе на не-KDE/non-Linux системах и не создаёт недоступные режимы монитора.

## 7. Emergency Shell

- HostScreen включает/выключает Emergency Shell; исходное состояние выключено.
- Отдельный мастер-пароль 14–256 символов хешируется PBKDF2-HMAC-SHA256 (210 000 итераций, случайная 16-байтовая соль); пароль и hash не записываются на диск.
- Пять ошибок подряд дают cooldown 5 минут.
- Команда запускается `Process.start` от имени пользователя хоста, stdout/stderr отправляются WebSocket-событиями до завершения процесса.
- Ограничения: 2048 символов команды, один процесс на клиента, 256 КиБ вывода, 120 секунд.
- Отключение терминала/узла завершает процессы и очищает парольные значения из памяти.

## 8. Android Wake Lock

- MethodChannel `black_hydra/host` добавил `setKeepScreenOn` и `getDeviceTelemetry`.
- Activity ставит `FLAG_KEEP_SCREEN_ON` на активной сессии и очищает флаг при отключении/`onDestroy`.

## Regression tests

- WebSocket начальная telemetry содержит новые метрики/ключи.
- Terminal выключен по умолчанию и отклоняет команду.
- На Windows/Linux терминал тестирует ранний потоковый stdout до завершения команды и итоговый exit status.
- Тесты предыдущей версии сохраняют HTTP 403, token auth, file transfer, traversal rejection, port 0 и macro allow-list.

## Проверка

В текущем окружении Flutter/Dart/Android SDK отсутствуют. Поэтому это исходный релиз-кандидат 1.2.0, а не утверждение о проведённой Flutter/Gradle-компиляции. Статическая проверка и ZIP integrity описаны в `BUILD_REPORT_RU.md`.
