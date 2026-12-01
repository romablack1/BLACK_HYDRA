# iOS support — BLACK HYDRA 1.2.2

## Клиент
На iOS используется `webview_flutter` с WKWebView, как на Android/macOS. Метод `setKeepScreenOn` через `black_hydra/host` устанавливает `UIApplication.shared.isIdleTimerDisabled = true` на время активной сессии и возвращает `false` при завершении.

## Режим сервера
На штатной iOS HostScreen показывает, что доступен только клиент. На jailbroken-устройстве native `checkJailbreak` выполняет best-effort проверку файловых маркеров и запись вне sandbox. При положительном результате разрешается старт Dart `HttpServer`/WebSocket на пользовательском порту, пока приложение остаётся активным.

HostScreen отдельно проверяет `127.0.0.1:5901` для обнаружения уже запущенного TrollVNC. BLACK HYDRA не устанавливает tweak, не запускает неизвестные привилегированные бинарники и не инъецирует события через приватные IOHIDEvent/BackBoardd API. Для видеопотока и удалённого ввода используйте самостоятельно установленный и настроенный VNC-сервер с его штатными средствами авторизации.

## Ограничения фонового режима
`isIdleTimerDisabled` блокирует только таймер автоматического выключения экрана. Он не запрещает iOS приостанавливать приложение при переходе в фон. В проект намеренно не добавлен скрытый аудио-loop для обхода системного управления фоновыми процессами. Если приложение должно продолжать слушать порт, оставляйте BLACK HYDRA активным на переднем плане; отдельный совместимый VNC launch daemon может обслуживаться средствами самого jailbreak-пакета, вне BLACK HYDRA.

## Локальная сеть
В `Info.plist` добавлены: `NSLocalNetworkUsageDescription`, `NSBonjourServices` с `_http._tcp`, `_rfb._tcp`, `_ssh._tcp`, а также `NSAppTransportSecurity:NSAllowsLocalNetworking`. При первом локальном подключении пользователь должен разрешить доступ в системном запросе Local Network.

## Сборка unsigned IPA
Только на macOS с Xcode, Flutter и CocoaPods:

```bash
bash scripts/prepare-platforms.sh
bash scripts/prepare-platforms-ios.sh
bash scripts/build-ios-unsigned.sh
```

Скрипт выдаёт `build/ios/BLACK_HYDRA_1.2.2_unsigned.ipa`. Это архив без подписи. TrollStore совместим только с поддерживаемыми версиями iOS/устройствами. AltStore и Sideloadly обычно подписывают приложение личным Apple ID; платное членство $99/год для личной sideload-разработки обычно не требуется, но бесплатная подпись ограничена provisioning-сроком.

Flutter iOS toolchain и физическое устройство необходимы для полноценной проверки: актуальное руководство Flutter требует Xcode и CocoaPods.
