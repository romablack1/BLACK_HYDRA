# BLACK HYDRA 1.2.2 — iOS (этап 2 из 2)

## Добавлено
- iOS включён в генерацию платформ Flutter на macOS.
- `AppDelegate.swift` регистрирует MethodChannel `black_hydra/host`.
- Метод `checkJailbreak` проверяет `/var/jb`, Sileo, Zebra, OpenSSH, dpkg, MobileSubstrate и возможность контрольной записи вне контейнера приложения.
- `setKeepScreenOn` управляет `UIApplication.shared.isIdleTimerDisabled` и вызывается только на время активной клиентской/хост-сессии.
- HostScreen на iOS разрешает запуск встроенного HTTP/WebSocket-хоста только при обнаруженных jailbreak-маркерах; на штатной iOS остаётся клиентский режим.
- Проверка уже запущенного TrollVNC на `127.0.0.1:5901`.
- `NSLocalNetworkUsageDescription`, Bonjour service types и `NSAllowsLocalNetworking`.
- Скрипт `scripts/build-ios-unsigned.sh` собирает release без codesign и упаковывает `Payload/Runner.app` в IPA.
- iOS WKWebView включён в SessionScreen; idle timer сбрасывается при закрытии сессии.

## Ограничения, оставленные намеренно
- Не добавлен фоновый беззвучный аудио-цикл для обхода приостановки iOS. Обычное iOS-приложение может быть приостановлено системой в фоне; `isIdleTimerDisabled` только предотвращает авто-сон экрана, пока приложение активно.
- Не добавлена приватная инъекция `IOHIDEvent`/`BackBoardd` и автоматический запуск/управление бинарником TrollVNC. Приложение только обнаруживает уже работающий локальный VNC-сервис на порту 5901; экран и ввод контролируются самим доверенным VNC-сервисом.
- Jailbreak detection является best-effort сигналом совместимости, не механизмом безопасности.
- Unsigned IPA сам по себе не является подписанным приложением для стандартной установки.

## Проверка
- Проводятся статические проверки Swift, plist, shell и связности исходников.
- Полная iOS сборка требует macOS + Xcode + CocoaPods и не может быть подтверждена в Linux-среде сборки.
