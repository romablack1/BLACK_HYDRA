# BLACK HYDRA — матрица нативных проверок

Эта матрица отделяет Dart/Flutter-тесты от проверок, для которых необходима
реальная ОС, устройство, разрешение пользователя или внешний исполняемый файл.

## Android — физическое устройство / эмулятор

- [ ] Первый запуск и `appDataDirectory`: путь существует и доступен только приложению.
- [ ] `downloadsDirectory`: каталог создаётся, повторный вызов возвращает рабочий путь.
- [ ] Picker: пользователь выбирает обычный файл; имя, размер и staged path соответствуют содержимому.
- [ ] Picker: отмена возвращает `null`, временные данные не создаются.
- [ ] Picker: файл с именем `../x`, скрытым именем, `.part`, зарезервированным именем Windows и длинным именем получает безопасное имя.
- [ ] Picker: файл больше 50 MiB копируется потоково, размер и SHA-256 совпадают.
- [ ] Picker: ошибка чтения/отсутствие разрешения не оставляет `.copying`.
- [ ] `clearPickedFileTemp`: удаляет staging после успешной передачи и явной отмены.
- [ ] Сетевая ошибка во время upload не очищает staging, нужный для повтора.
- [ ] `openUrl`: HTTP/HTTPS открываются; `file:`, `javascript:` и другие схемы отклоняются.
- [ ] `setKeepScreenOn(true/false)` устанавливает и снимает системный флаг.
- [ ] Accessibility: запрос состояния корректен при выключенной/включённой службе.
- [ ] Gesture: tap, swipe, отсутствующие координаты, NaN, координаты за [0;1], длительность за границами.
- [ ] Global actions: back/home/recents; произвольные действия отклоняются.
- [ ] MediaProjection: пользователь согласился; пользователь отказал; пользователь отозвал сессию; Activity уничтожена во время запроса.
- [ ] Android 14+: проверка foreground service и обязательного системного согласия при каждом новом захвате.
- [ ] EventChannel: кадры и capture status приходят; после `onCancel` поток прекращается.
- [ ] Telemetry: RAM в разумных границах; battery percent null либо 0–100; температура null либо правдоподобное значение.

## Linux — CachyOS / X11 и Wayland

- [ ] HTTP host слушает loopback при `allowLan=false` и LAN при `allowLan=true`.
- [ ] Успешная авторизация, отказ при пустом/неверном токене, аннулирование после stop.
- [ ] Клавиатура и мышь проверяются отдельно под X11 и Wayland.
- [ ] При отсутствии `ydotool`, `wtype`, `xdotool`, `grim`, Spectacle или KWin API приложение сообщает об ограничении, не зависает.
- [ ] Clipboard read/write не оставляет зависший процесс-владелец буфера.
- [ ] Screenshot: jpeg/png валиден; повреждённый или слишком большой кадр не ломает WebSocket.
- [ ] Изменение разрешения: поддерживаемый режим применён; неподдерживаемый отклонён; stop восстанавливает исходное.
- [ ] Docker Compose: нет compose-файла, нет `.env`, docker daemon недоступен, стек доступен.
- [ ] scrcpy: приложение отсутствует, ADB отключён, устройство подключено.

## Windows

- [ ] Native mouse move / absolute move / click / scroll.
- [ ] Key down/up, extended keys и key combinations; после комбинации клавиши отпущены.
- [ ] Clipboard, PowerShell команды и ошибки отсутствующих бинарников.
- [ ] Browser launch: Edge/Chrome отсутствует, используется системный fallback.
- [ ] scrcpy и Moonlight отсутствуют / установлены.
- [ ] Windows reserved file names: CON, PRN, AUX, NUL, COM1–9, LPT1–9, завершающая точка/пробел.

## macOS / iOS

- [ ] macOS: `/usr/bin/open`, Moonlight, clipboard, AppleScript/JXA, screen capture.
- [ ] iOS: обычная iOS работает только в режиме клиента.
- [ ] iOS: jailbreak checks не являются гарантией безопасности; host доступен только в поддерживаемом окружении.
- [ ] Сборка и запуск выполняются на Mac с Xcode; Linux CI не может подтвердить iOS/macOS runtime.

## Внешние компоненты

- Guacamole и `guacd` — проверить с реальным сервером и отдельной учётной записью.
- Sunshine/Moonlight — проверить pairing PIN, разрешение, качество, FPS, звук и задержку.
- scrcpy/ADB — проверить установку клиента, USB/Wi-Fi pairing и отключение.
- Docker Compose / PostgreSQL / Caddy — проверить по отдельному серверному комплекту.

В текущем `android/app/build.gradle.kts` не объявлены зависимости JUnit/Robolectric/AndroidX
test runner. Поэтому этот пакет не добавляет Kotlin-тесты, которые могут не собраться.
Для автоматизации нативной части сначала нужно выбрать Android test stack и закрепить его
версии в Gradle. Перечисленные пункты — реальные device/OS acceptance tests, не заявление,
что они уже выполнены.
